import 'dart:async';
import 'package:flutter/foundation.dart';
import '../core/error_log_extractor.dart';
import '../core/models.dart';
import 'github_api_service.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class BuildProgressEstimate {
  final int percent;
  final String elapsedLabel;
  final String remainingLabel;
  final int avgSeconds;
  final bool isQueued;

  const BuildProgressEstimate({
    required this.percent,
    required this.elapsedLabel,
    required this.remainingLabel,
    required this.avgSeconds,
    required this.isQueued,
  });
}

class PreBuildStage {
  final String label;
  final int percent;
  final String? targetVersion;
  final DateTime startedAt;

  const PreBuildStage({
    required this.label,
    required this.percent,
    required this.startedAt,
    this.targetVersion,
  });

  String get elapsedLabel {
    final sec = DateTime.now().difference(startedAt).inSeconds.clamp(0, 3600);
    if (sec < 60) return '${sec}s';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '${m}p${s}s';
  }
}

class BuildMonitorManager extends ChangeNotifier {
  final GitHubApiService api;
  final StorageService storage;
  final NativeBridgeService nativeBridge;

  Timer? _pollTimer;
  Timer? _progressTickTimer;
  final List<Timer> _burstTimers = <Timer>[];
  int _activeTimerIntervalSec = 0;
  DateTime? _fastModeUntil;
  bool _isPolling = false;
  bool _serviceRunning = false;
  bool _initialBaselineDone = false;

  List<String> _watchedRepos = <String>[];
  final Map<String, List<WorkflowRunInfo>> _runsByRepo = <String, List<WorkflowRunInfo>>{};
  final Map<String, ReleaseInfo?> _latestReleaseByRepo = <String, ReleaseInfo?>{};
  final Map<String, List<ReleaseInfo>> _releasesByRepo = <String, List<ReleaseInfo>>{};
  final Set<String> _releasesLoadedRepos = <String>{};
  final Set<String> _loadingReleasesRepos = <String>{};
  Map<String, String> _displayNames = <String, String>{};
  Map<String, String> _geminiUrls = <String, String>{};
  Map<String, int> _keepReleasesByRepo = <String, int>{};
  Map<String, bool> _pruneArtifactsByRepo = <String, bool>{};
  bool _autoFixWithGemini = false;
  final Map<String, int> _autoFixAttempts = <String, int>{};
  final Map<String, DateTime> _autoFixAttemptAt = <String, DateTime>{};
  final Set<int> _autoFixDispatchedRunIds = <int>{};
  final Map<String, int> _lastPushedFilesByRepo = <String, int>{};
  final Map<String, PreBuildStage> _preBuildByRepo = <String, PreBuildStage>{};
  final Map<int, String?> _resolvedVersionByRunId = <int, String?>{};
  final Map<String, String> _versionFileByRepo = <String, String>{};
  final Set<int> _resolvingVersionRunIds = <int>{};
  final Map<int, FailedRunReport> _failedReports = <int, FailedRunReport>{};
  final Set<int> _loadingReportIds = <int>{};
  Set<String> _notifiedKeys = <String>{};
  int _pollSeconds = 15;
  bool Function()? isBackgroundWatcherActive;
  Future<void> Function()? onRestoreIdleWatcherNotification;
  void Function(String repoFullName)? onRepoBuildSuccess;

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

  PreBuildStage? preBuildFor(String repoFullName) {
    final stage = _preBuildByRepo[repoFullName];
    if (stage == null) return null;
    if (DateTime.now().difference(stage.startedAt) > const Duration(seconds: 95)) {
      _preBuildByRepo.remove(repoFullName);
      return null;
    }
    return stage;
  }

  void setPreBuildStage(
    String repoFullName, {
    required String label,
    required int percent,
    String? targetVersion,
    bool preserveStartTime = true,
  }) {
    final existing = _preBuildByRepo[repoFullName];
    final startAt = (preserveStartTime && existing != null) ? existing.startedAt : DateTime.now();
    _preBuildByRepo[repoFullName] = PreBuildStage(
      label: label,
      percent: percent.clamp(1, 99),
      targetVersion: targetVersion ?? existing?.targetVersion,
      startedAt: startAt,
    );
    _syncProgressTickTimer();
    notifyListeners();
  }

  void clearPreBuildStage(String repoFullName) {
    if (_preBuildByRepo.remove(repoFullName) != null) {
      _syncProgressTickTimer();
      notifyListeners();
    }
  }

  int get activeRunningCount {
    final activeRepos = <String>{};
    for (final entry in _runsByRepo.entries) {
      if (entry.value.isNotEmpty && entry.value.first.isRunning) {
        activeRepos.add(entry.key);
      }
    }
    for (final repo in _preBuildByRepo.keys.toList()) {
      if (preBuildFor(repo) != null) {
        activeRepos.add(repo);
      }
    }
    return activeRepos.length;
  }

  List<WorkflowRunInfo> runsForRepo(String repoFullName) =>
      List.unmodifiable(_runsByRepo[repoFullName] ?? const <WorkflowRunInfo>[]);

  bool hasFetchedRuns(String repoFullName) => _runsByRepo.containsKey(repoFullName);

  void markRepoEmptyIfUnloaded(String repoFullName) {
    if (!_runsByRepo.containsKey(repoFullName)) {
      _runsByRepo[repoFullName] = const <WorkflowRunInfo>[];
      notifyListeners();
    }
  }
  ReleaseInfo? latestReleaseFor(String repoFullName) => _latestReleaseByRepo[repoFullName];

  static List<int> _parseSemverParts(String raw) {
    final m = RegExp(r'(\d+(?:\.\d+)+)').firstMatch(raw);
    if (m == null) return const <int>[];
    return m.group(1)!.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  }

