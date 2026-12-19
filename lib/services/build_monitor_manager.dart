import 'dart:async';
import 'package:flutter/foundation.dart';
import '../core/error_log_extractor.dart';
import '../core/models.dart';
import 'github_api_service.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class BuildMonitorManager extends ChangeNotifier {
  final GitHubApiService api;
  final StorageService storage;
  final NativeBridgeService nativeBridge;

  Timer? _pollTimer;
  bool _isPolling = false;
  bool _serviceRunning = false;

  List<String> _watchedRepos = <String>[];
  final Map<String, List<WorkflowRunInfo>> _runsByRepo = <String, List<WorkflowRunInfo>>{};
  final Map<String, ReleaseInfo?> _latestReleaseByRepo = <String, ReleaseInfo?>{};
  final Map<int, FailedRunReport> _failedReports = <int, FailedRunReport>{};
  final Set<int> _loadingReportIds = <int>{};
  Set<String> _notifiedKeys = <String>{};
  int _pollSeconds = 15;

  BuildMonitorManager({
    required this.api,
    required this.storage,
    required this.nativeBridge,
  });

  List<String> get watchedRepos => List.unmodifiable(_watchedRepos);
  int get pollSeconds => _pollSeconds;
  bool get isServiceRunning => _serviceRunning;

  List<WorkflowRunInfo> get allRuns {
    final merged = <WorkflowRunInfo>[];
    for (final list in _runsByRepo.values) {
      merged.addAll(list);
    }
    merged.sort((a, b) {
      final ta = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final tb = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return tb.compareTo(ta);
    });
    return merged;
  }

  int get activeRunningCount => allRuns.where((r) => r.isRunning).length;

  ReleaseInfo? latestReleaseFor(String repoFullName) => _latestReleaseByRepo[repoFullName];
  FailedRunReport? reportForRun(int runId) => _failedReports[runId];
  bool isLoadingReport(int runId) => _loadingReportIds.contains(runId);

  Future<void> init() async {
    _watchedRepos = await storage.getWatchedRepos();
    _notifiedKeys = await storage.getNotifiedRunKeys();
    _pollSeconds = await storage.getPollSeconds();
    notifyListeners();
    if (api.hasToken && _watchedRepos.isNotEmpty) {
      await refreshAll(silentFirstLoad: true);
      _ensureTimer();
    }
  }

  Future<void> setPollSeconds(int seconds) async {
    _pollSeconds = seconds.clamp(10, 120);
    await storage.setPollSeconds(_pollSeconds);
    _restartTimer();
    notifyListeners();
  }

  Future<void> watchRepo(String fullName, {bool triggerImmediate = true}) async {
    if (!_watchedRepos.contains(fullName)) {
      _watchedRepos = [..._watchedRepos, fullName];
      await storage.saveWatchedRepos(_watchedRepos);
      notifyListeners();
    }
    if (triggerImmediate && api.hasToken) {
      await refreshRepo(fullName, silentFirstLoad: false);
      _ensureTimer();
    }
  }

  Future<void> unwatchRepo(String fullName) async {
    _watchedRepos = _watchedRepos.where((r) => r != fullName).toList();
    _runsByRepo.remove(fullName);
    _latestReleaseByRepo.remove(fullName);
    await storage.saveWatchedRepos(_watchedRepos);
    if (_watchedRepos.isEmpty) {
      await _stopForegroundIfNeeded();
      _pollTimer?.cancel();
      _pollTimer = null;
    }
    notifyListeners();
  }

  /// Called right after pushing a commit so we immediately start watching and
  /// keep the Android foreground monitor service alive until build completes.
  Future<void> trackFreshPush(String fullName) async {
    await nativeBridge.requestNotificationPermission();
    await watchRepo(fullName, triggerImmediate: false);
    await nativeBridge.startMonitorService(
      title: 'Đang theo dõi build: ${fullName.split('/').last}',
      body: 'Sẽ thông báo ngay khi Release thành công hoặc có lỗi.',
    );
    _serviceRunning = true;
    notifyListeners();

    // Give GitHub Actions a brief moment to queue the workflow run
    Future.delayed(const Duration(seconds: 4), () {
      refreshRepo(fullName, silentFirstLoad: false);
    });
    _ensureTimer();
  }

  void _ensureTimer() {
    if (_pollTimer != null && _pollTimer!.isActive) return;
    _restartTimer();
  }

  void _restartTimer() {
    _pollTimer?.cancel();
    if (_watchedRepos.isEmpty || !api.hasToken) return;
    _pollTimer = Timer.periodic(Duration(seconds: _pollSeconds), (_) {
      refreshAll(silentFirstLoad: false);
    });
  }

  Future<void> refreshAll({bool silentFirstLoad = false}) async {
    if (_isPolling || !api.hasToken || _watchedRepos.isEmpty) return;
    _isPolling = true;
    try {
      for (final repo in List<String>.from(_watchedRepos)) {
        await refreshRepo(repo, silentFirstLoad: silentFirstLoad);
      }
      await _syncForegroundServiceState();
    } finally {
      _isPolling = false;
    }
  }

  Future<void> refreshRepo(String fullName, {bool silentFirstLoad = false}) async {
    if (!api.hasToken) return;
    final parts = fullName.split('/');
    if (parts.length != 2) return;
    final owner = parts[0];
    final repo = parts[1];

    try {
      final runs = await api.listWorkflowRuns(owner, repo, perPage: 10);
      _runsByRepo[fullName] = runs;

      if (runs.isNotEmpty) {
        final latest = runs.first;
        final runKey = '${latest.id}_${latest.status}_${latest.conclusion}';

        if (latest.isCompleted && !_notifiedKeys.contains(runKey)) {
          _notifiedKeys.add(runKey);
          await storage.markRunNotified(runKey);

          if (!silentFirstLoad) {
            if (latest.isSuccess) {
              final rel = await api.getLatestRelease(owner, repo);
              _latestReleaseByRepo[fullName] = rel;
              final tagLabel = (rel != null && rel.tagName.isNotEmpty)
                  ? ' (${rel.tagName})'
                  : '';
              await nativeBridge.showAlertNotification(
                id: latest.id % 100000,
                title: 'Release thành công: $repo$tagLabel',
                body: '${latest.name} #${latest.runNumber} đã hoàn tất trên nhánh ${latest.headBranch}.',
                isError: false,
              );
            } else if (latest.isFailure) {
              final report = await fetchFailedRunReport(latest);
              final firstStep = report.failedJobs.isNotEmpty &&
                      report.failedJobs.first.failedSteps.isNotEmpty
                  ? 'Lỗi tại: ${report.failedJobs.first.failedSteps.first}'
                  : 'Mở ứng dụng để copy mã lỗi dán cho AI sửa.';
              await nativeBridge.showAlertNotification(
                id: latest.id % 100000,
                title: 'Build thất bại: $repo (#${latest.runNumber})',
                body: firstStep,
                isError: true,
              );
            }
          }
        }

        // Keep latest release fresh if we haven't fetched it yet
        if (!_latestReleaseByRepo.containsKey(fullName)) {
          final rel = await api.getLatestRelease(owner, repo);
          _latestReleaseByRepo[fullName] = rel;
        }
      }
      notifyListeners();
    } catch (_) {
      // Network hiccup during background poll; retry on next tick
    }
  }

  Future<FailedRunReport> fetchFailedRunReport(WorkflowRunInfo run, {bool forceRefresh = false}) async {
    if (!forceRefresh && _failedReports.containsKey(run.id)) {
      return _failedReports[run.id]!;
    }
    _loadingReportIds.add(run.id);
    notifyListeners();

    try {
      final parts = run.repoFullName.split('/');
      final owner = parts[0];
      final repo = parts[1];

      final jobs = await api.listRunJobs(owner, repo, run.id);
      final failedJobs = jobs.where((j) => j.isFailure).toList();
      final targetJobs = failedJobs.isNotEmpty ? failedJobs : jobs;

      final jobLogs = <int, String>{};
      final rawBuffer = StringBuffer();

      for (final job in targetJobs) {
        final logText = await api.downloadJobLog(owner, repo, job.id);
        if (logText.isNotEmpty) {
          jobLogs[job.id] = logText;
          rawBuffer.writeln('=== ${job.name} ===');
          rawBuffer.writeln(ErrorLogExtractor.extractErrorExcerpt(logText, maxChars: 6000));
          rawBuffer.writeln('');
        }
      }

      final aiPrompt = ErrorLogExtractor.buildAiFixPrompt(
        run: run,
        failedJobs: failedJobs,
        jobLogs: jobLogs,
      );

      final report = FailedRunReport(
        run: run,
        failedJobs: failedJobs,
        aiReadyPrompt: aiPrompt,
        rawErrorExcerpt: rawBuffer.toString().trim().isEmpty
            ? 'Không có dữ liệu log chi tiết từ GitHub Actions.'
            : rawBuffer.toString().trim(),
      );
      _failedReports[run.id] = report;
      return report;
    } finally {
      _loadingReportIds.remove(run.id);
      notifyListeners();
    }
  }

  Future<void> _syncForegroundServiceState() async {
    final running = allRuns.where((r) => r.isRunning).toList();
    if (running.isNotEmpty) {
      final names = running.map((r) => r.repoFullName.split('/').last).toSet().join(', ');
      await nativeBridge.startMonitorService(
        title: 'Đang theo dõi ${running.length} tiến trình build',
        body: 'Dự án: $names',
      );
      _serviceRunning = true;
      notifyListeners();
    } else {
      await _stopForegroundIfNeeded();
    }
  }

  Future<void> _stopForegroundIfNeeded() async {
    if (_serviceRunning) {
      await nativeBridge.stopMonitorService();
      _serviceRunning = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }
}
