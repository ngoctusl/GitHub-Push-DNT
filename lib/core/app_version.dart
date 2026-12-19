class AppVersion {
  static const String version = '1.0.9';
  static const int buildNumber = 10;
  static const String displayName = 'GitHub Push - DNT';
  static const String defaultUpdateRepo = 'ngoctusl/GitHub-Push-DNT';

  /// Compares two semantic version strings (e.g. "1.0.7" > "1.0.6").
  static bool isNewer(String remoteTag, String currentVersion) {
    final cleanRemote = remoteTag.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final cleanCurrent = currentVersion.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final rParts = cleanRemote.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final cParts = cleanCurrent.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final maxLen = rParts.length > cParts.length ? rParts.length : cParts.length;
    for (int i = 0; i < maxLen; i++) {
      final r = i < rParts.length ? rParts[i] : 0;
      final c = i < cParts.length ? cParts[i] : 0;
      if (r > c) return true;
      if (r < c) return false;
    }
    return false;
  }
}