  static int _compareSemver(String a, String b) {
    final pa = _parseSemverParts(a);
    final pb = _parseSemverParts(b);
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (int i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }

  /// Highest known version for a repo (from latest/active build run or latest Release).
  String currentVersionFor(String repoFullName) {
    final candidates = <String>[];
    final runs = _runsByRepo[repoFullName];
    if (runs != null && runs.isNotEmpty) {
      final latestRun = runs.first;
      final resolved = _resolvedVersionByRunId[latestRun.id];
      if (resolved != null && resolved.trim().isNotEmpty) {
        candidates.add(resolved.trim());
      }
      final hint = _extractVersionHint(latestRun.commitMessage);
      if (hint != null && hint.trim().isNotEmpty) {
        candidates.add(hint.trim());
      }
    }
    final rel = _latestReleaseByRepo[repoFullName];
    if (rel != null && rel.tagName.trim().isNotEmpty) {
      candidates.add(rel.tagName.trim());
    }
    String best = '';
    for (final c in candidates) {
      if (_parseSemverParts(c).isEmpty) continue;
      if (best.isEmpty || _compareSemver(c, best) > 0) best = c;
    }
    return best;
  }

  /// Returns user-defined custom display name for a repo, or its GitHub repo name if unset.
  String displayNameFor(String repoFullName) {
    final custom = _displayNames[repoFullName]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    final parts = repoFullName.split('/');
    return parts.isNotEmpty ? parts.last : repoFullName;
  }

  bool hasCustomDisplayName(String repoFullName) {
    final custom = _displayNames[repoFullName]?.trim();
    return custom != null && custom.isNotEmpty;
  }

  Future<void> setRepoDisplayName(String repoFullName, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      _displayNames.remove(repoFullName);
    } else {
      _displayNames[repoFullName] = trimmed;
    }
    await storage.saveRepoDisplayNames(_displayNames);
    notifyListeners();
  }

  String? geminiChatUrlFor(String repoFullName) {
    final url = _geminiUrls[repoFullName]?.trim();
    return (url != null && url.isNotEmpty) ? url : null;
  }

  Future<void> setRepoGeminiChatUrl(String repoFullName, String newUrl) async {
    final trimmed = newUrl.trim();
    if (trimmed.isEmpty) {
      _geminiUrls.remove(repoFullName);
    } else {
      _geminiUrls[repoFullName] = trimmed;
    }
    await storage.saveRepoGeminiUrls(_geminiUrls);
    notifyListeners();
    if (activeRunningCount > 0) {
      await _syncForegroundServiceState();
    }
  }

  List<String> get configuredGeminiRepos =>
      _geminiUrls.entries.where((e) => e.value.trim().isNotEmpty).map((e) => e.key).toList();

  /// Per-repo GitHub Release retention count. Default 3; 0 = disabled; >= 1 = keep N newest.
  int keepReleasesFor(String repoFullName) {
    final v = _keepReleasesByRepo[repoFullName];
    if (v == null) return 3;
    return v <= 0 ? 0 : v.clamp(1, 50);
  }

  Future<void> setRepoKeepReleases(String repoFullName, int count) async {
    final safe = count <= 0 ? 0 : count.clamp(1, 50);
    if (safe == 3) {
      _keepReleasesByRepo.remove(repoFullName);
    } else {
      _keepReleasesByRepo[repoFullName] = safe;
    }
    await storage.saveRepoKeepReleasesMap(_keepReleasesByRepo);
    notifyListeners();
    if (activeRunningCount > 0) {
      await _syncForegroundServiceState();
    }
  }

  /// Whether to auto-delete uploaded GitHub Actions artifacts (preserving error/log artifacts) after build.
  bool pruneArtifactsFor(String repoFullName) => _pruneArtifactsByRepo[repoFullName] == true;

  Future<void> setRepoPruneArtifacts(String repoFullName, bool enabled) async {
    if (!enabled) {
      _pruneArtifactsByRepo.remove(repoFullName);
    } else {
      _pruneArtifactsByRepo[repoFullName] = true;
    }
    await storage.saveRepoPruneArtifactsMap(_pruneArtifactsByRepo);
    notifyListeners();
    if (activeRunningCount > 0) {
      await _syncForegroundServiceState();
    }
  }

  Future<int> pruneRepoReleasesNow(String repoFullName, {int? overrideKeep}) async {
    final parts = repoFullName.split('/');
    if (parts.length != 2 || !api.hasToken) return 0;
    final keep = overrideKeep ?? keepReleasesFor(repoFullName);
    if (keep < 1) return 0;
    final deleted = await api.pruneOldReleases(parts[0], parts[1], keepCount: keep);
    if (deleted > 0) {
      _releasesByRepo.remove(repoFullName);
      final wasLoaded = _releasesLoadedRepos.remove(repoFullName);
      notifyListeners();
      if (wasLoaded) {
        unawaited(ensureReleasesLoaded(repoFullName, forceRefresh: true));
      }
    }
    return deleted;
  }

  Future<({int deletedCount, int failedCount, String? lastError})> deleteSelectedReleases(
    String repoFullName,
    List<ReleaseInfo> releases, {
    bool deleteTags = true,
    void Function(int done, int total)? onProgress,
  }) async {
    final parts = repoFullName.split('/');
    if (parts.length != 2 || !api.hasToken || releases.isEmpty) {
      return (deletedCount: 0, failedCount: 0, lastError: null);
    }
    int deletedCount = 0;
    int failedCount = 0;
    String? lastError;
    final total = releases.length;
    for (int i = 0; i < total; i++) {
      final rel = releases[i];
      try {
        await api.deleteRelease(
          parts[0],
          parts[1],
          rel.id,
          tagName: rel.tagName,
          deleteTag: deleteTags,
        );
        deletedCount++;
      } catch (e) {
        failedCount++;
        lastError = e.toString();
      }
      onProgress?.call(i + 1, total);
    }
    if (deletedCount > 0) {
      try {
        _latestReleaseByRepo[repoFullName] = await api.getLatestRelease(parts[0], parts[1]);
      } catch (_) {
        _latestReleaseByRepo.remove(repoFullName);
      }
      _releasesByRepo.remove(repoFullName);
      _releasesLoadedRepos.remove(repoFullName);
      notifyListeners();
      unawaited(ensureReleasesLoaded(repoFullName, forceRefresh: true));
    }
    return (deletedCount: deletedCount, failedCount: failedCount, lastError: lastError);
  }

