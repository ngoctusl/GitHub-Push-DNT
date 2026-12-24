import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/app_version.dart';
import '../core/models.dart';
import 'github_api_service.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class _SingleDigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

class AppUpdateDownloadState {
  final bool isChecking;
  final bool isDownloading;
  final double progress;
  final int receivedBytes;
  final int totalBytes;
  final ReleaseInfo? release;
  final String? downloadedApkPath;
  final String? statusMessage;
  final String? errorMessage;

  const AppUpdateDownloadState({
    this.isChecking = false,
    this.isDownloading = false,
    this.progress = 0.0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.release,
    this.downloadedApkPath,
    this.statusMessage,
    this.errorMessage,
  });

  bool get hasUpdateAvailable => release != null;

  bool get isReadyToInstall =>
      release != null &&
      downloadedApkPath != null &&
      File(downloadedApkPath!).existsSync();

  AppUpdateDownloadState copyWith({
    bool? isChecking,
    bool? isDownloading,
    double? progress,
    int? receivedBytes,
    int? totalBytes,
    ReleaseInfo? release,
    bool clearRelease = false,
    String? downloadedApkPath,
    bool clearDownloadedApkPath = false,
    String? statusMessage,
    bool clearStatusMessage = false,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return AppUpdateDownloadState(
      isChecking: isChecking ?? this.isChecking,
      isDownloading: isDownloading ?? this.isDownloading,
      progress: progress ?? this.progress,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      release: clearRelease ? null : (release ?? this.release),
      downloadedApkPath: clearDownloadedApkPath
          ? null
          : (downloadedApkPath ?? this.downloadedApkPath),
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

class AppUpdaterService extends ChangeNotifier {
  static const String _keyEtag = 'dnt_update_etag';
  static const String _keyCacheJson = 'dnt_update_cache_json';
  static const int _minApkBytes = 5 * 1024 * 1024; // 5 MB

  final GitHubApiService api;
  final StorageService storage;
  final NativeBridgeService nativeBridge;

  final ValueNotifier<AppUpdateDownloadState> downloadState =
      ValueNotifier<AppUpdateDownloadState>(const AppUpdateDownloadState());

  bool autoDownloadEnabled = true;
  String updateRepo = AppVersion.defaultUpdateRepo;

  String? _downloadedReleaseTag;
  Timer? _periodicCheckTimer;
  Timer? _postBuildTimer1;
  Timer? _postBuildTimer2;
  DateTime? _lastCheckAt;

  AppUpdaterService({
    required this.api,
    required this.storage,
    required this.nativeBridge,
  });

  bool get isChecking => downloadState.value.isChecking;
  bool get isDownloading => downloadState.value.isDownloading;
  double get downloadProgress => downloadState.value.progress;
  ReleaseInfo? get availableRelease => downloadState.value.release;
  String? get downloadedApkPath => downloadState.value.downloadedApkPath;
  String? get statusMessage => downloadState.value.statusMessage;
  bool get hasReadyUpdate => downloadState.value.isReadyToInstall;
  bool get hasUpdateAvailable => downloadState.value.hasUpdateAvailable;

  void _emitState(AppUpdateDownloadState next) {
    downloadState.value = next;
    notifyListeners();
  }

  static String cleanChangelog(String raw) {
    if (raw.trim().isEmpty) return 'Cải thiện hiệu năng và độ ổn định ứng dụng.';
    final lines = raw.replaceAll('\r\n', '\n').split('\n');
    final out = <String>[];
    for (var line in lines) {
      var s = line.trim();
      if (s.isEmpty) continue;
      final lower = s.toLowerCase();
      if (lower.startsWith('**full changelog**') ||
          lower.startsWith('full changelog:') ||
          lower.startsWith('sha256') ||
          lower.startsWith('checksum') ||
          lower.startsWith('download:') ||
          lower.startsWith('![') ||
          lower == '---') {
        continue;
      }
      // Replace markdown links [text](url) -> text
      s = s.replaceAllMapped(RegExp(r'\[([^\]]+)\]\(https?://[^)]+\)'), (m) => m.group(1) ?? '');
      // Strip raw URLs
      s = s.replaceAll(RegExp(r'https?://\S+'), '').trim();
      // Strip trailing markdown link parentheses or empty bullets
      s = s.replaceAll(RegExp(r'\(\s*\)'), '').trim();
      if (s.isEmpty || s == '-' || s == '*' || s == '•') continue;
      out.add(s);
    }
    if (out.isEmpty) return 'Cải thiện hiệu năng và độ ổn định ứng dụng.';
    return out.join('\n');
  }

  static String formatMb(int bytes) {
    if (bytes <= 0) return '';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> init() async {
    autoDownloadEnabled = await storage.getAutoDownloadUpdate();
    updateRepo = await storage.getUpdateRepo(AppVersion.defaultUpdateRepo);
    notifyListeners();
    _periodicCheckTimer?.cancel();
    _periodicCheckTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      checkForUpdate(silent: true);
    });
    await checkForUpdate(silent: true);
  }

  Future<void> checkForUpdateIfStale(Duration minInterval) async {
    if (isChecking || isDownloading || hasReadyUpdate) return;
    final last = _lastCheckAt;
    if (last != null && DateTime.now().difference(last) < minInterval) return;
    await checkForUpdate(silent: true);
  }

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
    downloadState.dispose();
    super.dispose();
  }

  Future<void> setAutoDownload(bool enabled) async {
    autoDownloadEnabled = enabled;
    await storage.setAutoDownloadUpdate(enabled);
    notifyListeners();
    if (enabled && availableRelease != null && !hasReadyUpdate && !isDownloading) {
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

  Future<Directory> _getPersistentUpdateDir() async {
    final nativeFilesDir = await nativeBridge.getAppFilesDir();
    final basePath = (nativeFilesDir != null && nativeFilesDir.isNotEmpty)
        ? nativeFilesDir
        : (await getApplicationSupportDirectory()).path;
    final dir = Directory('$basePath${Platform.pathSeparator}app_updates');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _safeApkFileName(String tagName, String assetName) {
    final cleanTag = tagName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final cleanAsset = assetName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleanAsset.toLowerCase().contains(cleanTag.toLowerCase())) {
      return cleanAsset;
    }
    return '${cleanTag}_$cleanAsset';
  }

  Future<void> _cleanupOldApks(Directory dir, {String? keepFileName}) async {
    try {
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (keepFileName != null &&
            (name == keepFileName || name == '$keepFileName.part')) {
          continue;
        }
        if (name.endsWith('.apk') || name.endsWith('.apk.part')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Checks GitHub Releases latest with ETag (`If-None-Match`) caching + 403 redirect fallback.
  Future<ReleaseInfo?> _fetchLatestReleaseSmart(String owner, String repo) async {
    final prefs = await SharedPreferences.getInstance();
    final savedEtag = prefs.getString(_keyEtag);
    final savedJson = prefs.getString(_keyCacheJson);

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final apiUri = Uri.parse('https://api.github.com/repos/$owner/$repo/releases/latest');
      final req = await client.getUrl(apiUri);
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('X-GitHub-Api-Version', '2022-11-28');
      req.headers.set('User-Agent', 'GitHub-Push-DNT/${AppVersion.version}');
      if (api.hasToken) {
        req.headers.set('Authorization', 'Bearer ${api.token}');
      }
      if (savedEtag != null && savedEtag.isNotEmpty) {
        req.headers.set('If-None-Match', savedEtag);
      }

      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.statusCode == 304 && savedJson != null && savedJson.isNotEmpty) {
        await resp.drain<void>();
        final decoded = jsonDecode(savedJson);
        if (decoded is Map<String, dynamic>) {
          return ReleaseInfo.fromJson(decoded);
        }
      } else if (resp.statusCode == 200) {
        final bodyStr = await utf8.decodeStream(resp);
        final etag = resp.headers.value('etag');
        if (etag != null && etag.isNotEmpty) {
          await prefs.setString(_keyEtag, etag);
        }
        await prefs.setString(_keyCacheJson, bodyStr);
        final decoded = jsonDecode(bodyStr);
        if (decoded is Map<String, dynamic>) {
          return ReleaseInfo.fromJson(decoded);
        }
      } else if (resp.statusCode == 403 || resp.statusCode == 429) {
        await resp.drain<void>();
        return _fetchLatestReleaseRedirectFallback(client, owner, repo);
      } else {
        await resp.drain<void>();
      }
    } catch (_) {
      // Network/API hiccup -> try redirect fallback
      try {
        final fb = await _fetchLatestReleaseRedirectFallback(client, owner, repo);
        if (fb != null) return fb;
      } catch (_) {}
      // Last resort: cached release JSON
      if (savedJson != null && savedJson.isNotEmpty) {
        try {
          final decoded = jsonDecode(savedJson);
          if (decoded is Map<String, dynamic>) {
            return ReleaseInfo.fromJson(decoded);
          }
        } catch (_) {}
      }
    } finally {
      client.close(force: true);
    }
    return null;
  }

  /// Rate-limit (403/429) fallback: followRedirects=false on github.com/.../releases/latest
  /// -> parse Location /releases/tag/vX.Y.Z -> HEAD candidate APK URL for Content-Length.
  Future<ReleaseInfo?> _fetchLatestReleaseRedirectFallback(
    HttpClient client,
    String owner,
    String repo,
  ) async {
    final latestWebUri = Uri.parse('https://github.com/$owner/$repo/releases/latest');
    final req = await client.getUrl(latestWebUri);
    req.followRedirects = false;
    req.headers.set('User-Agent', 'GitHub-Push-DNT/${AppVersion.version}');
    final resp = await req.close().timeout(const Duration(seconds: 15));
    await resp.drain<void>();

    final location = resp.headers.value('location') ?? '';
    final match = RegExp(r'/releases/tag/([^/?#]+)').firstMatch(location);
    if (match == null) return null;
    final tag = Uri.decodeComponent(match.group(1)!).trim();
    if (tag.isEmpty) return null;

    final candidateNames = <String>[
      '$repo-$tag.apk',
      'GitHub-Push-DNT-$tag.apk',
      'app-release.apk',
    ];
    for (final fileName in candidateNames) {
      final url = 'https://github.com/$owner/$repo/releases/download/$tag/$fileName';
      try {
        final headReq = await client.headUrl(Uri.parse(url));
        headReq.followRedirects = true;
        headReq.headers.set('User-Agent', 'GitHub-Push-DNT/${AppVersion.version}');
        final headResp = await headReq.close().timeout(const Duration(seconds: 12));
        await headResp.drain<void>();
        if (headResp.statusCode >= 200 && headResp.statusCode < 300) {
          final contentLen = headResp.contentLength > 0 ? headResp.contentLength : 0;
          return ReleaseInfo(
            tagName: tag,
            name: tag,
            body: '',
            publishedAt: null,
            assets: [
              ReleaseAssetInfo(
                name: fileName,
                downloadUrl: url,
                size: contentLen,
              ),
            ],
          );
        }
      } catch (_) {}
    }
    return null;
  }

  Future<bool> checkForUpdate({bool silent = false}) async {
    if (isChecking) return hasUpdateAvailable;
    if (silent) {
      final policy = await storage.getNetworkPolicy();
      final allowed = await nativeBridge.isNetworkAllowed(policy);
      if (!allowed) return hasUpdateAvailable;
    }
    final parts = updateRepo.split('/');
    if (parts.length != 2) return false;

    _lastCheckAt = DateTime.now();
    _emitState(downloadState.value.copyWith(
      isChecking: true,
      statusMessage: silent ? downloadState.value.statusMessage : 'Đang kiểm tra phiên bản mới...',
      clearErrorMessage: true,
    ));

    try {
      final rel = await _fetchLatestReleaseSmart(parts[0], parts[1]);
      final asset = rel?.apkAsset;
      if (rel != null &&
          asset != null &&
          AppVersion.isNewer(rel.tagName, AppVersion.version)) {
        final dir = await _getPersistentUpdateDir();
        final fileName = _safeApkFileName(rel.tagName, asset.name);
        final apkFile = File('${dir.path}${Platform.pathSeparator}$fileName');

        // Always verify existing cached APK on disk before trusting it!
        bool alreadyVerified = false;
        if (await apkFile.exists()) {
          final ok = await nativeBridge.verifyApkIntegrity(
            filePath: apkFile.path,
            expectedSize: asset.size,
            expectedSha256: asset.digestSha256,
          );
          if (ok) {
            alreadyVerified = true;
          } else {
            try {
              await apkFile.delete();
            } catch (_) {}
          }
        }

        if (alreadyVerified) {
          _downloadedReleaseTag = rel.tagName;
          _emitState(downloadState.value.copyWith(
            isChecking: false,
            release: rel,
            downloadedApkPath: apkFile.path,
            progress: 1.0,
            receivedBytes: asset.size,
            totalBytes: asset.size,
            statusMessage: 'Bản ${rel.tagName} đã sẵn sàng cài đặt.',
            clearErrorMessage: true,
          ));
          return true;
        }

        _downloadedReleaseTag = null;
        _emitState(downloadState.value.copyWith(
          isChecking: false,
          release: rel,
          clearDownloadedApkPath: true,
          progress: 0.0,
          receivedBytes: 0,
          totalBytes: asset.size,
          statusMessage: 'Có phiên bản mới ${rel.tagName}',
          clearErrorMessage: true,
        ));
        if (autoDownloadEnabled && !isDownloading) {
          unawaited(downloadLatestApk(silent: silent));
        }
        return true;
      } else {
        // Already up-to-date -> clean old update APKs
        try {
          final dir = await _getPersistentUpdateDir();
          await _cleanupOldApks(dir);
        } catch (_) {}
        _downloadedReleaseTag = null;
        _emitState(downloadState.value.copyWith(
          isChecking: false,
          clearRelease: true,
          clearDownloadedApkPath: true,
          progress: 0.0,
          statusMessage: silent
              ? null
              : 'Bạn đang dùng phiên bản mới nhất (v${AppVersion.version}).',
          clearStatusMessage: silent,
          clearErrorMessage: true,
        ));
        return false;
      }
    } catch (_) {
      _emitState(downloadState.value.copyWith(
        isChecking: false,
        statusMessage: silent ? downloadState.value.statusMessage : 'Chưa tìm thấy bản phát hành mới.',
      ));
      return false;
    }
  }

  static bool _isApkMagic(List<int> bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04;
  }

  static bool _looksLikeHtmlOrJson(List<int> bytes) {
    final len = bytes.length < 16 ? bytes.length : 16;
    final head = String.fromCharCodes(bytes.sublist(0, len)).trimLeft().toLowerCase();
    return head.startsWith('<!doc') ||
        head.startsWith('<html') ||
        head.startsWith('<?xml') ||
        head.startsWith('{"');
  }

  Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> downloadLatestApk({bool silent = false}) async {
    final rel = availableRelease;
    final asset = rel?.apkAsset;
    if (rel == null || asset == null || isDownloading) return;

    final dir = await _getPersistentUpdateDir();
    final fileName = _safeApkFileName(rel.tagName, asset.name);
    final finalFile = File('${dir.path}${Platform.pathSeparator}$fileName');
    final partFile = File('${finalFile.path}.part');

    // If background worker is currently writing this .part (< 25s fresh), avoid race
    if (await partFile.exists()) {
      try {
        final stat = await partFile.stat();
        if (DateTime.now().difference(stat.modified).inSeconds < 12 &&
            stat.size > 0 &&
            silent) {
          return;
        }
      } catch (_) {}
    }

    // Re-verify if final APK already exists
    if (await finalFile.exists()) {
      final ok = await nativeBridge.verifyApkIntegrity(
        filePath: finalFile.path,
        expectedSize: asset.size,
        expectedSha256: asset.digestSha256,
      );
      if (ok) {
        _downloadedReleaseTag = rel.tagName;
        _emitState(downloadState.value.copyWith(
          isDownloading: false,
          progress: 1.0,
          receivedBytes: asset.size,
          totalBytes: asset.size,
          downloadedApkPath: finalFile.path,
          statusMessage: 'Bản ${rel.tagName} đã sẵn sàng cài đặt.',
          clearErrorMessage: true,
        ));
        return;
      }
      await _deleteQuietly(finalFile);
    }

    await _cleanupOldApks(dir, keepFileName: fileName);

    _emitState(downloadState.value.copyWith(
      isDownloading: true,
      progress: 0.0,
      receivedBytes: 0,
      totalBytes: asset.size,
      statusMessage: 'Đang tải bản cập nhật ${rel.tagName}...',
      clearErrorMessage: true,
    ));

    const maxAttempts = 3;
    const backoffsMs = <int>[1500, 2500, 3000];
    String? lastError;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      IOSink? sink;
      try {
        int existingLen = 0;
        if (await partFile.exists()) {
          existingLen = await partFile.length();
          if (asset.size > 0 && existingLen >= asset.size) {
            await _deleteQuietly(partFile);
            existingLen = 0;
          } else if (existingLen > 0) {
            // Verify existing .part header magic before Range-resuming!
            final raf = await partFile.open();
            try {
              final headBytes = await raf.read(16);
              if (!_isApkMagic(headBytes) || _looksLikeHtmlOrJson(headBytes)) {
                await raf.close();
                await _deleteQuietly(partFile);
                existingLen = 0;
              }
            } finally {
              try {
                await raf.close();
              } catch (_) {}
            }
          }
        }

        final req = await client.getUrl(Uri.parse(asset.downloadUrl));
        req.followRedirects = true;
        req.headers.set('User-Agent', 'GitHub-Push-DNT/${AppVersion.version}');
        if (existingLen > 0) {
          req.headers.set('Range', 'bytes=$existingLen-');
        }

        final resp = await req.close().timeout(const Duration(seconds: 25));

        // Handle HTTP 416 Range Not Satisfiable -> delete .part and restart from 0
        if (resp.statusCode == 416) {
          await resp.drain<void>();
          await _deleteQuietly(partFile);
          throw Exception('HTTP 416 — khởi động lại từ đầu');
        }

        if (resp.statusCode != 200 && resp.statusCode != 206) {
          await resp.drain<void>();
          await _deleteQuietly(partFile);
          throw Exception('HTTP ${resp.statusCode}');
        }

        // Fail-Fast #1: Header Content-Type check (reject HTML/text/JSON error pages)
        final contentType = (resp.headers.contentType?.mimeType ?? '').toLowerCase();
        if (contentType.startsWith('text/') || contentType.contains('application/json')) {
          await resp.drain<void>();
          await _deleteQuietly(partFile);
          throw Exception('Content-Type không hợp lệ ($contentType)');
        }

        // If server ignored Range and returned 200, restart from byte 0
        if (resp.statusCode == 200 && existingLen > 0) {
          await _deleteQuietly(partFile);
          existingLen = 0;
        }

        // Fail-Fast #2: Header Content-Length check against expectedSize
        final contentLen = resp.contentLength;
        if (asset.size > 0 && contentLen > 0 && (existingLen + contentLen) != asset.size) {
          await resp.drain<void>();
          await _deleteQuietly(partFile);
          throw Exception('Dung lượng không khớp (${existingLen + contentLen} != ${asset.size})');
        }

        final expectedTotal = asset.size > 0
            ? asset.size
            : (contentLen > 0 ? existingLen + contentLen : 0);

        // Prepare streaming SHA-256 sink (seeding existing .part bytes if resuming)
        final digestSink = _SingleDigestSink();
        final shaInput = sha256.startChunkedConversion(digestSink);
        if (existingLen > 0) {
          await for (final prevChunk in partFile.openRead()) {
            shaInput.add(prevChunk);
          }
        }

        final activeSink = partFile.openWrite(
          mode: existingLen > 0 ? FileMode.append : FileMode.writeOnly,
        );
        sink = activeSink;

        int received = existingLen;
        bool checkedFirstChunk = existingLen > 0;
        final headerBuf = <int>[];
        int lastUiEmitMs = 0;
        int lastNotifPct = -1;

        await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
          if (chunk.isEmpty) continue;

          // Fail-Fast #3: First-chunk magic bytes check (PK\x03\x04)
          if (!checkedFirstChunk) {
            headerBuf.addAll(chunk.take(16));
            if (headerBuf.length >= 4) {
              checkedFirstChunk = true;
              if (!_isApkMagic(headerBuf) || _looksLikeHtmlOrJson(headerBuf)) {
                throw Exception('Tệp tải về không phải APK hợp lệ (sai chữ ký PK)');
              }
            }
          }

          received += chunk.length;
          // Fail-Fast #4: Overflow guard
          if (asset.size > 0 && received > asset.size) {
            throw Exception('Dung lượng tải vượt quá kích thước chuẩn');
          }

          shaInput.add(chunk);
          activeSink.add(chunk);

          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastUiEmitMs >= 350) {
            lastUiEmitMs = nowMs;
            final ratio = expectedTotal > 0
                ? (received / expectedTotal).clamp(0.0, 0.99)
                : 0.0;
            final pct = (ratio * 100).round();
            _emitState(downloadState.value.copyWith(
              isDownloading: true,
              progress: ratio,
              receivedBytes: received,
              totalBytes: expectedTotal,
              statusMessage: expectedTotal > 0
                  ? 'Đang tải ${rel.tagName}: $pct% (${formatMb(received)}/${formatMb(expectedTotal)})'
                  : 'Đang tải ${rel.tagName}: ${formatMb(received)}',
            ));
            if (pct != lastNotifPct && (pct - lastNotifPct).abs() >= 4) {
              lastNotifPct = pct;
              unawaited(nativeBridge.showUpdateProgressNotification(
                title: 'Đang tải cập nhật ${rel.tagName}',
                body: expectedTotal > 0
                    ? '$pct% • ${formatMb(received)} / ${formatMb(expectedTotal)}'
                    : formatMb(received),
                progress: pct,
              ));
            }
          }
        }

        await activeSink.flush();
        await activeSink.close();
        sink = null;
        shaInput.close();

        // Verify minimum size & streaming SHA-256
        if (received < _minApkBytes) {
          throw Exception('Tệp APK quá nhỏ ($received bytes)');
        }
        if (asset.size > 0 && received != asset.size) {
          throw Exception('Tải thiếu dữ liệu ($received/${asset.size} bytes)');
        }
        final computedSha = digestSink.value?.toString().toLowerCase();
        if (asset.digestSha256 != null &&
            asset.digestSha256!.length == 64 &&
            computedSha != asset.digestSha256) {
          throw Exception('Sai mã kiểm tra SHA-256');
        }

        // Native final integrity check (size + SHA-256 + ZipFile AndroidManifest.xml + PackageManager)
        final nativeOk = await nativeBridge.verifyApkIntegrity(
          filePath: partFile.path,
          expectedSize: asset.size,
          expectedSha256: asset.digestSha256,
        );
        if (!nativeOk) {
          throw Exception('Kiểm tra toàn vẹn APK thất bại');
        }

        // Atomic rename .apk.part -> .apk
        await _deleteQuietly(finalFile);
        await partFile.rename(finalFile.path);
        await _cleanupOldApks(dir, keepFileName: fileName);

        _downloadedReleaseTag = rel.tagName;
        await nativeBridge.showUpdateProgressNotification(
          title: '',
          body: '',
          progress: -1,
        );
        _emitState(downloadState.value.copyWith(
          isDownloading: false,
          progress: 1.0,
          receivedBytes: received,
          totalBytes: expectedTotal > 0 ? expectedTotal : received,
          downloadedApkPath: finalFile.path,
          statusMessage: 'Bản ${rel.tagName} đã sẵn sàng cài đặt.',
          clearErrorMessage: true,
        ));
        await nativeBridge.showUpdateReadyNotification(
          title: 'Đã tải xong bản cập nhật ${rel.tagName}',
          body: 'Chạm để cài đặt ngay',
          apkPath: finalFile.path,
        );
        return;
      } catch (e) {
        lastError = e.toString().replaceFirst('Exception: ', '');
        try {
          await sink?.close();
        } catch (_) {}
        // Mandatory rule: ALWAYS purge corrupt .part before retrying (never Range-append onto corrupt file)
        await _deleteQuietly(partFile);
        if (attempt < maxAttempts) {
          await Future.delayed(Duration(milliseconds: backoffsMs[attempt - 1]));
        }
      } finally {
        client.close(force: true);
      }
    }

    await nativeBridge.showUpdateProgressNotification(
      title: '',
      body: '',
      progress: -1,
    );
    _emitState(downloadState.value.copyWith(
      isDownloading: false,
      progress: 0.0,
      statusMessage: silent
          ? downloadState.value.statusMessage
          : 'Tải bản cập nhật thất bại ($lastError). Hãy thử lại.',
      errorMessage: lastError,
    ));
  }

  Future<bool> installDownloadedUpdate() async {
    final p = downloadedApkPath;
    final rel = availableRelease;
    final asset = rel?.apkAsset;
    if (p != null && File(p).existsSync()) {
      final ok = await nativeBridge.verifyApkIntegrity(
        filePath: p,
        expectedSize: asset?.size ?? 0,
        expectedSha256: asset?.digestSha256,
      );
      if (ok) {
        return nativeBridge.installApk(p);
      }
      await _deleteQuietly(File(p));
    }

    _downloadedReleaseTag = null;
    _emitState(downloadState.value.copyWith(
      clearDownloadedApkPath: true,
      progress: 0.0,
    ));

    if (asset != null && !isDownloading) {
      await downloadLatestApk(silent: false);
      final retryPath = downloadedApkPath;
      if (retryPath != null && File(retryPath).existsSync()) {
        return nativeBridge.installApk(retryPath);
      }
    }
    return false;
  }
}
