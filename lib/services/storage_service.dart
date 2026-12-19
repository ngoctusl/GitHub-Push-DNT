import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class StorageService {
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

  Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = prefs.getString(_keyToken);
    if (encoded == null || encoded.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(encoded));
    } catch (_) {
      return encoded;
    }
  }

  Future<void> saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_keyToken);
    } else {
      await prefs.setString(_keyToken, base64Encode(utf8.encode(trimmed)));
    }
  }

  Future<void> clearToken() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyToken);
  }

  Future<String?> getSelectedRepo() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keySelectedRepo);
  }

  Future<void> saveSelectedRepo(String fullName) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keySelectedRepo, fullName);
  }

  Future<List<String>> getWatchedRepos() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_keyWatchedRepos) ?? <String>[];
  }

  Future<void> saveWatchedRepos(List<String> repos) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_keyWatchedRepos, repos.toSet().toList());
  }

  Future<Set<String>> getNotifiedRunKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keyNotifiedRunIds) ?? <String>[];
    return list.toSet();
  }

  Future<void> markRunNotified(String runKey) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keyNotifiedRunIds) ?? <String>[];
    if (!list.contains(runKey)) {
      list.add(runKey);
      final trimmed = list.length > 200 ? list.sublist(list.length - 200) : list;
      await prefs.setStringList(_keyNotifiedRunIds, trimmed);
    }
  }

  Future<bool> getAutoDownloadUpdate() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyAutoDownloadUpdate) ?? true;
  }

  Future<void> setAutoDownloadUpdate(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoDownloadUpdate, enabled);
  }

  Future<String> getUpdateRepo(String fallback) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_keyUpdateRepo);
    if (saved == null || saved.trim().isEmpty) return fallback;
    return saved.trim();
  }

  Future<void> setUpdateRepo(String repoFullName) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyUpdateRepo, repoFullName.trim());
  }

  Future<int> getPollSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyPollSeconds) ?? 15;
  }

  Future<void> setPollSeconds(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyPollSeconds, seconds.clamp(10, 120));
  }

  Future<bool> getAutoWatchEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyAutoWatchEnabled) ?? false;
  }

  Future<void> setAutoWatchEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoWatchEnabled, enabled);
  }

  Future<String> getAutoPushMode() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_keyAutoPushMode);
    return (v == 'auto' || v == 'ask') ? v! : 'ask';
  }

  Future<void> setAutoPushMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAutoPushMode, mode == 'auto' ? 'auto' : 'ask');
  }

  Future<String?> getWatchFolder() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_keyWatchFolder);
  }

  Future<void> setWatchFolder(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyWatchFolder, path);
  }

  Future<Set<String>> getProcessedZipSignatures() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_keyProcessedZips) ?? <String>[]).toSet();
  }

  Future<void> addProcessedZipSignature(String sig) async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_keyProcessedZips) ?? <String>[];
    if (!list.contains(sig)) {
      list.add(sig);
      final trimmed = list.length > 300 ? list.sublist(list.length - 300) : list;
      await prefs.setStringList(_keyProcessedZips, trimmed);
    }
  }

  Future<bool> getDeleteZipAfterPush() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyDeleteZipAfterPush) ?? false;
  }

  Future<void> setDeleteZipAfterPush(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyDeleteZipAfterPush, enabled);
  }

  Future<bool> getKeepLatestZipOnly() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyKeepLatestZipOnly) ?? true;
  }

  Future<void> setKeepLatestZipOnly(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyKeepLatestZipOnly, enabled);
  }

  Future<Map<String, String>> getZipRepoRules() async {
    final prefs = await SharedPreferences.getInstance();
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyZipRepoRules, jsonEncode(rules));
  }

  Future<bool> getStrictRuleOnly() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyStrictRuleOnly) ?? false;
  }

  Future<void> setStrictRuleOnly(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyStrictRuleOnly, enabled);
  }

  Future<int> getMaxZipSizeMb() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyMaxZipSizeMb) ?? 200;
  }

  Future<void> setMaxZipSizeMb(int mb) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyMaxZipSizeMb, mb < 0 ? 0 : mb);
  }

  Future<int> getZipScanSeconds() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getInt(_keyZipScanSeconds) ?? 3).clamp(2, 120);
  }

  Future<void> setZipScanSeconds(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyZipScanSeconds, seconds.clamp(2, 120));
  }
}
