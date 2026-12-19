import 'package:flutter/services.dart';

class NativeBridgeService {
  static const MethodChannel _channel = MethodChannel('com.dnt.github_push_dnt/native');

  void Function(String tab)? onOpenTab;

  NativeBridgeService() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openTab') {
        final tab = call.arguments?.toString() ?? '';
        if (tab.isNotEmpty) {
          onOpenTab?.call(tab);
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
    String openTab = 'projects',
  }) async {
    try {
      await _channel.invokeMethod('showAlertNotification', {
        'id': id,
        'title': title,
        'body': body,
        'isError': isError,
        'openTab': openTab,
      });
    } catch (_) {}
  }

  Future<void> startMonitorService({
    required String title,
    required String body,
  }) async {
    try {
      await _channel.invokeMethod('startMonitorService', {
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<void> stopMonitorService() async {
    try {
      await _channel.invokeMethod('stopMonitorService');
    } catch (_) {}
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
}
