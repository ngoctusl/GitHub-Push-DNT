import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../core/app_version.dart';
import '../core/models.dart';
import 'github_api_service.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class AppUpdaterService extends ChangeNotifier {
  final GitHubApiService api;
  final StorageService storage;
  final NativeBridgeService nativeBridge;

  bool autoDownloadEnabled = true;
  String updateRepo = AppVersion.defaultUpdateRepo;
  bool isChecking = false;
  bool isDownloading = false;
  double downloadProgress = 0;

  ReleaseInfo? availableRelease;
  String? downloadedApkPath;
  String? _downloadedReleaseTag;
  String? statusMessage;
  Timer? _periodicCheckTimer;
  DateTime? _lastCheckAt;

  AppUpdaterService({
    required this.api,
    required this.storage,
    required this.nativeBridge,
  });

  bool get hasReadyUpdate =>
      availableRelease != null &&
      downloadedApkPath != null &&
      File(downloadedApkPath!).existsSync();

  bool get hasUpdateAvailable => availableRelease != null;

  Future<void> init() async {
    autoDownloadEnabled = await storage.getAutoDownloadUpdate();
    updateRepo = await storage.getUpdateRepo(AppVersion.defaultUpdateRepo);
    notifyListeners();
    _periodicCheckTimer?.cancel();
    _periodicCheckTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      checkForUpdate(silent: true);
    });
    // Silent check on startup
    await checkForUpdate(silent: true);
  }

  Future<void> checkForUpdateIfStale(Duration minInterval) async {
    if (isChecking || isDownloading || hasReadyUpdate) return;
    final last = _lastCheckAt;
    if (last != null && DateTime.now().difference(last) < minInterval) return;
    await checkForUpdate(silent: true);
  }

  Timer? _postBuildTimer1;
  Timer? _postBuildTimer2;

  void schedulePostBuildCheck() {
    _postBuildTimer1?.cancel();
    _postBuildTimer2?.cancel();
    _postBuildTimer1 = Timer(const Duration(seconds: 4), () async {
      await checkForUpdate(silent: true);
      if (!hasUpdateAvailable && !isDownloading) {
        _postBuildTimer2 = Timer(const Duration(seconds: 14), () {
          checkForUpdate(silent: true);
        });
      }
    });
  }

  @override
  void dispose() {
    _periodicCheckTimer?.cancel();
    _postBuildTimer1?.cancel();
    _postBuildTimer2?.cancel();
    super.dispose();
  }

  Future<void> setAutoDownload(bool enabled) async {
    autoDownloadEnabled = enabled;
    await storage.setAutoDownloadUpdate(enabled);
    notifyListeners();
    if (enabled && availableRelease != null && !hasReadyUpdate) {
      await downloadLatestApk(silent: true);
    }
  }

  Future<void> setUpdateRepo(String repo) async {
    final cleaned = repo.trim();
    if (cleaned.isEmpty || !cleaned.contains('/')) return;
    updateRepo = cleaned;
    await storage.setUpdateRepo(cleaned);
    notifyListeners();
  }

  Future<void> checkForUpdate({bool silent = false}) async {
    if (isChecking) return;
    if (silent) {
      final policy = await storage.getNetworkPolicy();
      final allowed = await nativeBridge.isNetworkAllowed(policy);
      if (!allowed) return;
    }
    final parts = updateRepo.split('/');
    if (parts.length != 2) return;

    isChecking = true;
    _lastCheckAt = DateTime.now();
    if (!silent) statusMessage = 'Đang kiểm tra phiên bản mới...';
    notifyListeners();

    try {
      final rel = await api.getLatestRelease(parts[0], parts[1]);
      if (rel != null &&
          rel.apkAsset != null &&
          AppVersion.isNewer(rel.tagName, AppVersion.version)) {
        availableRelease = rel;
        final alreadyReady = hasReadyUpdate && _downloadedReleaseTag == rel.tagName;
        if (alreadyReady) {
          statusMessage = 'Bản ${rel.tagName} đã sẵn sàng cài đặt.';
          notifyListeners();
        } else {
          if (_downloadedReleaseTag != rel.tagName) {
            downloadedApkPath = null;
            _downloadedReleaseTag = null;
          }
          statusMessage = 'Có phiên bản mới ${rel.tagName}';
          notifyListeners();
          if (autoDownloadEnabled) {
            await downloadLatestApk(silent: silent);
          }
        }
      } else {
        availableRelease = null;
        if (!silent) {
          statusMessage = 'Bạn đang dùng phiên bản mới nhất (v${AppVersion.version}).';
        }
      }
    } catch (_) {
      if (!silent) {
        statusMessage = 'Chưa tìm thấy bản phát hành mới.';
      }
    } finally {
      isChecking = false;
      notifyListeners();
    }
  }

  Future<void> downloadLatestApk({bool silent = false}) async {
    final asset = availableRelease?.apkAsset;
    if (asset == null || isDownloading) return;

    isDownloading = true;
    downloadProgress = 0;
    statusMessage = 'Đang tải bản cập nhật ${availableRelease!.tagName}...';
    notifyListeners();

    try {
      final path = await api.downloadFileToCache(
        url: asset.downloadUrl,
        fileName: asset.name,
        onProgress: (received, total) {
          if (total > 0) {
            downloadProgress = received / total;
            notifyListeners();
          }
        },
      );
      downloadedApkPath = path;
      _downloadedReleaseTag = availableRelease!.tagName;
      statusMessage = 'Bản ${availableRelease!.tagName} đã sẵn sàng cài đặt.';
      await nativeBridge.showUpdateReadyNotification(
        title: 'Đã tải xong bản cập nhật ${availableRelease!.tagName}',
        body: 'Chạm vào thông báo này để cài đặt ngay.',
        apkPath: path,
      );
    } catch (_) {
      if (!silent) {
        statusMessage = 'Tải bản cập nhật thất bại, hãy thử lại.';
      }
    } finally {
      isDownloading = false;
      notifyListeners();
    }
  }

  Future<bool> installDownloadedUpdate() async {
    final p = downloadedApkPath;
    if (p == null || !File(p).existsSync()) {
      downloadedApkPath = null;
      _downloadedReleaseTag = null;
      notifyListeners();
      if (availableRelease?.apkAsset != null && !isDownloading) {
        await downloadLatestApk(silent: false);
        final retryPath = downloadedApkPath;
        if (retryPath != null && File(retryPath).existsSync()) {
          return nativeBridge.installApk(retryPath);
        }
      }
      return false;
    }
    return nativeBridge.installApk(p);
  }
}
