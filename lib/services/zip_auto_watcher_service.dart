import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../core/app_version.dart';
import '../core/models.dart';
import 'build_monitor_manager.dart';
import 'github_api_service.dart';
import 'local_kotlin_builder_service.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class PendingZipUpdate {
  final String signature;
  final String zipPath;
  final String zipName;
  final GitHubRepo? matchedRepo; // null means brand-new project not yet on GitHub
  final String matchReason;
  final bool isHighConfidence;
  final String suggestedRepoName;
  final String? detectedVersion;
  final String? remoteVersion;
  final List<StagedFile> stagedFiles;
  final int changedCount;
  bool isPushing;

  PendingZipUpdate({
    required this.signature,
    required this.zipPath,
    required this.zipName,
    required this.matchedRepo,
    required this.matchReason,
    required this.isHighConfidence,
    required this.suggestedRepoName,
    required this.detectedVersion,
    required this.remoteVersion,
    required this.stagedFiles,
    required this.changedCount,
    this.isPushing = false,
  });

  bool get isNewProject => matchedRepo == null;
}

class _RepoMatchOutcome {
  final GitHubRepo? repo;
  final String reason;
  final bool highConfidence;

  const _RepoMatchOutcome({
    required this.repo,
    required this.reason,
    required this.highConfidence,
  });
}

class ZipCleanupResult {
  final int deletedCount;
  final List<String> deletedNames;

  const ZipCleanupResult({
    required this.deletedCount,
    required this.deletedNames,
  });
}

Future<Map<String, Uint8List>> _decodeWatcherZipInIsolate(Uint8List zipBytes) {
  return Isolate.run<Map<String, Uint8List>>(() {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final out = <String, Uint8List>{};
    for (final item in archive) {
      if (!item.isFile) continue;
      var norm = item.name.replaceAll('\\', '/').trim();
      while (norm.startsWith('/')) {
        norm = norm.substring(1);
      }
      if (norm.isEmpty || ZipAutoWatcherService._isJunkPath(norm)) continue;
      final content = item.content;
      if (content is List<int>) {
        out[norm] = Uint8List.fromList(content);
      }
    }
    return out;
  });
}

class ZipAutoWatcherService extends ChangeNotifier {

  final GitHubApiService api;
  final StorageService storage;
  final NativeBridgeService nativeBridge;
  final BuildMonitorManager monitor;
  final LocalKotlinBuilderService? localBuilder;

  bool enabled = false;
  String mode = 'ask'; // 'ask' or 'auto'
  String watchFolder = '/storage/emulated/0/Download';
  bool deleteZipAfterPush = false;
  bool keepLatestZipOnly = true;
  bool strictRuleOnly = false;
  int maxZipSizeMb = 200; // 0 = unlimited
  int scanIntervalSeconds = 3;
  int cancelOldBuildMaxPercent = 20; // 0 = disabled, 1..95 = cancel older build if < %
  bool geminiContinuousZipWatch = false;
  Map<String, bool> _repoAutoMonitor = <String, bool>{};
  Map<String, String> repoRules = <String, String>{}; // keyword -> repoFullName
  bool hasPermission = false;
  bool isScanning = false;
  String? lastScanStatus;

  Timer? _timer;
  Timer? _debounceScanTimer;
  StreamSubscription<FileSystemEvent>? _dirSub;
  List<GitHubRepo> _repos = <GitHubRepo>[];
  List<GitHubRepo> get repos => List.unmodifiable(_repos);
  DateTime? _lastEmptyRepoFetchAt;
  DateTime? _lastPermCheckAt;
  Set<String> _processed = <String>{};
  final Map<String, DateTime> _failedPushCooldown = <String, DateTime>{};
  final List<PendingZipUpdate> _pendingUpdates = <PendingZipUpdate>[];

  ZipAutoWatcherService({
    required this.api,
    required this.storage,
    required this.nativeBridge,
    required this.monitor,
    this.localBuilder,
  });

  List<PendingZipUpdate> get pendingUpdates => List.unmodifiable(_pendingUpdates);
  int? get maxWatchedZipBytes => maxZipSizeMb <= 0 ? null : maxZipSizeMb * 1024 * 1024;
  bool get fullAutoModeActive => enabled && mode == 'auto' && geminiContinuousZipWatch;

  static const int maxAutoMonitorRepos = 5;
  bool _repoAutoMonitorLoaded = false;

  int get enabledAutoMonitorCount =>
      _repoAutoMonitor.values.where((v) => v == true).length;

  bool _enforceMaxCapInMemory([Iterable<String>? extra]) {
    final ordered = <String>[
      ...monitor.configuredGeminiRepos,
      ..._repos.map((r) => r.fullName).where((n) => !monitor.configuredGeminiRepos.contains(n)),
      if (extra != null) ...extra,
    ].toSet().toList();
    bool changed = false;
    // First-time seed ONLY when the user has never configured per-project toggles yet
    if (_repoAutoMonitor.isEmpty && ordered.isNotEmpty) {
      for (int i = 0; i < ordered.length; i++) {
        _repoAutoMonitor[ordered[i]] = i < maxAutoMonitorRepos;
      }
      return true;
    }
    // Enforce cap strictly across saved `true` entries (preferring configured Gemini repos first)
    final trueKeys = <String>[
      ...monitor.configuredGeminiRepos.where((k) => _repoAutoMonitor[k] == true),
      ..._repoAutoMonitor.entries
          .where((e) => e.value == true && !monitor.configuredGeminiRepos.contains(e.key))
          .map((e) => e.key),
    ];
    if (trueKeys.length > maxAutoMonitorRepos) {
      for (int i = maxAutoMonitorRepos; i < trueKeys.length; i++) {
        _repoAutoMonitor[trueKeys[i]] = false;
        changed = true;
      }
    }
    return changed;
  }

  void updateRepos(List<GitHubRepo> repos) {
    _repos = List<GitHubRepo>.from(repos);
    if (!_repoAutoMonitorLoaded) return;
    if (_enforceMaxCapInMemory()) {
      storage.saveRepoGeminiAutoDownloadMap(_repoAutoMonitor);
      syncGeminiContinuousWatchToNative();
      notifyListeners();
    }
  }

  Future<void> init() async {
    enabled = await storage.getAutoWatchEnabled();
    mode = await storage.getAutoPushMode();
    deleteZipAfterPush = await storage.getDeleteZipAfterPush();
    keepLatestZipOnly = await storage.getKeepLatestZipOnly();
    strictRuleOnly = await storage.getStrictRuleOnly();
    maxZipSizeMb = await storage.getMaxZipSizeMb();
    scanIntervalSeconds = await storage.getZipScanSeconds();
    cancelOldBuildMaxPercent = await storage.getCancelOldBuildMaxPercent();
    geminiContinuousZipWatch = await storage.getGeminiContinuousZipWatch();
    _repoAutoMonitor = await storage.getRepoGeminiAutoDownloadMap();
    _repoAutoMonitorLoaded = true;
    if (_enforceMaxCapInMemory()) {
      await storage.saveRepoGeminiAutoDownloadMap(_repoAutoMonitor);
    }
    await syncGeminiContinuousWatchToNative();
    repoRules = await storage.getZipRepoRules();
    final savedFolder = await storage.getWatchFolder();
    watchFolder = (savedFolder != null && savedFolder.isNotEmpty)
        ? savedFolder
        : await nativeBridge.getDefaultDownloadDir();
    _processed = await storage.getProcessedZipSignatures();
    hasPermission = await nativeBridge.hasStoragePermission();

    if (enabled && hasPermission && api.hasToken) {
      await _baselineExistingZipsIfFirstRun();
      await ensureForegroundWatcherRunning();
      _startTimer();
    }
    notifyListeners();
  }

  Future<void> ensureForegroundWatcherRunning() async {
    if (!enabled || !hasPermission || !api.hasToken) return;
    if (monitor.activeRunningCount > 0) return;
    await nativeBridge.startMonitorService(
      title: 'Đang canh thư mục ZIP mới',
      body: mode == 'auto'
          ? 'Tự đẩy ngay khi tải ZIP (quét mỗi ${scanIntervalSeconds}s).'
          : 'Hỏi xác nhận khi tải ZIP (quét mỗi ${scanIntervalSeconds}s).',
    );
  }

  Future<void> refreshPermission() async {
    hasPermission = await nativeBridge.hasStoragePermission();
    if (enabled && hasPermission && api.hasToken) {
      await ensureForegroundWatcherRunning();
      _startTimer();
    }
    notifyListeners();
  }