  /// Permanently deletes [repoFullName] on GitHub and cleans up all local monitor/config state.
  Future<void> deleteRepoAndCleanup(String repoFullName) async {
    final parts = repoFullName.split('/');
    if (parts.length != 2 || !api.hasToken) {
      throw GitHubApiException(400, 'Tên kho lưu trữ không hợp lệ hoặc chưa có Token.');
    }
    await api.deleteRepo(parts[0], parts[1]);

    final oldGeminiUrl = _geminiUrls.remove(repoFullName);
    if (oldGeminiUrl != null && oldGeminiUrl.trim().isNotEmpty) {
      unawaited(nativeBridge.clearPendingErrorForUrl(oldGeminiUrl.trim()));
    }

    _watchedRepos = _watchedRepos.where((r) => r != repoFullName).toList();
    _runsByRepo.remove(repoFullName);
    _latestReleaseByRepo.remove(repoFullName);
    _releasesByRepo.remove(repoFullName);
    _releasesLoadedRepos.remove(repoFullName);
    _loadingReleasesRepos.remove(repoFullName);
    _preBuildByRepo.remove(repoFullName);
    _versionFileByRepo.remove(repoFullName);
    _displayNames.remove(repoFullName);
    _keepReleasesByRepo.remove(repoFullName);
    _pruneArtifactsByRepo.remove(repoFullName);

    await storage.saveWatchedRepos(_watchedRepos);
    await storage.saveRepoDisplayNames(_displayNames);
    await storage.saveRepoGeminiUrls(_geminiUrls);
    await storage.saveRepoKeepReleasesMap(_keepReleasesByRepo);
    await storage.saveRepoPruneArtifactsMap(_pruneArtifactsByRepo);

    if (_watchedRepos.isEmpty) {
      await _stopForegroundIfNeeded();
      _pollTimer?.cancel();
      _pollTimer = null;
    } else if (activeRunningCount > 0) {
      await _syncForegroundServiceState();
    }
    notifyListeners();
  }

  Future<({int deletedCount, int freedBytes})> pruneRepoArtifactsNow(String repoFullName) async {
    final parts = repoFullName.split('/');
    if (parts.length != 2 || !api.hasToken) return (deletedCount: 0, freedBytes: 0);
    final runs = _runsByRepo[repoFullName] ?? const <WorkflowRunInfo>[];
    final failedIds = runs.where((r) => r.isFailure).map((r) => r.id).toSet();
    return api.pruneActionsArtifacts(parts[0], parts[1], preserveRunIds: failedIds);
  }

  Future<({int deletedReleases, int deletedArtifacts, int freedBytes, int cleanedRepos})> pruneAllReposNow({
    bool pruneReleases = true,
    bool pruneArtifacts = true,
  }) async {
    int totalRel = 0;
    int totalArt = 0;
    int totalBytes = 0;
    int cleanedRepos = 0;
    for (final repoFullName in List<String>.from(_watchedRepos)) {
      bool touched = false;
      if (pruneReleases) {
        final keep = keepReleasesFor(repoFullName);
        if (keep >= 1) {
          try {
            final d = await pruneRepoReleasesNow(repoFullName, overrideKeep: keep);
            if (d > 0) {
              totalRel += d;
              touched = true;
            }
          } catch (_) {}
        }
      }
      if (pruneArtifacts) {
        try {
          final res = await pruneRepoArtifactsNow(repoFullName);
          if (res.deletedCount > 0) {
            totalArt += res.deletedCount;
            totalBytes += res.freedBytes;
            touched = true;
          }
        } catch (_) {}
      }
      if (touched) cleanedRepos++;
    }
    return (
      deletedReleases: totalRel,
      deletedArtifacts: totalArt,
      freedBytes: totalBytes,
      cleanedRepos: cleanedRepos,
    );
  }


  bool get autoFixWithGemini => _autoFixWithGemini;

  Future<void> setAutoFixWithGemini(bool enabled) async {
    _autoFixWithGemini = enabled;
    await storage.saveGeminiAutoFixEnabled(enabled);
    notifyListeners();
    if (activeRunningCount > 0) {
      await _syncForegroundServiceState();
    }
  }

  bool hasReleasesLoaded(String repoFullName) => _releasesLoadedRepos.contains(repoFullName);

  Future<void> ensureReleasesLoaded(String repoFullName, {bool forceRefresh = false}) async {
    if (!api.hasToken) return;
    if (!forceRefresh &&
        (_releasesLoadedRepos.contains(repoFullName) || _loadingReleasesRepos.contains(repoFullName))) {
      return;
    }
    final parts = repoFullName.split('/');
    if (parts.length != 2) return;
    _loadingReleasesRepos.add(repoFullName);
    try {
      final releases = await api.listReleases(parts[0], parts[1], perPage: 20);
      _releasesByRepo[repoFullName] = releases;
      _releasesLoadedRepos.add(repoFullName);
      notifyListeners();
    } catch (_) {
    } finally {
      _loadingReleasesRepos.remove(repoFullName);
    }
  }

  ReleaseAssetInfo? cachedDownloadAssetForRun(WorkflowRunInfo run) {
    final releases = _releasesByRepo[run.repoFullName];
    if (releases == null || releases.isEmpty) return null;
    return _matchDownloadAssetFromReleases(run, releases);
  }

