import 'models.dart';

class ErrorLogExtractor {
  static final RegExp _ansiRegex = RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]');
  static final RegExp _timestampRegex = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z\s?');

  static final List<RegExp> _errorPatterns = [
    RegExp(r'##\[error\]', caseSensitive: false),
    RegExp(r'(^|\s)(error|fatal|exception|failure)\s*[:\[]', caseSensitive: false),
    RegExp(r'FAILURE:\s*Build failed', caseSensitive: false),
    RegExp(r'Execution failed for task', caseSensitive: false),
    RegExp(r'^e:\s+file:///', caseSensitive: false),
    RegExp(r'^lib/[^\s]+:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'\.dart:\d+:\d+:\s*Error:', caseSensitive: false),
    RegExp(r'\.kt:\d+:\d+:\s*error:', caseSensitive: false),
    RegExp(r'Traceback \(most recent call last\):'),
    RegExp(r'SyntaxError:|NameError:|ImportError:|ModuleNotFoundError:|FileNotFoundError:'),
    RegExp(r'Process completed with exit code [1-9]\d*', caseSensitive: false),
    RegExp(r'Could not resolve|Unresolved reference|Undefined name|Method not found', caseSensitive: false),
    RegExp(r'Target kernel_snapshot_program failed|Gradle task assembleRelease failed', caseSensitive: false),
    RegExp(r'Error: The (method|getter|setter|argument|type)', caseSensitive: false),
  ];

  static String cleanLine(String raw) {
    final noAnsi = raw.replaceAll(_ansiRegex, '');
    return noAnsi.replaceFirst(_timestampRegex, '').trimRight();
  }

  /// Extracts focused error blocks from raw GitHub Actions job logs.
  static String extractErrorExcerpt(String rawLog, {int maxChars = 4800}) {
    final lines = rawLog.split('\n').map(cleanLine).toList();
    final matchedIndices = <int>{};

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.isEmpty) continue;
      bool isMatch = false;
      for (final pattern in _errorPatterns) {
        if (pattern.hasMatch(line)) {
          isMatch = true;
          break;
        }
      }
      if (isMatch) {
        final start = (i - 2).clamp(0, lines.length - 1);
        final end = (i + 5).clamp(0, lines.length - 1);
        for (int k = start; k <= end; k++) {
          matchedIndices.add(k);
        }
      }
    }

    final buffer = StringBuffer();
    if (matchedIndices.isEmpty) {
      // Fallback: take the last 80 non-empty lines of the log
      final nonEmpty = lines.where((l) => l.trim().isNotEmpty).toList();
      final tailStart = nonEmpty.length > 80 ? nonEmpty.length - 80 : 0;
      for (int i = tailStart; i < nonEmpty.length; i++) {
        buffer.writeln(nonEmpty[i]);
      }
    } else {
      final sorted = matchedIndices.toList()..sort();
      int prev = -2;
      for (final idx in sorted) {
        if (prev >= 0 && idx > prev + 1) {
          buffer.writeln('---');
        }
        buffer.writeln(lines[idx]);
        prev = idx;
      }
    }

    final result = buffer.toString().trim();
    if (result.length <= maxChars) return result;
    // Keep the last maxChars because root compiler/gradle failure summaries are usually at the end
    return '...[đã rút gọn phần đầu]...\n${result.substring(result.length - maxChars)}';
  }

  /// Builds a clean, ready-to-paste Vietnamese prompt for AI debugging.
  static String buildAiFixPrompt({
    required WorkflowRunInfo run,
    required List<WorkflowJobInfo> failedJobs,
    required Map<int, String> jobLogs,
  }) {
    final sb = StringBuffer();
    sb.writeln('Dự án GitHub Actions của tôi vừa build bị LỖI. Hãy phân tích nguyên nhân và sửa mã nguồn giúp tôi:');
    sb.writeln('');
    sb.writeln('- **Repository**: ${run.repoFullName}');
    sb.writeln('- **Nhánh (Branch)**: ${run.headBranch}');
    sb.writeln('- **Commit**: ${run.shortSha} — ${run.commitMessage.split('\n').first}');
    sb.writeln('- **Workflow**: ${run.name} (Run #${run.runNumber}, Trạng thái: ${run.conclusion})');

    if (failedJobs.isNotEmpty) {
      for (final job in failedJobs) {
        final steps = job.failedSteps.isEmpty ? 'Không rõ step' : job.failedSteps.join(', ');
        sb.writeln('- **Job lỗi**: ${job.name} | **Step lỗi**: $steps');
      }
    }

    sb.writeln('');
    sb.writeln('### Chi tiết mã lỗi trích xuất từ GitHub Actions:');
    sb.writeln('```text');

    if (jobLogs.isEmpty) {
      sb.writeln('(Không tải được log chi tiết từ GitHub Actions — hãy kiểm tra quyền workflow của token.)');
    } else {
      final perJobBudget = (5200 ~/ jobLogs.length).clamp(1500, 5200);
      for (final entry in jobLogs.entries) {
        String jobTitle = 'Job #${entry.key}';
        for (final j in failedJobs) {
          if (j.id == entry.key) {
            jobTitle = j.name;
            break;
          }
        }
        if (jobLogs.length > 1) {
          sb.writeln('=== $jobTitle ===');
        }
        sb.writeln(extractErrorExcerpt(entry.value, maxChars: perJobBudget));
      }
    }

    sb.writeln('```');
    sb.writeln('');
    sb.writeln('Yêu cầu: Chỉ rõ file nào bị lỗi, dòng nào, sửa dứt điểm và tăng số phiên bản mới để tôi đẩy lại lên GitHub.');
    return sb.toString().trim();
  }
}