  Future<bool> setEnabled(bool value) async {
    if (value) {
      hasPermission = await nativeBridge.hasStoragePermission();
      if (!hasPermission) {
        await nativeBridge.requestStoragePermission();
        notifyListeners();
        return false;
      }
      await nativeBridge.requestNotificationPermission();
      enabled = true;
      await storage.setAutoWatchEnabled(true);
      await _baselineExistingZipsIfFirstRun();
      await nativeBridge.startMonitorService(
        title: 'Đang canh thư mục ZIP mới',
        body: mode == 'auto'
            ? 'Tự động đẩy lên GitHub khi có bản cập nhật mới.'
            : 'Sẽ hỏi xác nhận khi phát hiện bản ZIP mới.',
      );
      _startTimer();
    } else {
      enabled = false;
      await storage.setAutoWatchEnabled(false);
      _stopWatcher();
      if (monitor.activeRunningCount == 0) {
        await nativeBridge.stopMonitorService();
      }
    }
    notifyListeners();
    return true;
  }

  Future<void> setMode(String newMode) async {
    mode = newMode == 'auto' ? 'auto' : 'ask';
    await storage.setAutoPushMode(mode);
    if (enabled) {
      await nativeBridge.startMonitorService(
        title: 'Đang canh thư mục ZIP mới',
        body: mode == 'auto'
            ? 'Tự động đẩy lên GitHub khi có bản cập nhật mới.'
            : 'Sẽ hỏi xác nhận khi phát hiện bản ZIP mới.',
      );
    }
    notifyListeners();
  }

  Future<void> setDeleteZipAfterPush(bool value) async {
    deleteZipAfterPush = value;
    await storage.setDeleteZipAfterPush(value);
    notifyListeners();
  }

  Future<void> setKeepLatestZipOnly(bool value) async {
    keepLatestZipOnly = value;
    await storage.setKeepLatestZipOnly(value);
    notifyListeners();
  }

  Future<void> setStrictRuleOnly(bool value) async {
    strictRuleOnly = value;
    await storage.setStrictRuleOnly(value);
    notifyListeners();
  }

  Future<void> setMaxZipSizeMb(int mb) async {
    maxZipSizeMb = mb < 0 ? 0 : mb;
    await storage.setMaxZipSizeMb(maxZipSizeMb);
    notifyListeners();
  }

  Future<void> setCancelOldBuildMaxPercent(int percent) async {
    cancelOldBuildMaxPercent = percent.clamp(0, 95);
    await storage.setCancelOldBuildMaxPercent(cancelOldBuildMaxPercent);
    notifyListeners();
  }

  bool isRepoAutoMonitorEnabled(String repoFullName) {
    return _repoAutoMonitor[repoFullName] == true;
  }

  Future<bool> setRepoAutoMonitor(
    String repoFullName,
    bool enabled, {
    Iterable<String>? knownRepos,
  }) async {
    if (enabled && !isRepoAutoMonitorEnabled(repoFullName)) {
      final activeCount = _repoAutoMonitor.entries
          .where((e) => e.value == true && e.key != repoFullName)
          .length;
      if (activeCount >= maxAutoMonitorRepos) {
        return false;
      }
    }
    _repoAutoMonitorLoaded = true;
    _repoAutoMonitor[repoFullName] = enabled;
    notifyListeners();
    await storage.saveRepoGeminiAutoDownloadMap(_repoAutoMonitor);
    await syncGeminiContinuousWatchToNative();
    return true;
  }

  Future<void> setAllReposAutoMonitor(Iterable<String> repoFullNames, bool enabled) async {
    // Clear all previous entries first so stale keys can never hold hidden slots
    for (final k in _repoAutoMonitor.keys.toList()) {
      _repoAutoMonitor[k] = false;
    }
    final list = repoFullNames.toList();
    int kept = 0;
    for (final fullName in list) {
      if (enabled && kept < maxAutoMonitorRepos) {
        _repoAutoMonitor[fullName] = true;
        kept++;
      } else {
        _repoAutoMonitor[fullName] = false;
      }
    }
    _repoAutoMonitorLoaded = true;
    notifyListeners();
    await storage.saveRepoGeminiAutoDownloadMap(_repoAutoMonitor);
    await syncGeminiContinuousWatchToNative();
  }

  String _lastSyncedVersionsSig = '';
  bool _monitorVersionListenerBound = false;

  void _onMonitorVersionChanged() {
    if (!_repoAutoMonitorLoaded) return;
    final sig = _buildProjectVersionsMap().entries.map((e) => '${e.key}=${e.value}').join('|');
    if (sig != _lastSyncedVersionsSig) {
      syncGeminiContinuousWatchToNative();
    }
  }

  Map<String, String> _buildProjectVersionsMap() {
    final versions = <String, String>{};
    for (final repo in monitor.configuredGeminiRepos) {
      final u = monitor.geminiChatUrlFor(repo);
      if (u != null && u.trim().isNotEmpty) {
        final ver = monitor.currentVersionFor(repo);
        if (ver.isNotEmpty) {
          versions[u.trim()] = ver;
        }
      }
    }
    return versions;
  }

  Future<void> syncGeminiContinuousWatchToNative() async {
    if (!_monitorVersionListenerBound) {
      _monitorVersionListenerBound = true;
      monitor.addListener(_onMonitorVersionChanged);
    }
    final restrict = _repoAutoMonitor.values.any((v) => v == false);
    final allowedUrls = <String>[];
    for (final repo in monitor.configuredGeminiRepos) {
      if (isRepoAutoMonitorEnabled(repo)) {
        final u = monitor.geminiChatUrlFor(repo);
        if (u != null && u.trim().isNotEmpty) {
          allowedUrls.add(u.trim());
        }
      }
    }
    final versions = _buildProjectVersionsMap();
    _lastSyncedVersionsSig = versions.entries.map((e) => '${e.key}=${e.value}').join('|');
    await nativeBridge.setGeminiContinuousZipWatch(
      geminiContinuousZipWatch,
      allowedUrls: allowedUrls,
      restrictToAllowedUrls: restrict,
      projectVersions: versions,
    );
  }

  Future<void> setGeminiContinuousZipWatch(bool value) async {
    geminiContinuousZipWatch = value;
    await storage.setGeminiContinuousZipWatch(value);
    await syncGeminiContinuousWatchToNative();
    notifyListeners();
  }

  Future<bool> setFullAutoMode(bool value) async {
    if (value) {
      final ok = await setEnabled(true);
      if (!ok) return false;
      await setMode('auto');
      await setGeminiContinuousZipWatch(true);
      if (cancelOldBuildMaxPercent <= 0) {
        await setCancelOldBuildMaxPercent(30);
      }
      return true;
    } else {
      await setGeminiContinuousZipWatch(false);
      notifyListeners();
      return true;
    }
  }

  Future<void> setScanIntervalSeconds(int seconds) async {
    scanIntervalSeconds = seconds.clamp(2, 120);
    await storage.setZipScanSeconds(scanIntervalSeconds);
    if (enabled && hasPermission && api.hasToken) {
      await ensureForegroundWatcherRunning();
      _startTimer();
    }
    notifyListeners();
  }

  Future<void> addRepoRule(String keyword, String repoFullName) async {
    final cleaned = keyword.trim();
    if (cleaned.isEmpty || repoFullName.trim().isEmpty) return;
    repoRules = {...repoRules, cleaned: repoFullName.trim()};
    await storage.saveZipRepoRules(repoRules);
    notifyListeners();
  }

  /// Removes ZIP watch rules, auto-monitor toggles, and pending updates for a deleted repository.
  Future<void> cleanupRepoData(String repoFullName) async {
    final targetLower = repoFullName.trim().toLowerCase();
    if (targetLower.isEmpty) return;

    final filteredRules = <String, String>{};
    bool rulesChanged = false;
    for (final entry in repoRules.entries) {
      if (entry.value.trim().toLowerCase() == targetLower) {
        rulesChanged = true;
      } else {
        filteredRules[entry.key] = entry.value;
      }
    }
    if (rulesChanged) {
      repoRules = filteredRules;
      await storage.saveZipRepoRules(repoRules);
    }

    final removedMonitor = _repoAutoMonitor.remove(repoFullName);
    if (removedMonitor != null) {
      await storage.saveRepoGeminiAutoDownloadMap(_repoAutoMonitor);
    }

    _repos.removeWhere((r) => r.fullName.toLowerCase() == targetLower);
    pendingUpdates.removeWhere(
      (u) => (u.matchedRepo?.fullName.toLowerCase() ?? '') == targetLower,
    );
    await syncGeminiContinuousWatchToNative();
    notifyListeners();
  }

