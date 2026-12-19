import 'models.dart';

class ErrorLogExtractor {
  static final RegExp _ansiRegex = RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]');
  static final RegExp _timestampRegex = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z\s?');
  static final RegExp _runnerPathRegex = RegExp(r'file:///home/runner/work/[^/]+/[^/]+/');
  static final RegExp _attemptHeaderRegex = RegExp(r'^===\s*Build attempt\s+\d+/\d+\s*===', caseSensitive: false);

  static final List<RegExp> _noisePatterns = [
    RegExp(r'^\^+$'),
    RegExp(r'^-{3,}$'),
    RegExp(r'^Post job cleanup\.?$', caseSensitive: false),
    RegExp(r'^##\[(start-action|end-action|group|endgroup)', caseSensitive: false),
    RegExp(r'^##\[error\]Process completed with exit code', caseSensitive: false),
    RegExp(r'^Caught exception:\s*Already watching path:', caseSensitive: false),
    RegExp(r'^Attempt \d+ failed; waiting', caseSensitive: false),
    RegExp(r'^Running Gradle task\b', caseSensitive: false),
    RegExp(r'^Target kernel_snapshot_program failed', caseSensitive: false),
    RegExp(r'^Gradle task \w+ failed with exit code', caseSensitive: false),
    RegExp(r'^FAILURE:\s*Build failed with an exception\.?$', caseSensitive: false),
    RegExp(r'^\*\s*(What went wrong|Try):\s*$', caseSensitive: false),
    RegExp(r"^>\s*Process 'command '.+' finished with non-zero exit value", caseSensitive: false),
    RegExp(r'^>\s*Run with --(stacktrace|info|debug|scan)', caseSensitive: false),
    RegExp(r'^>\s*Get more help at https://help\.gradle\.org', caseSensitive: false),
    RegExp(r'^BUILD FAILED in \d+', caseSensitive: false),
    RegExp(r'^\d+ actionable tasks:', caseSensitive: false),
    RegExp(r'^Deprecated Gradle features were used', caseSensitive: false),
    RegExp(r"^-\s*'[^']+'\s+is from\s+'package:", caseSensitive: false),
    RegExp(r'^Try correcting the name to the name of an existing', caseSensitive: false),
    RegExp(r'^Cleaning up orphan processes', caseSensitive: false),
  ];

  /// Tier 1: Direct compiler / script root-cause errors with file & line context.
  static final List<RegExp> _primaryPatterns = [
    RegExp(r'^lib/[^\s]+:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'\.dart:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'^e:\s+', caseSensitive: false),
    RegExp(r'\.kt:\d+:\d+', caseSensitive: false),
    RegExp(r'\.java:\d+:\s*error:', caseSensitive: false),
    RegExp(r'Traceback \(most recent call last\):'),
    RegExp(r'SyntaxError:|NameError:|ImportError:|ModuleNotFoundError:|FileNotFoundError:|AssertionError:'),
    RegExp(r'Unresolved reference|Undefined name|Method not found|Cannot infer type|is already declared', caseSensitive: false),
    RegExp(r'Error: The (method|getter|setter|argument|type)', caseSensitive: false),
  ];

  /// Tier 2: Fallback build/Gradle/CLI errors when no Tier 1 compiler line exists.
  static final List<RegExp> _fallbackPatterns = [
    RegExp(r'##\[error\]', caseSensitive: false),
    RegExp(r'Execution failed for task', caseSensitive: false),
    RegExp(r'Could not resolve|Could not find|A problem occurred', caseSensitive: false),
    RegExp(r'(^|\s)(error|fatal|exception|failure)\s*[:\[]', caseSensitive: false),
  ];

  static String cleanLine(String raw) {
    final noAnsi = raw.replaceAll(_ansiRegex, '');
    final noTs = noAnsi.replaceFirst(_timestampRegex, '');
    return noTs.replaceAll(_runnerPathRegex, '').trimRight();
  }

  static bool _isNoiseLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return true;
    for (final p in _noisePatterns) {
      if (p.hasMatch(trimmed)) return true;
    }
    return false;
  }

  /// Normalizes a compiler error line (stripping line:col numbers) to collapse repetitive floods.
  static String _errorSignature(String line) {
    return line.replaceAll(RegExp(r':\d+:\d+'), ':<L:C>').trim();
  }

  static bool _matchesAny(String line, List<RegExp> patterns) {
    for (final p in patterns) {
      if (p.hasMatch(line)) return true;
    }
    return false;
  }

  /// Extracts a razor-sharp, deduplicated error excerpt from raw GitHub Actions job logs.
  static String extractErrorExcerpt(String rawLog, {int maxChars = 1600}) {
    var lines = rawLog.split('\n').map(cleanLine).toList();

    // Keep only the final build attempt if the workflow retried multiple times
    int lastAttemptIdx = -1;
    for (int i = 0; i < lines.length; i++) {
      if (_attemptHeaderRegex.hasMatch(lines[i].trim())) {
        lastAttemptIdx = i;
      }
    }
    if (lastAttemptIdx > 0) {
      lines = lines.sublist(lastAttemptIdx);
    }

    // Stop before "Post job cleanup" so cache/teardown noise is excluded
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].trim().startsWith('Post job cleanup')) {
        lines = lines.sublist(0, i);
        break;
      }
    }

    // Tier 1 first: exact compiler/file error headlines
    final headlineIndices = <int>[];
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_isNoiseLine(line)) continue;
      if (_matchesAny(line, _primaryPatterns)) {
        headlineIndices.add(i);
      }
    }

    // Tier 2 fallback only if no Tier 1 compiler error was found
    if (headlineIndices.isEmpty) {
      for (int i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (_isNoiseLine(line)) continue;
        if (_matchesAny(line, _fallbackPatterns)) {
          headlineIndices.add(i);
        }
      }
    }

    // Normal mode (<= maxChars): keep each error headline + 1 immediate code line
    final matchedIndices = <int>{};
    for (final i in headlineIndices) {
      matchedIndices.add(i);
      if (i + 1 < lines.length && !_isNoiseLine(lines[i + 1])) {
        matchedIndices.add(i + 1);
      }
    }

    final rawSelected = <String>[];
    if (matchedIndices.isEmpty) {
      final nonEmpty = lines.where((l) => !_isNoiseLine(l)).toList();
      final tailStart = nonEmpty.length > 20 ? nonEmpty.length - 20 : 0;
      rawSelected.addAll(nonEmpty.sublist(tailStart));
    } else {
      final sorted = matchedIndices.toList()..sort();
      for (final idx in sorted) {
        rawSelected.add(lines[idx]);
      }
    }

    // Deduplicate repetitive identical-signature errors (keep max 2 per signature)
    final sigCounts = <String, int>{};
    final deduped = <String>[];
    int suppressedCount = 0;
    for (final line in rawSelected) {
      final sig = _errorSignature(line);
      final count = (sigCounts[sig] ?? 0) + 1;
      sigCounts[sig] = count;
      if (count <= 2) {
        deduped.add(line);
      } else {
        suppressedCount++;
      }
    }
    if (suppressedCount > 0) {
      deduped.add('... (đã gộp thêm $suppressedCount dòng lỗi trùng lặp)');
    }

    final normalResult = deduped.join('\n').trim();
    if (normalResult.length <= maxChars) return normalResult;

    // Overflow mode (> maxChars): compress to 1 line per unique error headline + (xN) count
    // so AI receives ALL distinct errors instead of truncating the list
    final overflowBudget = (maxChars * 1.5).round();
    if (headlineIndices.isNotEmpty) {
      final firstBySig = <String, String>{};
      final countBySig = <String, int>{};
      final orderedSigs = <String>[];
      for (final idx in headlineIndices) {
        final line = lines[idx].trim();
        final sig = _errorSignature(line);
        if (!firstBySig.containsKey(sig)) {
          firstBySig[sig] = line;
          orderedSigs.add(sig);
        }
        countBySig[sig] = (countBySig[sig] ?? 0) + 1;
      }

      final compactLines = <String>[];
      for (final sig in orderedSigs) {
        final cnt = countBySig[sig] ?? 1;
        final text = firstBySig[sig]!;
        compactLines.add(cnt > 1 ? '$text (x$cnt)' : text);
      }
      final compactResult = compactLines.join('\n').trim();
      if (compactResult.length <= overflowBudget) {
        return compactResult;
      }
      // Extreme overflow: keep 75% head (root-cause errors) + 25% tail (final failure)
      final headLen = (overflowBudget * 0.75).round();
      final tailLen = overflowBudget - headLen;
      return '${compactResult.substring(0, headLen)}\n... (đã rút gọn bớt phần giữa) ...\n${compactResult.substring(compactResult.length - tailLen)}';
    }

    final headLen = (maxChars * 0.75).round();
    final tailLen = maxChars - headLen;
    return '${normalResult.substring(0, headLen)}\n... (đã rút gọn bớt phần giữa) ...\n${normalResult.substring(normalResult.length - tailLen)}';
  }

  /// Builds a concise, ready-to-paste Vietnamese prompt for AI debugging.
  static String buildAiFixPrompt({
    required WorkflowRunInfo run,
    required List<WorkflowJobInfo> failedJobs,
    required Map<int, String> jobLogs,
    String? logErrorReason,
  }) {
    final sb = StringBuffer();
    sb.writeln('Build GitHub Actions bị LỖI, hãy chỉ rõ file/dòng lỗi, sửa dứt điểm và tăng phiên bản:');
    sb.writeln('- Repo: ${run.repoFullName} (${run.headBranch}) | Run #${run.runNumber} | Commit ${run.shortSha}');
    sb.writeln('- Ghi chú: ${run.commitMessage.split('\n').first}');

    if (failedJobs.isNotEmpty) {
      for (final job in failedJobs) {
        final steps = job.failedSteps.isEmpty ? 'Không rõ step' : job.failedSteps.join(', ');
        final concLabel = job.conclusion.isNotEmpty ? ' [${job.conclusion}]' : '';
        sb.writeln('- Job lỗi: ${job.name}$concLabel → Step: $steps');
      }
    }

    sb.writeln('```text');
    if (jobLogs.isEmpty) {
      final detail = (logErrorReason != null && logErrorReason.isNotEmpty) ? ' ($logErrorReason)' : '';
      sb.writeln('(Không tải được log$detail — kiểm tra quyền repo/workflow/actions của token.)');
    } else {
      final perJobBudget = (1600 ~/ jobLogs.length).clamp(800, 1600);
      for (final entry in jobLogs.entries) {
        if (jobLogs.length > 1) {
          String jobTitle = 'Job #${entry.key}';
          for (final j in failedJobs) {
            if (j.id == entry.key) {
              jobTitle = j.name;
              break;
            }
          }
          sb.writeln('=== $jobTitle ===');
        }
        sb.writeln(extractErrorExcerpt(entry.value, maxChars: perJobBudget));
      }
    }
    sb.writeln('```');
    return sb.toString().trim();
  }
}