  ReleaseAssetInfo? _matchDownloadAssetFromReleases(
    WorkflowRunInfo run,
    List<ReleaseInfo> releases,
  ) {
    final verHint = _extractVersionHint(run.commitMessage);
    if (verHint != null && verHint.isNotEmpty) {
      final normHint = verHint.toLowerCase().replaceFirst(RegExp(r'^v'), '');
      for (final rel in releases) {
        final normTag = rel.tagName.toLowerCase().replaceFirst(RegExp(r'^v'), '');
        if (normTag == normHint || normTag.contains(normHint) || normHint.contains(normTag)) {
          final asset = rel.apkAsset ?? (rel.assets.isNotEmpty ? rel.assets.first : null);
          if (asset != null) return asset;
        }
      }
    }

    // Fallback: match closest release published right after this run updated/created
    final runTime = run.updatedAt ?? run.createdAt;
    if (runTime != null) {
      ReleaseInfo? best;
      Duration? bestDiff;
      for (final rel in releases) {
        final pub = rel.publishedAt;
        if (pub == null) continue;
        final diff = pub.difference(runTime).abs();
        if (diff <= const Duration(minutes: 45) && (bestDiff == null || diff < bestDiff)) {
          best = rel;
          bestDiff = diff;
        }
      }
      if (best != null) {
        return best.apkAsset ?? (best.assets.isNotEmpty ? best.assets.first : null);
      }
    }
    return null;
  }

  /// Lazily fetches and caches recent GitHub Releases to resolve download links for older builds.
  Future<ReleaseAssetInfo?> findDownloadAssetForRun(WorkflowRunInfo run) async {
    if (!_releasesLoadedRepos.contains(run.repoFullName)) {
      await ensureReleasesLoaded(run.repoFullName);
    }
    return cachedDownloadAssetForRun(run);
  }
  FailedRunReport? reportForRun(int runId) => _failedReports[runId];
  bool isLoadingReport(int runId) => _loadingReportIds.contains(runId);

  Future<void> init() async {
    _notifiedKeys = await storage.getNotifiedRunKeys();
    _displayNames = await storage.getRepoDisplayNames();
    _geminiUrls = await storage.getRepoGeminiUrls();
    _keepReleasesByRepo = await storage.getRepoKeepReleasesMap();
    _pruneArtifactsByRepo = await storage.getRepoPruneArtifactsMap();
    _autoFixWithGemini = await storage.getGeminiAutoFixEnabled();
    _pollSeconds = await storage.getPollSeconds();
    if (_watchedRepos.isEmpty) {
      _watchedRepos = await storage.getWatchedRepos();
    }
    notifyListeners();
    if (api.hasToken && _watchedRepos.isNotEmpty) {
      await refreshAll(silentFirstLoad: !_initialBaselineDone);
      _initialBaselineDone = true;
      _ensureTimer();
    }
  }