  Future<void> updateRepoRule(
    String oldKeyword,
    String newKeyword,
    String newRepoFullName,
  ) async {
    final cleanedNew = newKeyword.trim();
    final cleanedRepo = newRepoFullName.trim();
    if (cleanedNew.isEmpty || cleanedRepo.isEmpty) return;
    final rebuilt = <String, String>{};
    var replaced = false;
    for (final entry in repoRules.entries) {
      if (entry.key == oldKeyword) {
        rebuilt[cleanedNew] = cleanedRepo;
        replaced = true;
      } else if (entry.key != cleanedNew) {
        rebuilt[entry.key] = entry.value;
      }
    }
    if (!replaced) {
      rebuilt[cleanedNew] = cleanedRepo;
    }
    repoRules = rebuilt;
    await storage.saveZipRepoRules(repoRules);
    notifyListeners();
  }

  String deriveRuleKeywordFromZipName(String zipName, {String? fallbackRepoName}) {
    var s = zipName.trim();
    if (s.toLowerCase().endsWith('.zip')) {
      s = s.substring(0, s.length - 4).trim();
    }
    // Strip browser duplicate suffixes like " (1)", " (2)"
    s = s.replaceFirst(RegExp(r'\s*\(\d+\)\s*$'), '').trim();
    // Strip trailing version tags like "-v1.0.159", "_v3.1.006+498", " v2.5.68", "-1.2.3"
    s = s.replaceFirst(
      RegExp(r'[\s._-]+(?:v|ver|version)?\d+\.\d+(?:\.\d+)*(?:[+-][0-9A-Za-z._-]+)?$', caseSensitive: false),
      '',
    ).trim();
    s = s.replaceFirst(RegExp(r'[\s._-]+$'), '').trim();
    final lower = s.toLowerCase();
    final isGeneric = s.length < 3 ||
        lower.startsWith('gemini_fix') ||
        lower.startsWith('gemini_file') ||
        lower == 'download' ||
        lower == 'archive' ||
        lower == 'file' ||
        lower == 'zip';
    if (isGeneric) {
      return (fallbackRepoName ?? '').trim();
    }
    return s;
  }

  /// Automatically assigns a ZIP watch rule for [repoFullName] from the first pushed ZIP
  /// if that repo does not already have any watch rule. Returns the created keyword, or null.
  Future<String?> autoAssignRepoRuleIfMissing({
    required String? zipName,
    required String repoFullName,
    String? fallbackRepoName,
  }) async {
    final targetRepo = repoFullName.trim();
    if (targetRepo.isEmpty || zipName == null || zipName.trim().isEmpty) return null;
    final targetLower = targetRepo.toLowerCase();
    final alreadyHasRule = repoRules.values.any(
      (v) => v.trim().toLowerCase() == targetLower,
    );
    if (alreadyHasRule) return null;
    final keyword = deriveRuleKeywordFromZipName(
      zipName,
      fallbackRepoName: fallbackRepoName,
    );
    if (keyword.isEmpty) return null;
    if (repoRules.containsKey(keyword)) return null;
    repoRules = {...repoRules, keyword: targetRepo};
    await storage.saveZipRepoRules(repoRules);
    notifyListeners();
    return keyword;
  }

  Future<void> removeRepoRule(String keyword) async {
    final copy = Map<String, String>.from(repoRules);
    copy.remove(keyword);
    repoRules = copy;
    await storage.saveZipRepoRules(repoRules);
    notifyListeners();
  }

  Future<void> setWatchFolder(String path) async {
    if (path.trim().isEmpty) return;
    watchFolder = path.trim();
    await storage.setWatchFolder(watchFolder);
    if (enabled && hasPermission && api.hasToken) {
      _startTimer();
    }
    notifyListeners();
  }

  Future<void> _baselineExistingZipsIfFirstRun() async {
    if (_processed.isNotEmpty) return;
    try {
      final dir = Directory(watchFolder);
      if (!dir.existsSync()) return;
      for (final ent in dir.listSync(followLinks: false)) {
        if (ent is File && ent.path.toLowerCase().endsWith('.zip')) {
          final stat = ent.statSync();
          final sig = _makeSignature(ent.path, stat.size, stat.modified.millisecondsSinceEpoch);
          _processed.add(sig);
          await storage.addProcessedZipSignature(sig);
        }
      }
    } catch (_) {}
  }

  void _stopWatcher() {
    _timer?.cancel();
    _timer = null;
    _debounceScanTimer?.cancel();
    _debounceScanTimer = null;
    _dirSub?.cancel();
    _dirSub = null;
  }

  void _scheduleInstantScan() {
    _debounceScanTimer?.cancel();
    _debounceScanTimer = Timer(const Duration(milliseconds: 450), () {
      if (enabled && !isScanning) {
        scanNow(manual: false);
      }
    });
  }

  void _startTimer() {
    _stopWatcher();
    // 1) Instant OS file-system watcher (inotify) for sub-second ZIP detection
    try {
      final dir = Directory(watchFolder);
      if (dir.existsSync()) {
        _dirSub = dir
            .watch(events: FileSystemEvent.create | FileSystemEvent.modify | FileSystemEvent.move)
            .listen(
          (event) {
            final low = event.path.toLowerCase();
            if (low.endsWith('.zip')) {
              _scheduleInstantScan();
            }
          },
          onError: (_) {},
        );
      }
    } catch (_) {}

    // 2) Configurable background fallback timer in case Android FUSE/sdcardfs delays inotify
    _timer = Timer.periodic(Duration(seconds: scanIntervalSeconds), (_) {
      scanNow(manual: false);
    });
  }

  static String _makeSignature(String path, int size, int mtimeMs) {
    return '${p.basename(path)}|$size|$mtimeMs';
  }

  static String _stripDiacritics(String input) {
    var s = input.toLowerCase();
    const diacritics = {
      'à': 'a', 'á': 'a', 'ả': 'a', 'ã': 'a', 'ạ': 'a',
      'ă': 'a', 'ằ': 'a', 'ắ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
      'â': 'a', 'ầ': 'a', 'ấ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
      'đ': 'd',
      'è': 'e', 'é': 'e', 'ẻ': 'e', 'ẽ': 'e', 'ẹ': 'e',
      'ê': 'e', 'ề': 'e', 'ế': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
      'ì': 'i', 'í': 'i', 'ỉ': 'i', 'ĩ': 'i', 'ị': 'i',
      'ò': 'o', 'ó': 'o', 'ỏ': 'o', 'õ': 'o', 'ọ': 'o',
      'ô': 'o', 'ồ': 'o', 'ố': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
      'ơ': 'o', 'ờ': 'o', 'ớ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
      'ù': 'u', 'ú': 'u', 'ủ': 'u', 'ũ': 'u', 'ụ': 'u',
      'ư': 'u', 'ừ': 'u', 'ứ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
      'ỳ': 'y', 'ý': 'y', 'ỷ': 'y', 'ỹ': 'y', 'ỵ': 'y',
    };
    diacritics.forEach((k, v) => s = s.replaceAll(k, v));
    return s;
  }

