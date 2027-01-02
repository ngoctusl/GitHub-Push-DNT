import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class StorageService {
  SharedPreferences? _cachedPrefs;

  Future<SharedPreferences> _prefs() async {
    return _cachedPrefs ??= await SharedPreferences.getInstance();
  }
  static const String _keyToken = 'gh_pat_token_v1';
  static const String _keySelectedRepo = 'gh_selected_repo_full_name';
  static const String _keyWatchedRepos = 'gh_watched_repos';
  static const String _keyNotifiedRunIds = 'gh_notified_run_ids';
  static const String _keyAutoDownloadUpdate = 'dnt_auto_download_update';
  static const String _keyUpdateRepo = 'dnt_update_repo';
  static const String _keyPollSeconds = 'gh_poll_seconds';

  // Auto-ZIP watcher, per-project rules & cleanup preferences
  static const String _keyAutoWatchEnabled = 'zip_auto_watch_enabled';
  static const String _keyAutoPushMode = 'zip_auto_push_mode'; // 'ask' or 'auto'
  static const String _keyWatchFolder = 'zip_watch_folder';
  static const String _keyProcessedZips = 'zip_processed_signatures';
  static const String _keyDeleteZipAfterPush = 'zip_delete_after_push';
  static const String _keyKeepLatestZipOnly = 'zip_keep_latest_only';
  static const String _keyZipRepoRules = 'zip_repo_rules_json';
  static const String _keyStrictRuleOnly = 'zip_strict_rule_only';
  static const String _keyMaxZipSizeMb = 'zip_max_size_mb'; // 0 = unlimited
  static const String _keyZipScanSeconds = 'zip_scan_seconds';
  static const String _keyNetworkPolicy = 'dnt_network_policy'; // 'any', 'wifi', 'cellular'
  static const String _keyRepoDisplayNames = 'dnt_repo_display_names_json';
  static const String _keyRepoGeminiUrls = 'dnt_repo_gemini_urls_json';
  static const String _keyGeminiAutoFix = 'dnt_gemini_auto_fix_enabled';
  static const String _keyRepoGeminiAutoDl = 'dnt_repo_gemini_auto_dl_json';
  static const String _keyRepoKeepReleases = 'dnt_repo_keep_releases_json';
  static const String _keyRepoPruneArtifacts = 'dnt_repo_prune_artifacts_json';
  static const String _keyCancelOldBuildMaxPercent = 'dnt_cancel_old_build_max_percent';
  static const String _keyGeminiContinuousZipWatch = 'dnt_gemini_continuous_zip_watch';
  static const String _keyLocalKotlinBuildEnabled = 'dnt_local_kotlin_build_enabled';
  static const String _keyLocalBuildAutoInstall = 'dnt_local_build_auto_install';

  Future<String?> getToken() async {
    final prefs = await _prefs();
    final encoded = prefs.getString(_keyToken);
    if (encoded == null || encoded.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(encoded));
    } catch (_) {
      return encoded;
    }
  }

  Future<void> saveToken(String token) async {
    final prefs = await _prefs();
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_keyToken);
    } else {
      await prefs.setString(_keyToken, base64Encode(utf8.encode(trimmed)));
    }
  }

  Future<void> clearToken() async {
    final prefs = await _prefs();
    await prefs.remove(_keyToken);
  }

  Future<String?> getSelectedRepo() async {
    final prefs = await _prefs();
    return prefs.getString(_keySelectedRepo);
  }

  Future<void> saveSelectedRepo(String fullName) async {
    final prefs = await _prefs();
    await prefs.setString(_keySelectedRepo, fullName);
  }

  Future<List<String>> getWatchedRepos() async {
    final prefs = await _prefs();
    return prefs.getStringList(_keyWatchedRepos) ?? <String>[];
  }

  Future<void> saveWatchedRepos(List<String> repos) async {
    final prefs = await _prefs();
    await prefs.setStringList(_keyWatchedRepos, repos.toSet().toList());
  }

  Future<Set<String>> getNotifiedRunKeys() async {
    final prefs = await _prefs();
    final list = prefs.getStringList(_keyNotifiedRunIds) ?? <String>[];
    return list.toSet();
  }

  Future<void> markRunNotified(String runKey) async {
    final prefs = await _prefs();
    final list = prefs.getStringList(_keyNotifiedRunIds) ?? <String>[];
    if (!list.contains(runKey)) {
      list.add(runKey);
      final trimmed = list.length > 200 ? list.sublist(list.length - 200) : list;
      await prefs.setStringList(_keyNotifiedRunIds, trimmed);
    }
  }

  Future<bool> getAutoDownloadUpdate() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyAutoDownloadUpdate) ?? true;
  }

  Future<void> setAutoDownloadUpdate(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyAutoDownloadUpdate, enabled);
  }

  Future<String> getUpdateRepo(String fallback) async {
    final prefs = await _prefs();
    final saved = prefs.getString(_keyUpdateRepo);
    if (saved == null || saved.trim().isEmpty) return fallback;
    return saved.trim();
  }

  Future<void> setUpdateRepo(String repoFullName) async {
    final prefs = await _prefs();
    await prefs.setString(_keyUpdateRepo, repoFullName.trim());
  }

  Future<int> getPollSeconds() async {
    final prefs = await _prefs();
    return prefs.getInt(_keyPollSeconds) ?? 15;
  }

  Future<void> setPollSeconds(int seconds) async {
    final prefs = await _prefs();
    await prefs.setInt(_keyPollSeconds, seconds.clamp(10, 120));
  }

  Future<bool> getAutoWatchEnabled() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyAutoWatchEnabled) ?? false;
  }

  Future<void> setAutoWatchEnabled(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyAutoWatchEnabled, enabled);
  }

  Future<String> getAutoPushMode() async {
    final prefs = await _prefs();
    final v = prefs.getString(_keyAutoPushMode);
    return (v == 'auto' || v == 'ask') ? v! : 'ask';
  }

  Future<void> setAutoPushMode(String mode) async {
    final prefs = await _prefs();
    await prefs.setString(_keyAutoPushMode, mode == 'auto' ? 'auto' : 'ask');
  }

  Future<String?> getWatchFolder() async {
    final prefs = await _prefs();
    return prefs.getString(_keyWatchFolder);
  }

  Future<void> setWatchFolder(String path) async {
    final prefs = await _prefs();
    await prefs.setString(_keyWatchFolder, path);
  }

  Future<Set<String>> getProcessedZipSignatures() async {
    final prefs = await _prefs();
    return (prefs.getStringList(_keyProcessedZips) ?? <String>[]).toSet();
  }

  Future<void> addProcessedZipSignature(String sig) async {
    final prefs = await _prefs();
    final list = prefs.getStringList(_keyProcessedZips) ?? <String>[];
    if (!list.contains(sig)) {
      list.add(sig);
      final trimmed = list.length > 300 ? list.sublist(list.length - 300) : list;
      await prefs.setStringList(_keyProcessedZips, trimmed);
    }
  }

  Future<bool> getDeleteZipAfterPush() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyDeleteZipAfterPush) ?? false;
  }

  Future<void> setDeleteZipAfterPush(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyDeleteZipAfterPush, enabled);
  }

  Future<bool> getKeepLatestZipOnly() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyKeepLatestZipOnly) ?? true;
  }

  Future<void> setKeepLatestZipOnly(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyKeepLatestZipOnly, enabled);
  }

  Future<Map<String, String>> getZipRepoRules() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyZipRepoRules);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return <String, String>{};
  }

  Future<void> saveZipRepoRules(Map<String, String> rules) async {
    final prefs = await _prefs();
    await prefs.setString(_keyZipRepoRules, jsonEncode(rules));
  }

  Future<bool> getStrictRuleOnly() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyStrictRuleOnly) ?? false;
  }

  Future<void> setStrictRuleOnly(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyStrictRuleOnly, enabled);
  }

  Future<int> getMaxZipSizeMb() async {
    final prefs = await _prefs();
    return prefs.getInt(_keyMaxZipSizeMb) ?? 200;
  }

  Future<void> setMaxZipSizeMb(int mb) async {
    final prefs = await _prefs();
    await prefs.setInt(_keyMaxZipSizeMb, mb < 0 ? 0 : mb);
  }

  Future<int> getZipScanSeconds() async {
    final prefs = await _prefs();
    return (prefs.getInt(_keyZipScanSeconds) ?? 3).clamp(2, 120);
  }

  Future<void> setZipScanSeconds(int seconds) async {
    final prefs = await _prefs();
    await prefs.setInt(_keyZipScanSeconds, seconds.clamp(2, 120));
  }

  Future<String> getNetworkPolicy() async {
    final prefs = await _prefs();
    final v = prefs.getString(_keyNetworkPolicy);
    if (v == 'wifi' || v == 'cellular' || v == 'any') return v!;
    return 'any';
  }

  Future<void> setNetworkPolicy(String policy) async {
    final prefs = await _prefs();
    final safe = (policy == 'wifi' || policy == 'cellular') ? policy : 'any';
    await prefs.setString(_keyNetworkPolicy, safe);
  }

  Future<Map<String, String>> getRepoDisplayNames() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyRepoDisplayNames);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return <String, String>{};
  }

  Future<void> saveRepoDisplayNames(Map<String, String> names) async {
    final prefs = await _prefs();
    await prefs.setString(_keyRepoDisplayNames, jsonEncode(names));
  }

  Future<Map<String, String>> getRepoGeminiUrls() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyRepoGeminiUrls);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return <String, String>{};
  }

  Future<void> saveRepoGeminiUrls(Map<String, String> urls) async {
    final prefs = await _prefs();
    await prefs.setString(_keyRepoGeminiUrls, jsonEncode(urls));
  }

  Future<bool> getGeminiAutoFixEnabled() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyGeminiAutoFix) ?? false;
  }

  Future<void> saveGeminiAutoFixEnabled(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyGeminiAutoFix, enabled);
  }

  Future<Map<String, bool>> getRepoGeminiAutoDownloadMap() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyRepoGeminiAutoDl);
    if (raw == null || raw.isEmpty) return <String, bool>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((k, v) => MapEntry(k.toString(), v == true));
      }
    } catch (_) {}
    return <String, bool>{};
  }

  Future<void> saveRepoGeminiAutoDownloadMap(Map<String, bool> map) async {
    final prefs = await _prefs();
    await prefs.setString(_keyRepoGeminiAutoDl, jsonEncode(map));
  }

  Future<Map<String, int>> getRepoKeepReleasesMap() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyRepoKeepReleases);
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final out = <String, int>{};
        decoded.forEach((k, v) {
          final parsed = (v is num) ? v.toInt() : int.tryParse(v.toString());
          if (parsed != null) out[k.toString()] = parsed;
        });
        return out;
      }
    } catch (_) {}
    return <String, int>{};
  }

  Future<void> saveRepoKeepReleasesMap(Map<String, int> map) async {
    final prefs = await _prefs();
    await prefs.setString(_keyRepoKeepReleases, jsonEncode(map));
  }

  Future<Map<String, bool>> getRepoPruneArtifactsMap() async {
    final prefs = await _prefs();
    final raw = prefs.getString(_keyRepoPruneArtifacts);
    if (raw == null || raw.isEmpty) return <String, bool>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((k, v) => MapEntry(k.toString(), v == true));
      }
    } catch (_) {}
    return <String, bool>{};
  }

  Future<void> saveRepoPruneArtifactsMap(Map<String, bool> map) async {
    final prefs = await _prefs();
    await prefs.setString(_keyRepoPruneArtifacts, jsonEncode(map));
  }

  Future<int> getCancelOldBuildMaxPercent() async {
    final prefs = await _prefs();
    return (prefs.getInt(_keyCancelOldBuildMaxPercent) ?? 20).clamp(0, 95);
  }

  Future<void> setCancelOldBuildMaxPercent(int percent) async {
    final prefs = await _prefs();
    await prefs.setInt(_keyCancelOldBuildMaxPercent, percent.clamp(0, 95));
  }

  Future<bool> getGeminiContinuousZipWatch() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyGeminiContinuousZipWatch) ?? false;
  }

  Future<void> setGeminiContinuousZipWatch(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyGeminiContinuousZipWatch, enabled);
  }

  Future<bool> getLocalKotlinBuildEnabled() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyLocalKotlinBuildEnabled) ?? false;
  }

  Future<void> setLocalKotlinBuildEnabled(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyLocalKotlinBuildEnabled, enabled);
  }

  Future<bool> getLocalBuildAutoInstall() async {
    final prefs = await _prefs();
    return prefs.getBool(_keyLocalBuildAutoInstall) ?? true;
  }

  Future<void> setLocalBuildAutoInstall(bool enabled) async {
    final prefs = await _prefs();
    await prefs.setBool(_keyLocalBuildAutoInstall, enabled);
  }
}
