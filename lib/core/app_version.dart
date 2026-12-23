class AppVersion {
  static const String version = '1.0.113';
  static const int buildNumber = 114;
  static const String displayName = 'GitHub Push - DNT';
  static const String defaultUpdateRepo = 'ngoctusl/GitHub-Push-DNT';

  /// Compares two version strings (supports optional "+build" suffix).
  /// Returns > 0 if [a] > [b], 0 if equal, < 0 if [a] < [b].
  static int compareVersions(String a, String b) {
    final normA = a.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final normB = b.trim().replaceFirst(RegExp(r'^[vV]'), '');

    final splitA = normA.split('+');
    final splitB = normB.split('+');

    final aParts = splitA.first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final bParts = splitB.first.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final maxLen = aParts.length > bParts.length ? aParts.length : bParts.length;

    for (int i = 0; i < maxLen; i++) {
      final va = i < aParts.length ? aParts[i] : 0;
      final vb = i < bParts.length ? bParts[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }

    if (splitA.length > 1 && splitB.length > 1) {
      final ba = int.tryParse(splitA[1]) ?? 0;
      final bb = int.tryParse(splitB[1]) ?? 0;
      if (ba != bb) return ba.compareTo(bb);
    }
    return 0;
  }

  /// Compares two semantic version strings (e.g. "1.0.10" > "1.0.9").
  static bool isNewer(String remoteTag, String currentVersion) {
    return compareVersions(remoteTag, currentVersion) > 0;
  }
}
