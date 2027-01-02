import 'dart:convert';
import 'package:flutter/services.dart';

class NativeBridgeService {
  static const MethodChannel _channel = MethodChannel('com.dnt.github_push_dnt/native');

  void Function(String tab)? onOpenTab;
  void Function(String reason)? onNativeBackgroundTick;
  void Function(String url)? onGeminiUrlChanged;
  void Function(String status)? onGeminiWatchStatus;

  NativeBridgeService() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openTab') {
        final tab = call.arguments?.toString() ?? '';
        if (tab.isNotEmpty) {
          onOpenTab?.call(tab);
        }
      } else if (call.method == 'nativeBackgroundTick') {
        final reason = call.arguments?.toString() ?? 'heartbeat';
        onNativeBackgroundTick?.call(reason);
      } else if (call.method == 'geminiUrlChanged') {
        final url = call.arguments?.toString() ?? '';
        if (url.isNotEmpty) {
          onGeminiUrlChanged?.call(url);
        }
      } else if (call.method == 'geminiWatchStatus') {
        final st = call.arguments?.toString() ?? '';
        if (st.isNotEmpty) {
          onGeminiWatchStatus?.call(st);
        }
      }
      return null;
    });
  }

  Future<String?> consumePendingOpenTab() async {
    try {
      final res = await _channel.invokeMethod<String>('consumePendingOpenTab');
      return (res != null && res.isNotEmpty) ? res : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('requestNotificationPermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasStoragePermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('hasStoragePermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestStoragePermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('requestStoragePermission');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> getDefaultDownloadDir() async {
    try {
      final res = await _channel.invokeMethod<String>('getDefaultDownloadDir');
      if (res != null && res.isNotEmpty) return res;
    } catch (_) {}
    return '/storage/emulated/0/Download';
  }

  Future<void> showAlertNotification({
    required int id,
    required String title,
    required String body,
    bool isError = false,
    String? status,
    String openTab = 'projects',
    int? progress,
    bool silentUpdate = false,
  }) async {
    final effectiveStatus = status ?? (isError ? 'error' : 'success');
    try {
      await _channel.invokeMethod('showAlertNotification', {
        'id': id,
        'title': title,
        'body': body,
        'isError': isError || effectiveStatus == 'error',
        'status': effectiveStatus,
        'openTab': openTab,
        if (progress != null) 'progress': progress,
        'silentUpdate': silentUpdate,
      });
    } catch (_) {}
  }

  String? _lastServiceTitle;
  String? _lastServiceBody;

  Future<void> startMonitorService({
    required String title,
    required String body,
    bool force = false,
  }) async {
    if (!force && _lastServiceTitle == title && _lastServiceBody == body) {
      return;
    }
    try {
      await _channel.invokeMethod('startMonitorService', {
        'title': title,
        'body': body,
      });
      _lastServiceTitle = title;
      _lastServiceBody = body;
    } catch (_) {}
  }

  Future<void> syncActiveBuilds({
    required String token,
    required List<Map<String, dynamic>> activeRuns,
  }) async {
    try {
      await _channel.invokeMethod('syncActiveBuilds', {
        'token': token,
        'runsJson': jsonEncode(activeRuns),
      });
    } catch (_) {}
  }

  Future<void> stopMonitorService() async {
    _lastServiceTitle = null;
    _lastServiceBody = null;
    try {
      await _channel.invokeMethod('stopMonitorService');
    } catch (_) {}
  }

  Future<void> showUpdateProgressNotification({
    required String title,
    required String body,
    required int progress,
  }) async {
    try {
      await _channel.invokeMethod('showUpdateProgressNotification', {
        'title': title,
        'body': body,
        'progress': progress,
      });
    } catch (_) {}
  }

  Future<void> showUpdateReadyNotification({
    required String title,
    required String body,
    required String apkPath,
  }) async {
    try {
      await _channel.invokeMethod('showUpdateReadyNotification', {
        'title': title,
        'body': body,
        'apkPath': apkPath,
      });
    } catch (_) {}
  }

  Future<String?> getAppFilesDir() async {
    try {
      return await _channel.invokeMethod<String>('getAppFilesDir');
    } catch (_) {
      return null;
    }
  }

  Future<bool> verifyApkIntegrity({
    required String filePath,
    int expectedSize = 0,
    String? expectedSha256,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('verifyApkIntegrity', {
        'path': filePath,
        'expectedSize': expectedSize,
        'expectedSha256': expectedSha256 ?? '',
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<String> getNetworkType() async {
    try {
      final res = await _channel.invokeMethod<String>('getNetworkType');
      return res ?? 'any';
    } catch (_) {
      return 'any';
    }
  }

  Future<bool> isNetworkAllowed(String policy) async {
    final type = await getNetworkType();
    if (type == 'none') return false;
    if (policy == 'wifi') return type == 'wifi' || type == 'any';
    if (policy == 'cellular') return type == 'cellular' || type == 'any';
    return true;
  }

  Future<bool> installApk(String filePath) async {
    try {
      final res = await _channel.invokeMethod<bool>('installApk', {
        'path': filePath,
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openGeminiWebView({
    required String url,
    String? prompt,
    bool autoSend = false,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('openGeminiWebView', {
        'url': url,
        'prompt': prompt ?? '',
        'autoSend': autoSend,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> loadGeminiTabUrl(String url) async {
    try {
      await _channel.invokeMethod('geminiLoadUrl', {'url': url});
    } catch (_) {}
  }

  Future<void> reloadGeminiTab() async {
    try {
      await _channel.invokeMethod('geminiReload');
    } catch (_) {}
  }

  Future<String?> getGeminiTabUrl() async {
    try {
      return await _channel.invokeMethod<String>('geminiGetCurrentUrl');
    } catch (_) {
      return null;
    }
  }






  Future<void> setGeminiContinuousZipWatch(
    bool enabled, {
    List<String> allowedUrls = const <String>[],
    bool restrictToAllowedUrls = false,
    Map<String, String> projectVersions = const <String, String>{},
  }) async {
    try {
      await _channel.invokeMethod<bool>('geminiSetContinuousZipWatch', {
        'enabled': enabled,
        'allowedUrls': allowedUrls,
        'restrictToAllowedUrls': restrictToAllowedUrls,
        'projectVersions': projectVersions,
      });
    } catch (_) {}
  }

  Future<void> clearPendingGeminiError(String url) async {
    if (url.trim().isEmpty) return;
    try {
      await _channel.invokeMethod<bool>('geminiClearPendingError', {
        'url': url,
      });
    } catch (_) {}
  }

  Future<bool> sendErrorToGeminiTab({
    required String url,
    required String prompt,
    bool autoDownloadZip = false,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('geminiSendError', {
        'url': url,
        'prompt': prompt,
        'autoDownloadZip': autoDownloadZip,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isTermuxInstalled() async {
    try {
      final res = await _channel.invokeMethod<bool>('isTermuxInstalled');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openTermuxApp() async {
    try {
      final res = await _channel.invokeMethod<bool>('openTermuxApp');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasTermuxRunCommandPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('hasTermuxRunCommandPermission');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestTermuxRunCommandPermission() async {
    try {
      final res = await _channel.invokeMethod<bool>('requestTermuxRunCommandPermission');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> runTermuxCommand({
    required String commandPath,
    List<String> arguments = const <String>[],
    bool background = true,
    String workdir = '/data/data/com.termux/files/home',
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('runTermuxCommand', {
        'commandPath': commandPath,
        'arguments': arguments,
        'background': background,
        'workdir': workdir,
      });
      if (res != null) {
        return res.map((k, v) => MapEntry(k.toString(), v));
      }
      return <String, dynamic>{'ok': false, 'error': 'Không có phản hồi từ native'};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': e.toString()};
    }
  }

  Future<bool> openExternalUrl(String url) async {
    try {
      final res = await _channel.invokeMethod<bool>('openExternalUrl', {
        'url': url,
      });
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasNotificationPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('hasNotificationPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openNotificationSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openNotificationSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasInstallPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('hasInstallPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestInstallPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('requestInstallPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasBatteryOptimizationIgnored() async {
    try {
      return (await _channel.invokeMethod<bool>('hasBatteryOptimizationIgnored')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      return (await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> hasOverlayPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('hasOverlayPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestOverlayPermission() async {
    try {
      return (await _channel.invokeMethod<bool>('requestOverlayPermission')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openOemOtherPermissions() async {
    try {
      return (await _channel.invokeMethod<bool>('openOemOtherPermissions')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openOemAutostartSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openOemAutostartSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openAppInfoSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openAppInfoSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> getDeviceBrandLabel() async {
    try {
      final res = await _channel.invokeMethod<String>('getDeviceBrandLabel');
      if (res != null && res.isNotEmpty) return res;
    } catch (_) {}
    return 'Android';
  }
}
