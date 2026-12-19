import 'models.dart';

class ErrorLogExtractor {
  static final RegExp _ansiRegex = RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]');
  static final RegExp _timestampRegex = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z\s?');
  static final RegExp _runnerPathRegex = RegExp(r'file:///home/runner/work/[^/]+/[^/]+/');
  static final RegExp _attemptHeaderRegex = RegExp(r'^===\s*Build attempt\s+\d+/\d+\s*===', caseSensitive: false);

  static final List<RegExp> _noisePatterns = [
    RegExp(r'^Post job cleanup\.?$', caseSensitive: false),
    RegExp(r'^##\[(start-action|end-action|group|endgroup)', caseSensitive: false),
    RegExp(r'^Caught exception:\s*Already watching path:', caseSensitive: false),
    RegExp(r'^Attempt \d+ failed; waiting', caseSensitive: false),
    RegExp(r'^\*\s*Try:\s*$'),
    RegExp(r'^>\s*Run with --(stacktrace|info|debug|scan)', caseSensitive: false),
    RegExp(r'^>\s*Get more help at https://help\.gradle\.org', caseSensitive: false),
    RegExp(r'^Cleaning up orphan processes', caseSensitive: false),
  ];

  static final List<RegExp> _errorPatterns = [
    RegExp(r'##\[error\]', caseSensitive: false),
    RegExp(r'(^|\s)(error|fatal|exception|failure)\s*[:\[]', caseSensitive: false),
    RegExp(r'FAILURE:\s*Build failed', caseSensitive: false),
    RegExp(r'Execution failed for task', caseSensitive: false),
    RegExp(r'^e:\s+', caseSensitive: false),
    RegExp(r'^lib/[^\s]+:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'\.dart:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'\.kt:\d+:\d+', caseSensitive: false),
    RegExp(r'Traceback \(most recent call last\):'),
    RegExp(r'SyntaxError:|NameError:|ImportError:|ModuleNotFoundError:|FileNotFoundError:'),
    RegExp(r'Process completed with exit code [1-9]\d*', caseSensitive: false),
    RegExp(r'Could not resolve|Unresolved reference|Undefined name|Method not found|Cannot infer type', caseSensitive: false),
    RegExp(r'Target kernel_snapshot_program failed|Gradle task assembleRelease failed', caseSensitive: false),
    RegExp(r'Error: The (method|getter|setter|argument|type)', caseSensitive: false),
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

  /// Extracts a compact, deduplicated error excerpt from raw GitHub Actions job logs.
  static String extractErrorExcerpt(String rawLog, {int maxChars = 2200}) {
    var lines = rawLog.split('\n').map(cleanLine).toList();

    // If the workflow retried multiple times, keep only the final build attempt to avoid 3x duplication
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

    final matchedIndices = <int>{};
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_isNoiseLine(line)) continue;
      bool isMatch = false;
      for (final pattern in _errorPatterns) {
        if (pattern.hasMatch(line)) {
          isMatch = true;
          break;
        }
      }
      if (isMatch) {
        final start = (i - 1).clamp(0, lines.length - 1);
        final end = (i + 2).clamp(0, lines.length - 1);
        for (int k = start; k <= end; k++) {
          if (!_isNoiseLine(lines[k])) {
            matchedIndices.add(k);
          }
        }
      }
    }

    final rawSelected = <String>[];
    if (matchedIndices.isEmpty) {
      final nonEmpty = lines.where((l) => !_isNoiseLine(l)).toList();
      final tailStart = nonEmpty.length > 35 ? nonEmpty.length - 35 : 0;
      rawSelected.addAll(nonEmpty.sublist(tailStart));
    } else {
      final sorted = matchedIndices.toList()..sort();
      int prev = -2;
      for (final idx in sorted) {
        if (prev >= 0 && idx > prev + 1) {
          rawSelected.add('---');
        }
        rawSelected.add(lines[idx]);
        prev = idx;
      }
    }

    // Collapse repetitive identical-signature errors (keep max 2 occurrences per signature)
    final sigCounts = <String, int>{};
    final deduped = <String>[];
    int suppressedCount = 0;
    for (final line in rawSelected) {
      if (line == '---') {
        if (deduped.isNotEmpty && deduped.last != '---') {
          deduped.add(line);
        }
        continue;
      }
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
      deduped.add('... (đã gộp thêm $suppressedCount dòng lỗi lặp lại tương tự)');
    }

    final result = deduped.join('\n').trim();
    if (result.length <= maxChars) return result;
    return '...[rút gọn]...\n${result.substring(result.length - maxChars)}';
  }

  /// Builds a concise, ready-to-paste Vietnamese prompt for AI debugging (never overflows clipboard).
  static String buildAiFixPrompt({
    required WorkflowRunInfo run,
    required List<WorkflowJobInfo> failedJobs,
    required Map<int, String> jobLogs,
  }) {
    final sb = StringBuffer();
    sb.writeln('Build GitHub Actions bị LỖI, hãy chỉ rõ file/dòng lỗi, sửa dứt điểm và tăng phiên bản:');
    sb.writeln('- Repo: ${run.repoFullName} (${run.headBranch}) | Run #${run.runNumber} | Commit ${run.shortSha}');
    sb.writeln('- Ghi chú: ${run.commitMessage.split('\n').first}');

    if (failedJobs.isNotEmpty) {
      for (final job in failedJobs) {
        final steps = job.failedSteps.isEmpty ? 'Không rõ step' : job.failedSteps.join(', ');
        sb.writeln('- Job lỗi: ${job.name} → Step: $steps');
      }
    }

    sb.writeln('```text');
    if (jobLogs.isEmpty) {
      sb.writeln('(Không tải được log — kiểm tra quyền workflow của token.)');
    } else {
      final perJobBudget = (2200 ~/ jobLogs.length).clamp(900, 2200);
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