  static String normalizeSlug(String input) {
    var s = _stripDiacritics(input);
    s = s.replaceAll(RegExp(r'\s*\(\d+\)$'), '');
    s = s.replaceAll(RegExp(r'[-_\s]?v?\d+\.\d+(?:\.\d+)?(?:\+\d+)?$'), '');
    return s.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  static Set<String> _tokenize(String input) {
    final cleaned = _stripDiacritics(input)
        .replaceAll(RegExp(r'v?\d+\.\d+(?:\.\d+)?(?:\+\d+)?'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
    if (cleaned.isEmpty) return <String>{};
    return cleaned.split(RegExp(r'\s+')).where((t) => t.length >= 2).toSet();
  }

  static String? _extractVersionFromFilename(String fileName) {
    final base = p.basenameWithoutExtension(fileName);
    final m = RegExp(r'v?(\d+\.\d+(?:\.\d+)?)').firstMatch(base);
    return m?.group(1);
  }

  static bool _isJunkPath(String posixPath) {
    final lower = posixPath.toLowerCase();
    for (final seg in lower.split('/')) {
      if (seg == '__pycache__' ||
          seg == '.git' ||
          seg == '.dart_tool' ||
          seg == 'build' ||
          seg == '.idea' ||
          seg == '.vscode' ||
          seg == '__macosx' ||
          seg == '.ds_store' ||
          seg == 'thumbs.db') {
        return true;
      }
    }
    return lower.endsWith('.pyc') ||
        lower.endsWith('.pyo') ||
        lower.endsWith('.apk') ||
        lower.endsWith('.aab') ||
        lower.endsWith('.apks') ||
        lower.endsWith('.xapk') ||
        lower.endsWith('.ipa') ||
        lower.endsWith('.exe') ||
        lower.endsWith('.msi') ||
        lower.endsWith('.dmg');
  }

  static String? _extractVersionFromFiles(Map<String, Uint8List> files, String zipName) {
    final pubBytes = files['pubspec.yaml'];
    if (pubBytes != null) {
      final text = utf8.decode(pubBytes, allowMalformed: true);
      final m = RegExp(r'^version:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?(?:\+[0-9]+)?)', multiLine: true)
          .firstMatch(text);
      if (m != null) return m.group(1);
    }
    for (final gradlePath in const [
      'app/build.gradle.kts',
      'app/build.gradle',
      'build.gradle.kts',
      'build.gradle',
    ]) {
      final gradleBytes = files[gradlePath];
      if (gradleBytes != null) {
        final text = utf8.decode(gradleBytes, allowMalformed: true);
        final m = RegExp(r'versionName\s*=?\s*[\x22\x27]([0-9]+\.[0-9]+(?:\.[0-9]+)?)[\x22\x27]')
            .firstMatch(text);
        if (m != null) return m.group(1);
      }
    }
    final manifestBytes = files['manifest.json'];
    if (manifestBytes != null) {
      final text = utf8.decode(manifestBytes, allowMalformed: true);
      final m = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(text);
      if (m != null) return m.group(1);
    }
    final pkgBytes = files['package.json'];
    if (pkgBytes != null) {
      final text = utf8.decode(pkgBytes, allowMalformed: true);
      final m = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(text);
      if (m != null) return m.group(1);
    }
    return _extractVersionFromFilename(zipName);
  }

  static String? _extractInternalProjectName(Map<String, Uint8List> files) {
    final pubBytes = files['pubspec.yaml'];
    if (pubBytes != null) {
      final text = utf8.decode(pubBytes, allowMalformed: true);
      final m = RegExp(r'^name:\s*([a-zA-Z0-9_.\-]+)', multiLine: true).firstMatch(text);
      if (m != null) return m.group(1)?.trim();
    }
    final manifestBytes = files['manifest.json'];
    if (manifestBytes != null) {
      final text = utf8.decode(manifestBytes, allowMalformed: true);
      final m = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(text);
      if (m != null) return m.group(1)?.trim();
    }
    final pkgBytes = files['package.json'];
    if (pkgBytes != null) {
      final text = utf8.decode(pkgBytes, allowMalformed: true);
      final m = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(text);
      if (m != null) return m.group(1)?.trim();
    }
    return null;
  }

  /// Checks user-configured per-project ZIP filename rules BEFORE reading ZIP bytes.
  _RepoMatchOutcome? _matchCustomRuleByFilename(String zipName) {
    if (repoRules.isEmpty) return null;
    final zipNorm = _stripDiacritics(p.basenameWithoutExtension(zipName));
    final zipSlug = normalizeSlug(p.basenameWithoutExtension(zipName));

    for (final entry in repoRules.entries) {
      final kw = entry.key.trim();
      final kwNorm = _stripDiacritics(kw);
      final kwSlug = normalizeSlug(kw);
      if (kwNorm.isEmpty) continue;

      final matched = zipNorm.contains(kwNorm) ||
          (kwSlug.isNotEmpty && zipSlug.contains(kwSlug));
      if (matched) {
        for (final repo in _repos) {
          if (repo.fullName.toLowerCase() == entry.value.toLowerCase()) {
            return _RepoMatchOutcome(
              repo: repo,
              reason: 'Khớp quy tắc tên ZIP "$kw" -> ${repo.name}',
              highConfidence: true,
            );
          }
        }
      }
    }
    return null;
  }

  _RepoMatchOutcome _matchRepoDeep({
    required String zipName,
    required String? topFolderName,
    required Map<String, Uint8List> files,
  }) {
    if (_repos.isEmpty) {
      return const _RepoMatchOutcome(repo: null, reason: 'Chưa có danh sách Repo', highConfidence: false);
    }

    // Tier 0 (User Custom Rule): Exact user-defined ZIP filename rule
    final customMatch = _matchCustomRuleByFilename(zipName);
    if (customMatch != null) return customMatch;

    // Tier 1 (100% Exact): Explicit "owner/repo" string in unpacked code
    final inspectPaths = files.keys.where((k) {
      final low = k.toLowerCase();
      return low == 'pubspec.yaml' ||
          low == 'readme.md' ||
          low == 'manifest.json' ||
          low == 'package.json' ||
          low.startsWith('.github/workflows/') ||
          low.endsWith('app_version.dart') ||
          low.endsWith('updater_service.dart') ||
          low.endsWith('update_service.dart') ||
          low == 'lib/main.dart';
    }).toList();

    final combinedCodeText = StringBuffer();
    for (final path in inspectPaths) {
      final bytes = files[path];
      if (bytes != null && bytes.length <= 128 * 1024) {
        combinedCodeText.writeln(utf8.decode(bytes, allowMalformed: true).toLowerCase());
      }
    }
    final hay = combinedCodeText.toString();

    final tier1Matches = <GitHubRepo>[];
    for (final repo in _repos) {
      if (hay.contains(repo.fullName.toLowerCase())) {
        tier1Matches.add(repo);
      }
    }
    if (tier1Matches.length == 1) {
      return _RepoMatchOutcome(
        repo: tier1Matches.first,
        reason: 'Khớp chính xác ${tier1Matches.first.fullName} trong mã nguồn',
        highConfidence: true,
      );
    }

    // Tier 2 (99% Exact): Internal project name from pubspec.yaml / manifest.json / package.json
    final internalName = _extractInternalProjectName(files);
    final internalSlug = internalName != null ? normalizeSlug(internalName) : '';
    if (internalSlug.isNotEmpty) {
      for (final repo in _repos) {
        if (normalizeSlug(repo.name) == internalSlug) {
          return _RepoMatchOutcome(
            repo: repo,
            reason: 'Khớp tên dự án "$internalName" trong mã nguồn',
            highConfidence: true,
          );
        }
      }
    }

    // Tier 3 (95% Exact): Top-level ZIP folder or ZIP filename exact slug match
    final topSlug = (topFolderName != null && topFolderName.isNotEmpty)
        ? normalizeSlug(topFolderName)
        : '';
    final zipSlug = normalizeSlug(p.basenameWithoutExtension(zipName));

    if (topSlug.isNotEmpty) {
      for (final repo in _repos) {
        if (normalizeSlug(repo.name) == topSlug) {
          return _RepoMatchOutcome(
            repo: repo,
            reason: 'Khớp chính xác thư mục gốc "$topFolderName"',
            highConfidence: true,
          );
        }
      }
    }
    if (zipSlug.isNotEmpty) {
      for (final repo in _repos) {
        if (normalizeSlug(repo.name) == zipSlug) {
          return _RepoMatchOutcome(
            repo: repo,
            reason: 'Khớp tên gói ZIP',
            highConfidence: true,
          );
        }
      }
    }

    // Tier 4: Weighted token + platform-type guard
    final isFlutterMobile = files.containsKey('pubspec.yaml');
    final isChromeExt = files.containsKey('manifest.json') && !isFlutterMobile;

    final zipTokens = <String>{
      ..._tokenize(p.basenameWithoutExtension(zipName)),
      if (topFolderName != null) ..._tokenize(topFolderName),
      if (internalName != null) ..._tokenize(internalName),
    };

    GitHubRepo? bestRepo;
    int bestScore = 0;
    int secondScore = 0;

    for (final repo in _repos) {
      final repoLow = repo.name.toLowerCase();
      final repoSlug = normalizeSlug(repo.name);
      final repoTokens = _tokenize(repo.name);
      if (repoTokens.isEmpty) continue;

      int score = 0;
      final shared = zipTokens.intersection(repoTokens);
      score += shared.length * 25;

      if (internalSlug.length >= 6 &&
          (repoSlug.contains(internalSlug) || internalSlug.contains(repoSlug))) {
        score += 35;
      }
      if (topSlug.length >= 6 && (repoSlug.contains(topSlug) || topSlug.contains(repoSlug))) {
        score += 30;
      }

      final repoLooksMobile = repoLow.contains('mobile') || repoLow.contains('android');
      final repoLooksExt = repoLow.contains('ext') || repoLow.contains('chrome');
      if (isFlutterMobile && repoLooksExt && !repoLooksMobile) {
        score -= 60;
      }
      if (isChromeExt && repoLooksMobile && !repoLooksExt) {
        score -= 60;
      }

      if (score > bestScore) {
        secondScore = bestScore;
        bestScore = score;
        bestRepo = repo;
      } else if (score > secondScore) {
        secondScore = score;
      }
    }

    if (bestRepo != null && bestScore >= 55) {
      final clearWinner = (bestScore - secondScore) >= 25;
      return _RepoMatchOutcome(
        repo: bestRepo,
        reason: clearWinner
            ? 'Khớp tên dự án & loại mã nguồn (${internalName ?? topFolderName ?? zipName})'
            : 'Gợi ý gần nhất (cần bạn xác nhận)',
        highConfidence: clearWinner,
      );
    }

    return const _RepoMatchOutcome(
      repo: null,
      reason: 'Không trùng khớp với Repo nào hiện có',
      highConfidence: false,
    );
  }

  Future<ZipCleanupResult> cleanupOldZips({String? onlyProjectSlug}) async {
    final deleted = <String>[];
    hasPermission = await nativeBridge.hasStoragePermission();
    if (!hasPermission) {
      return const ZipCleanupResult(deletedCount: 0, deletedNames: <String>[]);
    }

    try {
      final dir = Directory(watchFolder);
      if (!dir.existsSync()) {
        return const ZipCleanupResult(deletedCount: 0, deletedNames: <String>[]);
      }

      final groups = <String, List<_ZipCandidateMeta>>{};
      for (final ent in dir.listSync(followLinks: false)) {
        if (ent is! File || !ent.path.toLowerCase().endsWith('.zip')) continue;
        final name = p.basename(ent.path);
        final slug = normalizeSlug(p.basenameWithoutExtension(name));
        if (slug.isEmpty) continue;
        if (onlyProjectSlug != null &&
            onlyProjectSlug.isNotEmpty &&
            slug != onlyProjectSlug &&
            !slug.contains(onlyProjectSlug) &&
            !onlyProjectSlug.contains(slug)) {
          continue;
        }
        final stat = ent.statSync();
        groups.putIfAbsent(slug, () => <_ZipCandidateMeta>[]).add(
              _ZipCandidateMeta(
                file: ent,
                name: name,
                version: _extractVersionFromFilename(name),
                modified: stat.modified,
              ),
            );
      }

      for (final list in groups.values) {
        if (list.length < 2) continue;
        list.sort((a, b) {
          if (a.version != null && b.version != null && a.version != b.version) {
            return AppVersion.isNewer(a.version!, b.version!) ? -1 : 1;
          }
          return b.modified.compareTo(a.modified);
        });
        for (int i = 1; i < list.length; i++) {
          try {
            if (list[i].file.existsSync()) {
              list[i].file.deleteSync();
              deleted.add(list[i].name);
            }
          } catch (_) {}
        }
      }
    } catch (_) {}

    if (deleted.isNotEmpty) {
      lastScanStatus = 'Đã dọn ${deleted.length} bản ZIP cũ, giữ lại bản mới nhất.';
      notifyListeners();
    }
    return ZipCleanupResult(deletedCount: deleted.length, deletedNames: deleted);
  }

  Future<String?> handlePostPushZipCleanup({
    String? zipPath,
    String? zipName,
    String? projectName,
  }) async {
    final notes = <String>[];
    final targetSlug = projectName != null && projectName.isNotEmpty
        ? normalizeSlug(projectName)
        : (zipName != null ? normalizeSlug(p.basenameWithoutExtension(zipName)) : null);

    if (deleteZipAfterPush) {
      bool deletedMain = false;
      if (zipPath != null && zipPath.isNotEmpty) {
        try {
          final f = File(zipPath);
          if (f.existsSync()) {
            f.deleteSync();
            deletedMain = true;
          }
        } catch (_) {}
      }
      if (zipName != null && zipName.isNotEmpty) {
        try {
          final orig = File(p.join(watchFolder, zipName));
          if (orig.existsSync()) {
            orig.deleteSync();
            deletedMain = true;
          }
        } catch (_) {}
      }
      if (deletedMain) {
        notes.add('đã xóa file ZIP vừa đẩy');
      }
    }

    if (keepLatestZipOnly) {
      final res = await cleanupOldZips(onlyProjectSlug: targetSlug);
      if (res.deletedCount > 0) {
        notes.add('đã dọn ${res.deletedCount} bản ZIP cũ hơn');
      }
    }

    return notes.isEmpty ? null : notes.join(', ');
  }

  Future<void> scanNow({bool manual = true}) async {
    if (isScanning || !api.hasToken) return;
    final nowCheck = DateTime.now();
    if (manual || !hasPermission || _lastPermCheckAt == null || nowCheck.difference(_lastPermCheckAt!) >= const Duration(seconds: 30)) {
      hasPermission = await nativeBridge.hasStoragePermission();
      _lastPermCheckAt = nowCheck;
    }
    if (!hasPermission) {
      if (manual) {
        lastScanStatus = 'Cần cấp quyền truy cập bộ nhớ để quét thư mục Download.';
        notifyListeners();
      }
      return;
    }

    isScanning = true;
    if (manual) {
      lastScanStatus = 'Đang quét thư mục $watchFolder...';
      notifyListeners();
    }

    try {
      final dir = Directory(watchFolder);
      if (!dir.existsSync()) {
        if (manual) lastScanStatus = 'Không tìm thấy thư mục $watchFolder.';
        return;
      }

      if (manual && keepLatestZipOnly) {
        await cleanupOldZips();
      }

      // Single-pass statSync to avoid O(N log N) repeated filesystem syscalls
      final entries = <MapEntry<File, FileStat>>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.zip')) {
          try {
            entries.add(MapEntry(entity, entity.statSync()));
          } catch (_) {}
        }
      }
      entries.sort((a, b) => b.value.modified.compareTo(a.value.modified));

      // Zero-MethodChannel fast-path: if no unprocessed ZIP exists on background tick, exit immediately
      final maxBytes = maxWatchedZipBytes;
      final candidates = <MapEntry<File, FileStat>>[];
      for (final e in entries.take(15)) {
        final stat = e.value;
        if (stat.size <= 0 || (maxBytes != null && stat.size > maxBytes)) continue;
        final sig = _makeSignature(e.key.path, stat.size, stat.modified.millisecondsSinceEpoch);
        if (!manual && _processed.contains(sig)) continue;
        if (_pendingUpdates.any((u) => u.signature == sig)) continue;
        candidates.add(e);
      }

      if (candidates.isEmpty) {
        if (manual) {
          lastScanStatus = 'Không có tệp ZIP mới nào trong $watchFolder.';
        }
        return;
      }

      if (!manual) {
        final policy = await storage.getNetworkPolicy();
        final allowed = await nativeBridge.isNetworkAllowed(policy);
        if (!allowed) return;
      }

      if (_repos.isEmpty && api.hasToken) {
        final now = DateTime.now();
        if (_lastEmptyRepoFetchAt == null || now.difference(_lastEmptyRepoFetchAt!) >= const Duration(seconds: 60)) {
          _lastEmptyRepoFetchAt = now;
          try {
            _repos = await api.listRepos();
          } catch (_) {}
        }
      }

      int foundCount = 0;
      for (final entry in candidates) {
        final file = entry.key;
        final stat = entry.value;
        final sig = _makeSignature(file.path, stat.size, stat.modified.millisecondsSinceEpoch);

        final zipName = p.basename(file.path);
        // Zero-RAM fast filter when strictRuleOnly is enabled
        if (strictRuleOnly && repoRules.isNotEmpty) {
          final ruleMatch = _matchCustomRuleByFilename(zipName);
          if (ruleMatch == null) {
            if (!manual) {
              _processed.add(sig);
              await storage.addProcessedZipSignature(sig);
            }
            continue;
          }
        }

        if (!manual) {
          final stable = await _waitForStableZipSize(file, stat.size);
          if (!stable) continue;
        }

        final handled = await _inspectCandidateZip(file, sig, manual: manual);
        if (handled) foundCount++;
        if (manual && foundCount >= 3) break;
      }

      if (manual) {
        lastScanStatus = foundCount > 0
            ? 'Phát hiện $foundCount gói ZIP cập nhật mới.'
            : 'Không có file ZIP dự án mới nào khớp quy tắc trong thư mục.';
      }
    } catch (e) {
      if (manual) lastScanStatus = 'Lỗi quét thư mục: $e';
    } finally {
      isScanning = false;
      if (enabled && monitor.activeRunningCount == 0) {
        ensureForegroundWatcherRunning();
      }
      notifyListeners();
    }
  }

  /// Quickly verifies a newly downloaded ZIP has finished writing (~400ms) instead of waiting another poll cycle.
  Future<bool> _waitForStableZipSize(File file, int initialSize) async {
    try {
      await Future.delayed(const Duration(milliseconds: 400));
      if (!file.existsSync()) return false;
      final size1 = file.statSync().size;
      if (size1 > 0 && size1 == initialSize) return true;
      // Still writing: wait one brief extra beat
      await Future.delayed(const Duration(milliseconds: 600));
      if (!file.existsSync()) return false;
      final size2 = file.statSync().size;
      return size2 > 0 && size2 == size1;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _inspectCandidateZip(File file, String sig, {required bool manual}) async {
    try {
      final zipBytes = await file.readAsBytes();
      final rawEntries = await _decodeWatcherZipInIsolate(zipBytes);

      if (rawEntries.isEmpty) {
        _processed.add(sig);
        await storage.addProcessedZipSignature(sig);
        return false;
      }

      String? commonRoot;
      final roots = <String>{};
      bool allNested = true;
      for (final k in rawEntries.keys) {
        final idx = k.indexOf('/');
        if (idx <= 0) {
          allNested = false;
          break;
        }
        roots.add(k.substring(0, idx));
      }
      if (allNested && roots.length == 1) {
        commonRoot = roots.first;
      }

      final mapped = <String, Uint8List>{};
      for (final e in rawEntries.entries) {
        var target = e.key;
        if (commonRoot != null && target.startsWith('$commonRoot/')) {
          target = target.substring(commonRoot.length + 1);
        }
        if (target.isNotEmpty) mapped[target] = e.value;
      }

      final zipName = p.basename(file.path);
      final customRuleMatch = _matchCustomRuleByFilename(zipName);

      bool hasProjectManifest(Map<String, Uint8List> files) {
        if (files.containsKey('pubspec.yaml') ||
            files.containsKey('manifest.json') ||
            files.containsKey('package.json') ||
            files.containsKey('build.gradle') ||
            files.containsKey('build.gradle.kts') ||
            files.containsKey('pom.xml') ||
            files.containsKey('pyproject.toml') ||
            files.containsKey('requirements.txt') ||
            files.containsKey('Cargo.toml') ||
            files.containsKey('go.mod') ||
            files.keys.any((k) => k.startsWith('.github/workflows/'))) {
          return true;
        }
        return false;
      }

      bool hasSourceCodeFiles(Map<String, Uint8List> files) {
        const codeExts = <String>[
          '.dart', '.kt', '.java', '.py', '.js', '.ts', '.tsx', '.jsx',
          '.html', '.css', '.scss', '.xml', '.gradle', '.sh', '.bat',
          '.c', '.cpp', '.h', '.cs', '.swift', '.go', '.rs', '.php',
          '.rb', '.sql', '.bas', '.cls', '.vba',
        ];
        for (final k in files.keys) {
          final low = k.toLowerCase();
          for (final ext in codeExts) {
            if (low.endsWith(ext)) return true;
          }
        }
        return false;
      }

      // Strictly require real project manifest or source code files inside the ZIP (never bypass via filename/custom rule)
      final looksLikeProject = hasProjectManifest(mapped) || hasSourceCodeFiles(mapped);
      if (!looksLikeProject) {
        _processed.add(sig);
        await storage.addProcessedZipSignature(sig);
        return false;
      }

      if (!manual && enabled) {
        await nativeBridge.startMonitorService(
          title: 'Phát hiện ZIP mới',
          body: 'Đang kiểm tra $zipName...',
        );
      }

      final detectedVersion = _extractVersionFromFiles(mapped, zipName);
      final outcome = customRuleMatch ??
          _matchRepoDeep(
            zipName: zipName,
            topFolderName: commonRoot,
            files: mapped,
          );
      final matchedRepo = outcome.repo;

      if (matchedRepo != null) {
        final remoteSnap = await api.getBranchTree(
          matchedRepo.owner,
          matchedRepo.name,
          matchedRepo.defaultBranch,
        );
        final remoteShas = <String, String>{};
        for (final e in remoteSnap.entries) {
          if (e.type == 'blob') remoteShas[e.path] = e.sha;
        }

        String? remoteVersion;
        bool pubspecNameConflict = false;
        if (remoteShas.containsKey('pubspec.yaml') && mapped.containsKey('pubspec.yaml')) {
          try {
            final remotePub = await api.getFileTextContent(
              matchedRepo.owner,
              matchedRepo.name,
              matchedRepo.defaultBranch,
              'pubspec.yaml',
            );
            final mVer = RegExp(r'^version:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?(?:\+[0-9]+)?)', multiLine: true)
                .firstMatch(remotePub);
            remoteVersion = mVer?.group(1);

            final mRemName = RegExp(r'^name:\s*([a-zA-Z0-9_.\-]+)', multiLine: true)
                .firstMatch(remotePub);
            final localInternal = _extractInternalProjectName(mapped);
            if (mRemName != null && localInternal != null) {
              if (normalizeSlug(mRemName.group(1)!) != normalizeSlug(localInternal)) {
                pubspecNameConflict = true;
              }
            }
          } catch (_) {}
        } else if (remoteShas.containsKey('manifest.json') && mapped.containsKey('manifest.json')) {
          try {
            final remoteMan = await api.getFileTextContent(
              matchedRepo.owner,
              matchedRepo.name,
              matchedRepo.defaultBranch,
              'manifest.json',
            );
            final mVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(remoteMan);
            remoteVersion = mVer?.group(1);
          } catch (_) {}
        } else if (remoteShas.containsKey('package.json') && mapped.containsKey('package.json')) {
          try {
            final remotePkg = await api.getFileTextContent(
              matchedRepo.owner,
              matchedRepo.name,
              matchedRepo.defaultBranch,
              'package.json',
            );
            final mVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(remotePkg);
            remoteVersion = mVer?.group(1);
          } catch (_) {}
        }

        final staged = <StagedFile>[];
        int changedCount = 0;
        int overlapCount = 0;
        for (final entry in mapped.entries) {
          final localSha = GitHubApiService.computeGitBlobSha(entry.value);
          final remoteSha = remoteShas[entry.key];
          if (remoteSha != null) overlapCount++;
          final status = remoteSha == null
              ? FileChangeStatus.added
              : (remoteSha != localSha
                  ? FileChangeStatus.modified
                  : FileChangeStatus.unchanged);
          if (status != FileChangeStatus.unchanged) changedCount++;
          staged.add(StagedFile(
            repoPath: entry.key,
            bytes: entry.value,
            size: entry.value.length,
            status: status,
            selected: status != FileChangeStatus.unchanged,
          ));
        }
        final noRepoOverlap = remoteShas.isNotEmpty && overlapCount == 0;

        if (changedCount == 0) {
          _processed.add(sig);
          await storage.addProcessedZipSignature(sig);
          return false;
        }
        bool sameVersionWarning = false;
        if (detectedVersion != null && remoteVersion != null) {
          final cmp = AppVersion.compareVersions(detectedVersion, remoteVersion);
          if (cmp < 0) {
            // ZIP is strictly older than GitHub -> skip automatically
            _processed.add(sig);
            await storage.addProcessedZipSignature(sig);
            return false;
          }
          if (cmp == 0) {
            sameVersionWarning = true;
          }
        }

        final safeForAuto = outcome.highConfidence && !pubspecNameConflict && !sameVersionWarning && !noRepoOverlap;
        final reasonText = pubspecNameConflict
            ? 'Cảnh báo: tên dự án trong mã nguồn khác với Repo — hãy kiểm tra lại!'
            : (noRepoOverlap
                ? 'Cảnh báo: không có tệp nào trùng đường dẫn mã nguồn trên Repo — chặn tự đẩy!'
                : (sameVersionWarning
                    ? 'Cảnh báo: ZIP trùng phiên bản v$detectedVersion đang có trên GitHub!'
                    : outcome.reason));

        final pending = PendingZipUpdate(
          signature: sig,
          zipPath: file.path,
          zipName: zipName,
          matchedRepo: matchedRepo,
          matchReason: reasonText,
          isHighConfidence: safeForAuto,
          suggestedRepoName: matchedRepo.name,
          detectedVersion: detectedVersion,
          remoteVersion: remoteVersion,
          stagedFiles: staged,
          changedCount: changedCount,
        );

        if (mode == 'auto' && !manual && safeForAuto) {
          await pushPendingUpdate(pending, isAutoMode: true);
        } else {
          _pendingUpdates.insert(0, pending);
          notifyListeners();
          final verStr = detectedVersion != null ? ' (v$detectedVersion)' : '';
          await nativeBridge.showAlertNotification(
            id: sig.hashCode.abs() % 100000,
            title: 'Phát hiện bản mới: ${monitor.displayNameFor(matchedRepo.fullName)}$verStr',
            body: '$reasonText • $changedCount tệp thay đổi.',
            isError: false,
          );
        }
        return true;
      } else {
        final internalName = _extractInternalProjectName(mapped);
        final rawSuggested = (commonRoot ?? internalName ?? p.basenameWithoutExtension(zipName))
            .replaceAll(RegExp(r'[-_\s]?v?\d+\.\d+(?:\.\d+)?$'), '')
            .replaceAll(RegExp(r'\s+'), '-');
        final staged = mapped.entries
            .map((e) => StagedFile(
                  repoPath: e.key,
                  bytes: e.value,
                  size: e.value.length,
                  status: FileChangeStatus.added,
                  selected: true,
                ))
            .toList();

        final pending = PendingZipUpdate(
          signature: sig,
          zipPath: file.path,
          zipName: zipName,
          matchedRepo: null,
          matchReason: 'Dự án mới chưa có trên GitHub',
          isHighConfidence: false,
          suggestedRepoName: rawSuggested.isEmpty ? 'New-Project-DNT' : rawSuggested,
          detectedVersion: detectedVersion,
          remoteVersion: null,
          stagedFiles: staged,
          changedCount: staged.length,
        );

        _pendingUpdates.insert(0, pending);
        notifyListeners();
        await nativeBridge.showAlertNotification(
          id: sig.hashCode.abs() % 100000,
          title: 'Phát hiện dự án mới: ${pending.suggestedRepoName}',
          body: 'Chưa có trên GitHub (${staged.length} tệp). Mở app để tạo Repo mới & đẩy lên.',
          isError: false,
        );
        return true;
      }
    } catch (_) {
      return false;
    }
  }

  Future<void> pushPendingUpdate(
    PendingZipUpdate item, {
    bool isAutoMode = false,
    GitHubRepo? overrideRepo,
  }) async {
    final targetRepo = overrideRepo ?? item.matchedRepo;
    if (targetRepo == null) return;

    // Never push/notify an empty diff, and avoid spamming failed ZIPs on every 15s tick
    if (item.changedCount <= 0) {
      _processed.add(item.signature);
      await storage.addProcessedZipSignature(item.signature);
      _pendingUpdates.removeWhere((u) => u.signature == item.signature);
      notifyListeners();
      return;
    }
    if (isAutoMode) {
      final lastFail = _failedPushCooldown[item.signature];
      if (lastFail != null && DateTime.now().difference(lastFail) < const Duration(minutes: 5)) {
        return;
      }
    }

    item.isPushing = true;
    monitor.setPreBuildStage(
      targetRepo.fullName,
      label: 'Đang đẩy ZIP (${item.changedCount} tệp)',
      percent: 1,
      targetVersion: item.detectedVersion,
      preserveStartTime: false,
    );
    notifyListeners();

    if (enabled) {
      await nativeBridge.startMonitorService(
        title: 'Đang đẩy ${targetRepo.name}',
        body: 'Đang tải ${item.changedCount} tệp lên GitHub...',
      );
    }

    final notifId = (targetRepo.fullName.hashCode.abs() % 80000) + 1000;
    try {
      // Fast-path: pure native Kotlin Android project + Termux local builder ready -> build on phone (~15-45s)!
      final lb = localBuilder;
      final isPureKotlin = LocalKotlinBuilderService.isPureKotlinProjectPaths(
        item.stagedFiles.map((f) => f.repoPath),
      );
      if (lb != null && lb.enabled && isPureKotlin && File(item.zipPath).existsSync()) {
        final env = await lb.refreshEnvStatus();
        if (env.isFullyReady) {
          final dispName = monitor.displayNameFor(targetRepo.fullName);
          final cleanVer = (item.detectedVersion ?? '').trim().replaceFirst(RegExp(r'^[vV]'), '');
          final verTag = cleanVer.isNotEmpty ? 'v$cleanVer' : 'v${DateTime.now().millisecondsSinceEpoch ~/ 1000}';

          monitor.setPreBuildStage(
            targetRepo.fullName,
            label: 'Build Kotlin trên máy...',
            percent: 10,
            targetVersion: cleanVer.isNotEmpty ? cleanVer : null,
            preserveStartTime: false,
          );
          await nativeBridge.showAlertNotification(
            id: notifId,
            title: '$dispName • Build trên máy',
            body: 'Phát hiện dự án thuần Kotlin ($verTag) • Đang biên dịch qua Termux...',
            status: 'building',
            isError: false,
            openTab: 'projects',
            progress: 10,
          );

          final buildRes = await lb.buildKotlinZipLocally(
            zipPath: item.zipPath,
            repoFullName: targetRepo.fullName,
            repoName: targetRepo.name,
            versionName: cleanVer,
            onStage: (stage, pct) {
              monitor.setPreBuildStage(
                targetRepo.fullName,
                label: stage,
                percent: (pct * 0.78).round().clamp(10, 78),
                targetVersion: cleanVer.isNotEmpty ? cleanVer : null,
                preserveStartTime: true,
              );
              nativeBridge.showAlertNotification(
                id: notifId,
                title: '$dispName • Build trên máy',
                body: '$stage ($pct%)',
                status: 'building',
                isError: false,
                openTab: 'projects',
                progress: (pct * 0.78).round().clamp(10, 78),
                silentUpdate: true,
              );
            },
          );

          if (buildRes.isEnvError) {
            // Termux didn't respond (e.g. HyperOS background restriction): NEVER spam Gemini!
            // Fall through seamlessly to normal GitHub Actions push so the update still builds.
            await nativeBridge.showAlertNotification(
              id: notifId,
              title: '$dispName • Chuyển sang GitHub Actions',
              body: 'Termux chưa phản hồi nền — tự động đẩy code lên GitHub build như bình thường.',
              status: 'uploading',
              isError: false,
              openTab: 'projects',
              progress: 10,
            );
          } else if (!buildRes.success || buildRes.apkPath == null) {
            monitor.clearPreBuildStage(targetRepo.fullName);
            _failedPushCooldown[item.signature] = DateTime.now();
            item.isPushing = false;
            notifyListeners();
            await nativeBridge.showAlertNotification(
              id: notifId,
              title: '$dispName • Build trên máy LỖI (${buildRes.durationSec}s)',
              body: buildRes.errorSummary.split('\n').first,
              status: 'error',
              isError: true,
              openTab: 'projects',
            );
            final chatUrl = monitor.geminiChatUrlFor(targetRepo.fullName);
            if (monitor.autoFixWithGemini && chatUrl != null && chatUrl.isNotEmpty) {
              final aiPrompt =
                  'Build Kotlin trên điện thoại (Termux) bị LỖI sau ${buildRes.durationSec}s, hãy sửa dứt điểm và tăng phiên bản:\n'
                  '- Repo: ${targetRepo.fullName} | ZIP: ${item.zipName}\n'
                  '```text\n${buildRes.errorSummary}\n```';
              await nativeBridge.sendErrorToGeminiTab(
                url: chatUrl,
                prompt: aiPrompt,
                autoDownloadZip: true,
              );
            }
            return;
          }

          if (!buildRes.isEnvError && buildRes.success && buildRes.apkPath != null) {

          // Local build succeeded! Push source with [skip ci] + upload APK directly to GitHub Release
          monitor.setPreBuildStage(
            targetRepo.fullName,
            label: 'Đẩy code [skip ci] & APK lên Release...',
            percent: 84,
            targetVersion: cleanVer.isNotEmpty ? cleanVer : null,
            preserveStartTime: true,
          );
          await nativeBridge.showAlertNotification(
            id: notifId,
            title: '$dispName • Build xong (${buildRes.durationSec}s)',
            body: 'Đang đồng bộ mã nguồn [skip ci] và tải APK lên GitHub Release...',
            status: 'uploading',
            isError: false,
            openTab: 'projects',
            progress: 85,
            silentUpdate: true,
          );

          final commitMsg = '$verTag (${item.zipName}) [skip ci]';
          await api.atomicPushFiles(
            owner: targetRepo.owner,
            repo: targetRepo.name,
            branch: targetRepo.defaultBranch,
            files: item.stagedFiles,
            commitMessage: commitMsg,
          );

          final apkFileName = '${targetRepo.name}-$verTag.apk';
          final rel = await api.createOrGetRelease(
            owner: targetRepo.owner,
            repo: targetRepo.name,
            tagName: verTag,
            name: '$dispName $verTag',
            body: 'Build trực tiếp trên điện thoại trong ${buildRes.durationSec}s (${item.zipName}).',
          );
          if (rel.id > 0) {
            await api.uploadReleaseAsset(
              owner: targetRepo.owner,
              repo: targetRepo.name,
              releaseId: rel.id,
              filePath: buildRes.apkPath!,
              assetName: apkFileName,
            );
          }

          _failedPushCooldown.remove(item.signature);
          _processed.add(item.signature);
          await storage.addProcessedZipSignature(item.signature);
          _pendingUpdates.removeWhere((u) => u.signature == item.signature);

          await autoAssignRepoRuleIfMissing(
            zipName: item.zipName,
            repoFullName: targetRepo.fullName,
            fallbackRepoName: targetRepo.name,
          );
          await handlePostPushZipCleanup(
            zipPath: item.zipPath,
            zipName: item.zipName,
            projectName: targetRepo.name,
          );

          final keepRel = monitor.keepReleasesFor(targetRepo.fullName);
          if (keepRel >= 1) {
            await lb.pruneLocalApksForRepo(targetRepo.name, keepCount: keepRel);
            unawaited(monitor.pruneRepoReleasesNow(targetRepo.fullName, overrideKeep: keepRel));
          }
          await lb.pruneOldJobLogs(keepNewestJobs: 5);

          monitor.clearPreBuildStage(targetRepo.fullName);
          await monitor.refreshRepo(targetRepo.fullName, silentFirstLoad: false);
          await nativeBridge.showAlertNotification(
            id: notifId,
            title: '$dispName $verTag • Xong trong ${buildRes.durationSec}s',
            body: 'Đã build trên máy + đẩy APK lên GitHub Release. Chạm để cài đặt!',
            status: 'success',
            isError: false,
            openTab: 'projects',
          );
          if (lb.autoInstallApk) {
            await nativeBridge.installApk(buildRes.apkPath!);
          }
          item.isPushing = false;
          notifyListeners();
          return;
          }
        }
      }
      final runningBeforePush = monitor.runsForRepo(targetRepo.fullName).where((r) => r.isRunning).toList();
      final verPrefix = item.detectedVersion != null ? 'v${item.detectedVersion} • ' : '';
      String pushNoticeBody;
      final cancelMax = cancelOldBuildMaxPercent;
      if (runningBeforePush.isNotEmpty) {
        final activeRun = runningBeforePush.first;
        final est = monitor.estimateBuildProgress(targetRepo.fullName, activeRun);
        pushNoticeBody = (cancelMax > 0 && est.percent < cancelMax)
            ? 'Đẩy code 0% • Đã hủy build cũ #${activeRun.runNumber} (${est.percent}% < $cancelMax%)'
            : 'Đẩy code 0% • Build cũ #${activeRun.runNumber} (${est.percent}%) vẫn chạy';
      } else {
        pushNoticeBody = 'Đẩy code 0% • ${verPrefix}${item.changedCount} tệp lên GitHub';
      }
      await nativeBridge.showAlertNotification(
        id: notifId,
        title: monitor.displayNameFor(targetRepo.fullName),
        body: pushNoticeBody,
        status: 'uploading',
        isError: false,
        openTab: 'projects',
        progress: 0,
      );
      if (cancelMax > 0) {
        await monitor.cancelEarlyRunningBuilds(targetRepo.fullName, maxPercent: cancelMax);
      }
      final verTag = item.detectedVersion != null ? 'v${item.detectedVersion} ' : '';
      int lastNotifPct = -1;
      await api.atomicPushFiles(
        owner: targetRepo.owner,
        repo: targetRepo.name,
        branch: targetRepo.defaultBranch,
        files: item.stagedFiles,
        commitMessage: verTag.isNotEmpty ? '$verTag(${item.zipName})' : item.zipName,
        onProgress: (done, total, stage) {
          final pct = total > 0 ? ((done * 95) ~/ total).clamp(5, 95) : 50;
          monitor.setPreBuildStage(
            targetRepo.fullName,
            label: 'Đẩy code $done/$total tệp',
            percent: pct,
            targetVersion: item.detectedVersion,
            preserveStartTime: true,
          );
          if (pct - lastNotifPct >= 15 || done == total) {
            lastNotifPct = pct;
            nativeBridge.showAlertNotification(
              id: notifId,
              title: monitor.displayNameFor(targetRepo.fullName),
              body: 'Đẩy code $pct% ($done/$total tệp) • ${verPrefix}Đang tải lên GitHub',
              status: 'uploading',
              isError: false,
              openTab: 'projects',
              progress: pct,
              silentUpdate: true,
            );
          }
        },
      );

      _failedPushCooldown.remove(item.signature);
      _processed.add(item.signature);
      await storage.addProcessedZipSignature(item.signature);
      _pendingUpdates.removeWhere((u) => u.signature == item.signature);

      await autoAssignRepoRuleIfMissing(
        zipName: item.zipName,
        repoFullName: targetRepo.fullName,
        fallbackRepoName: targetRepo.name,
      );

      final cleanupNote = await handlePostPushZipCleanup(
        zipPath: item.zipPath,
        zipName: item.zipName,
        projectName: targetRepo.name,
      );

      await monitor.trackFreshPush(
        targetRepo.fullName,
        pushedFilesCount: item.changedCount,
        targetVersion: item.detectedVersion,
      );
      if (cleanupNote != null && cleanupNote.isNotEmpty) {
        lastScanStatus = 'Đã đẩy ${targetRepo.name} (${item.changedCount} tệp, $cleanupNote).';
      }
    } catch (e) {
      monitor.clearPreBuildStage(targetRepo.fullName);
      // Prevent stuck 0% card & stop re-push loops (HTTP 422 is permanent for this ZIP)
      if (e is GitHubApiException && e.statusCode == 422) {
        _processed.add(item.signature);
        await storage.addProcessedZipSignature(item.signature);
        _pendingUpdates.removeWhere((u) => u.signature == item.signature);
      } else {
        _failedPushCooldown[item.signature] = DateTime.now();
      }
      final shortErr = e.toString().replaceAll('\n', ' ').trim();
      final clippedErr = shortErr.length > 160 ? '${shortErr.substring(0, 160)}...' : shortErr;
      lastScanStatus = 'Đẩy ${targetRepo.name} thất bại: $clippedErr';
      await nativeBridge.showAlertNotification(
        id: notifId,
        title: monitor.displayNameFor(targetRepo.fullName),
        body: 'Đẩy ZIP thất bại • $clippedErr',
        status: 'error',
        isError: true,
        openTab: 'projects',
      );
      if (!isAutoMode) rethrow;
    } finally {
      item.isPushing = false;
      notifyListeners();
    }
  }

  Future<void> dismissPendingUpdate(PendingZipUpdate item) async {
    _processed.add(item.signature);
    await storage.addProcessedZipSignature(item.signature);
    _pendingUpdates.removeWhere((u) => u.signature == item.signature);
    notifyListeners();
  }

  @override
  void dispose() {
    _stopWatcher();
    super.dispose();
  }
}

class _ZipCandidateMeta {
  final File file;
  final String name;
  final String? version;
  final DateTime modified;

  const _ZipCandidateMeta({
    required this.file,
    required this.name,
    required this.version,
    required this.modified,
  });
}