  /// Automatically monitors ALL repositories in the user's GitHub account.
  Future<void> syncAllRepos(List<String> allRepoFullNames) async {
    final unique = allRepoFullNames.where((e) => e.contains('/')).toSet().toList();
    _watchedRepos = unique;
    await storage.saveWatchedRepos(_watchedRepos);
    notifyListeners();

    if (api.hasToken && _watchedRepos.isNotEmpty) {
      await refreshAll(silentFirstLoad: !_initialBaselineDone);
      _initialBaselineDone = true;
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
    _releasesByRepo.remove(fullName);
    await storage.saveWatchedRepos(_watchedRepos);
    if (_watchedRepos.isEmpty) {
      await _stopForegroundIfNeeded();
      _pollTimer?.cancel();
      _pollTimer = null;
    }
    notifyListeners();
  }

  static String formatElapsed(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final mins = seconds ~/ 60;
    final rem = seconds % 60;
    return '${mins}p${rem.toString().padLeft(2, '0')}s';
  }

  static String formatRemaining(int remainingSeconds) {
    if (remainingSeconds <= 5) return 'Sắp xong';
    if (remainingSeconds < 60) return '~${remainingSeconds}s';
    final mins = remainingSeconds ~/ 60;
    final rem = remainingSeconds % 60;
    return '~${mins}p${rem.toString().padLeft(2, '0')}s';
  }

  /// Estimates live build percentage from this repo's historical successful build durations.
  BuildProgressEstimate estimateBuildProgress(String fullName, WorkflowRunInfo run) {
    final runs = _runsByRepo[fullName] ?? const <WorkflowRunInfo>[];
    final durations = <int>[];
    for (final r in runs) {
      if (r.isSuccess && r.createdAt != null && r.updatedAt != null) {
        final d = r.updatedAt!.difference(r.createdAt!).inSeconds;
        if (d >= 30 && d <= 1800) durations.add(d);
      }
      if (durations.length >= 3) break;
    }
    final avgSec = durations.isEmpty
        ? 165
        : (durations.reduce((a, b) => a + b) ~/ durations.length).clamp(45, 900);

    final start = run.createdAt ?? run.updatedAt ?? DateTime.now();
    final elapsed = DateTime.now().difference(start).inSeconds.clamp(0, 3600);
    final isQueued = run.status == 'queued';

    int pct;
    if (isQueued) {
      pct = (3 + (elapsed ~/ 5)).clamp(3, 8);
    } else if (elapsed < avgSec * 0.92) {
      pct = ((elapsed / avgSec) * 100).round().clamp(6, 92);
    } else if (elapsed < avgSec * 1.4) {
      final overRatio = (elapsed - avgSec * 0.92) / (avgSec * 0.48);
      pct = (92 + (overRatio * 5).round()).clamp(92, 97);
    } else {
      pct = 98;
    }

    final remainingSec = avgSec - elapsed;
    return BuildProgressEstimate(
      percent: pct,
      elapsedLabel: formatElapsed(elapsed),
      remainingLabel: formatRemaining(remainingSec),
      avgSeconds: avgSec,
      isQueued: isQueued,
    );
  }

  int _notifProgressTickCount = 0;

  void _syncProgressTickTimer() {
    if (activeRunningCount > 0) {
      if (_progressTickTimer != null && _progressTickTimer!.isActive) return;
      _notifProgressTickCount = 0;
      _progressTickTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (activeRunningCount == 0) {
          _progressTickTimer?.cancel();
          _progressTickTimer = null;
          return;
        }
        notifyListeners();
        // Update Android system notification calmly every 12s (every 4th UI tick) to prevent visual jumping
        _notifProgressTickCount++;
        if (_notifProgressTickCount % 4 != 0) return;
        for (final entry in _runsByRepo.entries) {
          if (entry.value.isEmpty) continue;
          final latest = entry.value.first;
          if (!latest.isRunning) continue;
          final fullName = entry.key;
          final prevVer = _latestReleaseByRepo[fullName]?.tagName;
          final targetVer = targetVersionForRun(latest) ?? '#${latest.runNumber}';
          final transition = _formatVersionTransition(prevVer, targetVer);
          final est = estimateBuildProgress(fullName, latest);
          nativeBridge.showAlertNotification(
            id: _repoNotifId(fullName),
            title: displayNameFor(fullName),
            body: '${est.percent}% (${est.remainingLabel}) • $transition',
            status: 'building',
            isError: false,
            openTab: 'projects',
            progress: est.percent,
            silentUpdate: true,
          );
        }
      });
    } else {
      _progressTickTimer?.cancel();
      _progressTickTimer = null;
    }
  }

  static int _repoNotifId(String fullName) => (fullName.hashCode.abs() % 80000) + 1000;

  String _filesSuffix(String fullName) {
    final count = _lastPushedFilesByRepo[fullName];
    return (count != null && count > 0) ? ' • $count tệp' : '';
  }

  /// Automatically cancels any active workflow run on this repo that hasn't reached [maxPercent]% yet
  /// before a newer commit is pushed, avoiding wasted runner minutes while keeping >=20% builds intact.
  Future<int> cancelEarlyRunningBuilds(String fullName, {int maxPercent = 20}) async {
    if (!api.hasToken) return 0;
    final parts = fullName.split('/');
    if (parts.length != 2) return 0;
    final owner = parts[0];
    final repo = parts[1];

    int canceled = 0;
    try {
      final runs = await api.listWorkflowRuns(owner, repo, perPage: 6);
      if (runs.isEmpty) return 0;
      final sorted = List<WorkflowRunInfo>.from(runs)
        ..sort((a, b) => b.runNumber.compareTo(a.runNumber));
      _runsByRepo[fullName] = sorted;

      for (final r in sorted) {
        if (!r.isRunning) continue;
        final est = estimateBuildProgress(fullName, r);
        if (est.percent < maxPercent) {
          final ok = await api.cancelWorkflowRun(owner, repo, r.id);
          if (ok) {
            canceled++;
            // Suppress red failure/cancelled notification for intentionally auto-canceled runs
            for (final k in ['${r.id}_running', '${r.id}_failure_cancelled']) {
              _notifiedKeys.add(k);
              await storage.markRunNotified(k);
            }
          }
        }
      }
    } catch (_) {}
    return canceled;
  }

  Future<void> trackFreshPush(
    String fullName, {
    int? pushedFilesCount,
    String? targetVersion,
  }) async {
    if (pushedFilesCount != null && pushedFilesCount > 0) {
      _lastPushedFilesByRepo[fullName] = pushedFilesCount;
    }
    setPreBuildStage(
      fullName,
      label: 'Đã đẩy • Chờ build',
      percent: 2,
      targetVersion: targetVersion,
      preserveStartTime: true,
    );
    await nativeBridge.requestNotificationPermission();
    await watchRepo(fullName, triggerImmediate: false);
    final repoName = fullName.split('/').last;
    final currentVer = _latestReleaseByRepo[fullName]?.tagName;
    final rawTarget = (targetVersion ?? '').trim();
    final targetLabel = rawTarget.isNotEmpty
        ? (rawTarget.startsWith('v') ? rawTarget : 'v$rawTarget')
        : 'Bản mới';
    final transition = _formatVersionTransition(currentVer, targetLabel);

    // Fire ONE clean build notification for this repo (will be replaced in-place by Done/Error using same ID!)
    await nativeBridge.showAlertNotification(
      id: _repoNotifId(fullName),
      title: displayNameFor(fullName),
      body: '5% • Đang build • $transition${_filesSuffix(fullName)}',
      status: 'building',
      isError: false,
      openTab: 'projects',
      progress: 5,
    );
    await nativeBridge.startMonitorService(
      title: 'GitHub Push - DNT',
      body: 'Đang theo dõi tiến trình build nền...',
    );
    _serviceRunning = true;
    notifyListeners();

    _fastModeUntil = DateTime.now().add(const Duration(minutes: 2));
    // Rapid burst polling right after push so the blue "Đang build" notification appears within seconds
    for (final delaySec in const [2, 5, 9]) {
      late final Timer t;
      t = Timer(Duration(seconds: delaySec), () async {
        _burstTimers.remove(t);
        final alreadyRunning = (_runsByRepo[fullName] ?? const <WorkflowRunInfo>[])
            .any((r) => r.isRunning);
        if (!alreadyRunning || delaySec == 2) {
          await refreshRepo(fullName, silentFirstLoad: false);
          await _syncForegroundServiceState();
        }
      });
      _burstTimers.add(t);
    }
    _ensureTimer();
  }

  int _desiredPollIntervalSec() {
    final inFastWindow = _fastModeUntil != null && DateTime.now().isBefore(_fastModeUntil!);
    if (activeRunningCount > 0 || inFastWindow) {
      return _pollSeconds;
    }
    // Back off 4x when idle to save battery & GitHub API quota
    return (_pollSeconds * 4).clamp(45, 120);
  }

  void _ensureTimer() {
    final desired = _desiredPollIntervalSec();
    if (_pollTimer != null && _pollTimer!.isActive && _activeTimerIntervalSec == desired) {
      return;
    }
    _restartTimer();
  }

  void _restartTimer() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _activeTimerIntervalSec = 0;
    if (_watchedRepos.isEmpty || !api.hasToken) return;
    final interval = _desiredPollIntervalSec();
    _activeTimerIntervalSec = interval;
    _pollTimer = Timer.periodic(Duration(seconds: interval), (_) {
      refreshAll(silentFirstLoad: false);
    });
  }

  Future<void> refreshAll({bool silentFirstLoad = false, bool forceReleaseRefresh = false}) async {
    if (_isPolling || !api.hasToken || _watchedRepos.isEmpty) return;
    if (!forceReleaseRefresh) {
      final policy = await storage.getNetworkPolicy();
      final allowed = await nativeBridge.isNetworkAllowed(policy);
      if (!allowed) return;
    }
    _isPolling = true;
    try {
      // Prioritize actively building repos first so their status updates immediately
      final list = List<String>.from(_watchedRepos)
        ..sort((a, b) {
          final aRun = (_runsByRepo[a]?.isNotEmpty ?? false) && _runsByRepo[a]!.first.isRunning;
          final bRun = (_runsByRepo[b]?.isNotEmpty ?? false) && _runsByRepo[b]!.first.isRunning;
          if (aRun == bRun) return 0;
          return aRun ? -1 : 1;
        });
      const batchSize = 4;
      for (int i = 0; i < list.length; i += batchSize) {
        final end = (i + batchSize > list.length) ? list.length : i + batchSize;
        await Future.wait(
          list.sublist(i, end).map(
                (repo) => refreshRepo(
                  repo,
                  silentFirstLoad: silentFirstLoad,
                  forceReleaseRefresh: forceReleaseRefresh,
                ),
              ),
        );
      }
      await _syncForegroundServiceState();
      _ensureTimer();
    } finally {
      _isPolling = false;
    }
  }

  static String? _extractVersionHint(String text) {
    final m = RegExp(r'v?(\d+\.\d+(?:\.\d+)?)').firstMatch(text);
    return m != null ? 'v${m.group(1)}' : null;
  }

  static String? _parseVersionFromRepoFile(String path, String text) {
    if (path == 'pubspec.yaml') {
      final m = RegExp(r'^version:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?)', multiLine: true)
          .firstMatch(text);
      return m != null ? 'v${m.group(1)}' : null;
    }
    if (path.endsWith('build.gradle.kts') || path.endsWith('build.gradle')) {
      final m = RegExp(r'versionName\s*=?\s*[\x22\x27]([0-9]+\.[0-9]+(?:\.[0-9]+)?)[\x22\x27]')
          .firstMatch(text);
      return m != null ? 'v${m.group(1)}' : null;
    }
    final m = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(text);
    return m != null ? 'v${m.group(1)}' : null;
  }

  String? targetVersionForRun(WorkflowRunInfo run) {
    final fromCommit = _extractVersionHint(run.commitMessage);
    if (fromCommit != null) return fromCommit;
    return _resolvedVersionByRunId[run.id];
  }

  Future<String?> _resolveRunVersionFromRepo(
    String fullName,
    String owner,
    String repo,
    WorkflowRunInfo run,
  ) async {
    final fromCommit = _extractVersionHint(run.commitMessage);
    if (fromCommit != null) return fromCommit;
    if (_resolvedVersionByRunId.containsKey(run.id)) {
      return _resolvedVersionByRunId[run.id];
    }
    if (_resolvingVersionRunIds.contains(run.id)) return null;
    _resolvingVersionRunIds.add(run.id);
    try {
      final ref = run.headSha.trim().isNotEmpty ? run.headSha.trim() : run.headBranch;
      final preferred = _versionFileByRepo[fullName];
      final candidates = <String>[
        if (preferred != null) preferred,
        'pubspec.yaml',
        'app/build.gradle.kts',
        'app/build.gradle',
        'manifest.json',
        'package.json',
      ];
      final seen = <String>{};
      String? resolved;
      for (final path in candidates) {
        if (!seen.add(path)) continue;
        try {
          final content = await api.getFileTextContent(owner, repo, ref, path);
          final parsed = _parseVersionFromRepoFile(path, content);
          if (parsed != null) {
            resolved = parsed;
            _versionFileByRepo[fullName] = path;
            break;
          }
        } catch (_) {
          // Try next version file candidate
        }
      }
      _resolvedVersionByRunId[run.id] = resolved;
      if (_resolvedVersionByRunId.length > 80) {
        _resolvedVersionByRunId.remove(_resolvedVersionByRunId.keys.first);
      }
      return resolved;
    } finally {
      _resolvingVersionRunIds.remove(run.id);
    }
  }

  static String _formatVersionTransition(String? currentVer, String targetVer) {
    final cur = (currentVer ?? '').trim();
    final tgt = targetVer.trim();
    if (cur.isNotEmpty && cur != tgt) {
      return '$cur → $tgt';
    }
    if (cur.isNotEmpty) {
      return tgt;
    }
    return 'Mới → $tgt';
  }

  Future<void> refreshRepo(String fullName, {bool silentFirstLoad = false, bool forceReleaseRefresh = false}) async {
    if (!api.hasToken) return;
    final parts = fullName.split('/');
    if (parts.length != 2) return;
    final owner = parts[0];
    final repo = parts[1];

    try {
      // Ensure we know the current latest release version before building notifications
      if (!_latestReleaseByRepo.containsKey(fullName)) {
        final existingRel = await api.getLatestRelease(owner, repo);
        _latestReleaseByRepo[fullName] = existingRel;
      }
      final prevVer = _latestReleaseByRepo[fullName]?.tagName;

      // Fetch up to 6 recent runs per project so expanding a project card shows recent builds/errors
      final runs = await api.listWorkflowRuns(owner, repo, perPage: 6);
      if (runs.isEmpty) {
        _runsByRepo[fullName] = const <WorkflowRunInfo>[];
        notifyListeners();
        return;
      }

      final sorted = List<WorkflowRunInfo>.from(runs)
        ..sort((a, b) => b.runNumber.compareTo(a.runNumber));
      var latest = sorted.first;

      // If GitHub Actions already published the Release APK and is only running post-job cache saving,
      // mark the run completed immediately so the user doesn't wait on cache-save %.
      if (latest.isRunning && targetVersionForRun(latest) == null) {
        await _resolveRunVersionFromRepo(fullName, owner, repo, latest);
      }

      bool earlyCompletedFromRelease = false;
      if (latest.isRunning) {
        final startedAt = latest.createdAt ?? latest.updatedAt;
        final estEarly = estimateBuildProgress(fullName, latest);
        if (estEarly.percent >= 55) {
          final liveRel = await api.getLatestRelease(owner, repo);
          if (liveRel != null) {
            final targetHint = targetVersionForRun(latest) ?? '';
            final normTag = liveRel.tagName.trim().toLowerCase().replaceFirst(RegExp(r'^v'), '');
            final normTarget = targetHint.trim().toLowerCase().replaceFirst(RegExp(r'^v'), '');
            final versionMatches = normTarget.isNotEmpty &&
                normTag.isNotEmpty &&
                (normTag == normTarget || normTag.startsWith('$normTarget+') || normTarget.startsWith('$normTag+'));
            final publishedAfterStart = liveRel.publishedAt != null &&
                startedAt != null &&
                liveRel.publishedAt!.isAfter(startedAt);
            if (publishedAfterStart || (versionMatches && liveRel.tagName != prevVer)) {
              _latestReleaseByRepo[fullName] = liveRel;
              latest = latest.copyWithStatus('completed', 'success');
              sorted[0] = latest;
              earlyCompletedFromRelease = true;
            }
          }
        }
      }

      _runsByRepo[fullName] = sorted;
      if (latest.isRunning) {
        _preBuildByRepo.remove(fullName);
      }

      final stateBucket = latest.isRunning
          ? 'running'
          : (latest.isSuccess ? 'success' : 'failure_${latest.conclusion}');
      final runKey = '${latest.id}_$stateBucket';

      if (!_notifiedKeys.contains(runKey)) {
        _notifiedKeys.add(runKey);
        await storage.markRunNotified(runKey);

        if (!silentFirstLoad) {
          if (latest.isRunning) {
            final targetVer = targetVersionForRun(latest) ?? '#${latest.runNumber}';
            final activeChatUrl = geminiChatUrlFor(fullName);
            if (activeChatUrl != null && activeChatUrl.isNotEmpty) {
              unawaited(nativeBridge.clearPendingGeminiError(activeChatUrl));
            }
            final transition = _formatVersionTransition(prevVer, targetVer);
            final est = estimateBuildProgress(fullName, latest);
            await nativeBridge.showAlertNotification(
              id: _repoNotifId(fullName),
              title: displayNameFor(fullName),
              body: '${est.percent}% (${est.remainingLabel}) • $transition',
              status: 'building',
              isError: false,
              openTab: 'projects',
              progress: est.percent,
            );
          } else if (latest.isSuccess) {
            _lastPushedFilesByRepo.remove(fullName);
            _autoFixAttempts.remove(fullName);
            final doneChatUrl = geminiChatUrlFor(fullName);
            if (doneChatUrl != null && doneChatUrl.isNotEmpty) {
              unawaited(nativeBridge.clearPendingGeminiError(doneChatUrl));
            }
            final rel = earlyCompletedFromRelease
                ? _latestReleaseByRepo[fullName]
                : await api.getLatestRelease(owner, repo);
            _latestReleaseByRepo[fullName] = rel;
            final newVer = (rel != null && rel.tagName.isNotEmpty)
                ? rel.tagName
                : (targetVersionForRun(latest) ?? '#${latest.runNumber}');
            final transition = _formatVersionTransition(prevVer, newVer);
            await nativeBridge.showAlertNotification(
              id: _repoNotifId(fullName),
              title: displayNameFor(fullName),
              body: 'Hoàn thành • $transition',
              status: 'success',
              isError: false,
              openTab: 'projects',
            );
            onRepoBuildSuccess?.call(fullName);
            if (_releasesLoadedRepos.contains(fullName)) {
              unawaited(ensureReleasesLoaded(fullName, forceRefresh: true));
            }
            // Auto-prune old GitHub Releases & Actions Artifacts per project config
            final keepRel = keepReleasesFor(fullName);
            if (keepRel >= 1) {
              unawaited(pruneRepoReleasesNow(fullName, overrideKeep: keepRel).catchError((_) => 0));
            }
            if (pruneArtifactsFor(fullName)) {
              unawaited(
                pruneRepoArtifactsNow(fullName)
                    .catchError((_) => (deletedCount: 0, freedBytes: 0)),
              );
            }
          } else if (latest.isCancelled) {
            _lastPushedFilesByRepo.remove(fullName);
            final targetVer = targetVersionForRun(latest) ?? '#${latest.runNumber}';
            final transition = _formatVersionTransition(prevVer, targetVer);
            await nativeBridge.showAlertNotification(
              id: _repoNotifId(fullName),
              title: displayNameFor(fullName),
              body: '$transition • Đã hủy build',
              status: 'cancelled',
              isError: false,
              openTab: 'projects',
              silentUpdate: true,
            );
          } else if (latest.isFailure) {
            _lastPushedFilesByRepo.remove(fullName);
            final report = await fetchFailedRunReport(latest);
            final targetVer = targetVersionForRun(latest) ?? '#${latest.runNumber}';
            final transition = _formatVersionTransition(prevVer, targetVer);
            final failedStep = report.failedJobs.isNotEmpty &&
                    report.failedJobs.first.failedSteps.isNotEmpty
                ? report.failedJobs.first.failedSteps.first
                : '';
            final bodyText = failedStep.isNotEmpty
                ? '$transition • Lỗi: $failedStep'
                : '$transition • Build bị lỗi';
            await nativeBridge.showAlertNotification(
              id: _repoNotifId(fullName),
              title: displayNameFor(fullName),
              body: bodyText,
              status: 'error',
              isError: true,
              openTab: 'projects',
            );
            final chatUrl = geminiChatUrlFor(fullName);
            final lastAtt = _autoFixAttemptAt[fullName];
            if (lastAtt != null && DateTime.now().difference(lastAtt) > const Duration(minutes: 15)) {
              _autoFixAttempts.remove(fullName);
              _autoFixAttemptAt.remove(fullName);
            }
            final tries = _autoFixAttempts[fullName] ?? 0;
            final runTime = latest.updatedAt ?? latest.createdAt;
            final isFreshFailure = runTime == null ||
                DateTime.now().difference(runTime) <= const Duration(minutes: 8);
            if (_autoFixWithGemini &&
                chatUrl != null &&
                isFreshFailure &&
                tries < 3 &&
                !_autoFixDispatchedRunIds.contains(latest.id)) {
              _autoFixDispatchedRunIds.add(latest.id);
              _autoFixAttempts[fullName] = tries + 1;
              _autoFixAttemptAt[fullName] = DateTime.now();
              await nativeBridge.sendErrorToGeminiTab(
                url: chatUrl,
                prompt: report.aiReadyPrompt,
                autoDownloadZip: true,
              );
            }
          }
        }
      }

      if (forceReleaseRefresh && latest.isSuccess) {
        final rel = await api.getLatestRelease(owner, repo);
        _latestReleaseByRepo[fullName] = rel;
      }
      if (!silentFirstLoad) {
        await _syncForegroundServiceState();
      }
      _syncProgressTickTimer();
      notifyListeners();
    } catch (_) {}
  }

  Future<FailedRunReport> fetchFailedRunReport(WorkflowRunInfo run, {bool forceRefresh = false}) async {
    final cached = _failedReports[run.id];
    if (!forceRefresh &&
        cached != null &&
        !cached.rawErrorExcerpt.startsWith('Không có dữ liệu log')) {
      return cached;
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

      // Fallback: if per-job log endpoint returned empty, download & extract run logs ZIP
      if (jobLogs.isEmpty) {
        final zipLogText = await api.downloadRunLogsFallback(
          owner,
          repo,
          run.id,
          preferredJobNames: targetJobs.map((j) => j.name).toList(),
        );
        if (zipLogText.isNotEmpty) {
          final fallbackId = targetJobs.isNotEmpty ? targetJobs.first.id : run.id;
          final fallbackTitle = targetJobs.isNotEmpty ? targetJobs.first.name : run.name;
          jobLogs[fallbackId] = zipLogText;
          rawBuffer.writeln('=== $fallbackTitle ===');
          rawBuffer.writeln(ErrorLogExtractor.extractErrorExcerpt(zipLogText, maxChars: 6000));
          rawBuffer.writeln('');
        }
      }

      // Layer 3 fallback: fetch GitHub Check Run annotations (captures startup/billing/YAML errors with 0 steps)
      if (jobLogs.isEmpty) {
        for (final job in targetJobs.take(4)) {
          final annotations = await api.listJobAnnotations(owner, repo, job.id);
          if (annotations.isNotEmpty) {
            final text = annotations.join('\n');
            jobLogs[job.id] = text;
            rawBuffer.writeln('=== ${job.name} (Annotations) ===');
            rawBuffer.writeln(text);
            rawBuffer.writeln('');
          }
        }
      }

      final diagReason = api.lastLogError;
      final aiPrompt = ErrorLogExtractor.buildAiFixPrompt(
        run: run,
        failedJobs: failedJobs,
        jobLogs: jobLogs,
        logErrorReason: diagReason,
      );

      final emptyFallback = (diagReason != null && diagReason.isNotEmpty)
          ? 'Không có dữ liệu log chi tiết từ GitHub Actions ($diagReason).'
          : 'Không có dữ liệu log chi tiết từ GitHub Actions.';

      final report = FailedRunReport(
        run: run,
        failedJobs: failedJobs,
        aiReadyPrompt: aiPrompt,
        rawErrorExcerpt: rawBuffer.toString().trim().isEmpty
            ? emptyFallback
            : rawBuffer.toString().trim(),
      );
      // Never permanently cache an empty-log report so user retries actually re-fetch!
      if (jobLogs.isNotEmpty) {
        _failedReports[run.id] = report;
      } else {
        _failedReports.remove(run.id);
      }
      return report;
    } finally {
      _loadingReportIds.remove(run.id);
      notifyListeners();
    }
  }

  Future<void> _syncForegroundServiceState() async {
    final activePayload = <Map<String, dynamic>>[];
    for (final entry in _runsByRepo.entries) {
      final fullName = entry.key;
      final runs = entry.value;
      if (runs.isEmpty) continue;
      final latest = runs.first;
      if (!latest.isRunning) continue;
      final prevVer = _latestReleaseByRepo[fullName]?.tagName;
      final targetVer = targetVersionForRun(latest) ?? '#${latest.runNumber}';
      final transition = _formatVersionTransition(prevVer, targetVer);
      final est = estimateBuildProgress(fullName, latest);
      final startMs = (latest.createdAt ?? latest.updatedAt ?? DateTime.now()).millisecondsSinceEpoch;
      activePayload.add({
        'notifId': _repoNotifId(fullName),
        'repoFullName': fullName,
        'displayName': displayNameFor(fullName),
        'runId': latest.id,
        'runNumber': latest.runNumber,
        'startedAtMs': startMs,
        'avgSeconds': est.avgSeconds,
        'transition': transition,
        'percent': est.percent,
        'elapsedLabel': est.elapsedLabel,
        'remainingLabel': est.remainingLabel,
        'isQueued': est.isQueued,
        'autoFixWithGemini': _autoFixWithGemini,
        'geminiChatUrl': geminiChatUrlFor(fullName) ?? '',
        'commitMessage': latest.commitMessage,
        'headBranch': latest.headBranch,
        'headSha': latest.headSha,
        'keepReleases': keepReleasesFor(fullName),
        'pruneArtifacts': pruneArtifactsFor(fullName),
      });
    }

    await nativeBridge.syncActiveBuilds(
      token: api.token,
      activeRuns: activePayload,
    );

    if (activePayload.isNotEmpty) {
      _serviceRunning = true;
      notifyListeners();
    } else {
      await _stopForegroundIfNeeded();
    }
  }

  Future<void> _stopForegroundIfNeeded() async {
    if (_serviceRunning) {
      if (isBackgroundWatcherActive?.call() == true) {
        _serviceRunning = false;
        await onRestoreIdleWatcherNotification?.call();
      } else {
        await nativeBridge.stopMonitorService();
        _serviceRunning = false;
      }
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _progressTickTimer?.cancel();
    for (final t in _burstTimers) {
      t.cancel();
    }
    _burstTimers.clear();
    super.dispose();
  }
}
