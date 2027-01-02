import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../core/models.dart';

class GitHubApiException implements Exception {
  final int statusCode;
  final String message;

  GitHubApiException(this.statusCode, this.message);

  @override
  String toString() => 'GitHub API ($statusCode): $message';
}

class BranchTreeSnapshot {
  final bool isEmptyRepo;
  final String? commitSha;
  final String? treeSha;
  final List<RepoTreeEntry> entries;

  const BranchTreeSnapshot({
    required this.isEmptyRepo,
    required this.commitSha,
    required this.treeSha,
    required this.entries,
  });
}

Future<Archive> _decodeLogZipInIsolate(Uint8List bytes) {
  return Isolate.run<Archive>(() => ZipDecoder().decodeBytes(bytes));
}

class GitHubApiService {
  static const String _baseUrl = 'https://api.github.com';
  static const Duration _defaultTimeout = Duration(seconds: 20);
  static const Duration _transferTimeout = Duration(seconds: 45);
  final http.Client _client = http.Client();
  final Map<String, String> _etagCache = <String, String>{};
  final Map<String, dynamic> _etagBodyCache = <String, dynamic>{};
  String _token;
  String? lastLogError;

  GitHubApiService(this._token);

  void dispose() {
    _client.close();
  }

  Future<http.Response> _get(Uri uri, {Map<String, String>? headers, Duration? timeout}) {
    return _client.get(uri, headers: headers ?? _headers).timeout(timeout ?? _defaultTimeout);
  }

  Future<http.Response> _post(Uri uri, {Map<String, String>? headers, Object? body, Duration? timeout}) {
    return _client.post(uri, headers: headers ?? _headers, body: body).timeout(timeout ?? _transferTimeout);
  }

  Future<http.Response> _put(Uri uri, {Map<String, String>? headers, Object? body, Duration? timeout}) {
    return _client.put(uri, headers: headers ?? _headers, body: body).timeout(timeout ?? _transferTimeout);
  }

  Future<http.Response> _patch(Uri uri, {Map<String, String>? headers, Object? body, Duration? timeout}) {
    return _client.patch(uri, headers: headers ?? _headers, body: body).timeout(timeout ?? _defaultTimeout);
  }

  Future<http.Response> _delete(Uri uri, {Map<String, String>? headers, Duration? timeout}) {
    return _client.delete(uri, headers: headers ?? _headers).timeout(timeout ?? _defaultTimeout);
  }

  String get token => _token;

  void updateToken(String newToken) {
    _token = newToken.trim();
    _etagCache.clear();
    _etagBodyCache.clear();
  }

  /// GET with ETag (If-None-Match) so unchanged GitHub polls return 304 without burning API quota.
  Future<({int statusCode, dynamic body})> _getWithEtag(Uri uri) async {
    final key = uri.toString();
    final hdrs = Map<String, String>.from(_headers);
    final cachedEtag = _etagCache[key];
    if (cachedEtag != null && cachedEtag.isNotEmpty && _etagBodyCache.containsKey(key)) {
      hdrs['If-None-Match'] = cachedEtag;
    }
    final res = await _get(uri, headers: hdrs);
    if (res.statusCode == 304 && _etagBodyCache.containsKey(key)) {
      return (statusCode: 200, body: _etagBodyCache[key]);
    }
    if (res.statusCode == 404) {
      return (statusCode: 404, body: null);
    }
    _ensureOk(res);
    final decoded = _decodeBody(res);
    final newEtag = res.headers['etag'];
    if (newEtag != null && newEtag.isNotEmpty) {
      if (_etagCache.length > 120) {
        _etagCache.clear();
        _etagBodyCache.clear();
      }
      _etagCache[key] = newEtag;
      _etagBodyCache[key] = decoded;
    }
    return (statusCode: res.statusCode, body: decoded);
  }

  bool get hasToken => _token.isNotEmpty;

  Map<String, String> get _headers => {
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'GitHub-Push-DNT/1.0',
        if (_token.isNotEmpty) 'Authorization': 'Bearer $_token',
      };

  dynamic _decodeBody(http.Response res) {
    if (res.body.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(res.bodyBytes));
    } catch (_) {
      return res.body;
    }
  }

  void _ensureOk(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    final decoded = _decodeBody(res);
    String msg = 'Lỗi không xác định';
    if (decoded is Map<String, dynamic> && decoded['message'] != null) {
      msg = decoded['message'].toString();
    } else if (res.body.isNotEmpty) {
      msg = res.body;
    }
    throw GitHubApiException(res.statusCode, msg);
  }

  /// Exact Git blob SHA-1: sha1("blob <length>\0<bytes>")
  static String computeGitBlobSha(Uint8List bytes) {
    final header = utf8.encode('blob ${bytes.length}\x00');
    final combined = Uint8List(header.length + bytes.length);
    combined.setRange(0, header.length, header);
    combined.setRange(header.length, combined.length, bytes);
    return sha1.convert(combined).toString();
  }

  Future<GitHubUser> getCurrentUser() async {
    final res = await _get(Uri.parse('$_baseUrl/user'), headers: _headers);
    _ensureOk(res);
    return GitHubUser.fromJson(_decodeBody(res) as Map<String, dynamic>);
  }

  Future<List<GitHubRepo>> listRepos() async {
    final uri = Uri.parse(
      '$_baseUrl/user/repos?sort=pushed&direction=desc&per_page=100&affiliation=owner,collaborator',
    );
    final res = await _get(uri, headers: _headers);
    _ensureOk(res);
    final list = _decodeBody(res) as List<dynamic>;
    return list
        .whereType<Map<String, dynamic>>()
        .map(GitHubRepo.fromJson)
        .toList();
  }

  Future<GitHubRepo> createRepo({
    required String name,
    String description = '',
    bool isPrivate = false,
    bool autoInit = true,
  }) async {
    final res = await _post(
      Uri.parse('$_baseUrl/user/repos'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': name.trim(),
        'description': description.trim(),
        'private': isPrivate,
        'auto_init': autoInit,
      }),
    );
    _ensureOk(res);
    return GitHubRepo.fromJson(_decodeBody(res) as Map<String, dynamic>);
  }

  /// Permanently deletes a GitHub repository. Requires `delete_repo` (Classic PAT)
  /// or `Administration: Read and write` (Fine-grained PAT).
  Future<void> deleteRepo(String owner, String repo) async {
    final res = await _delete(
      Uri.parse('$_baseUrl/repos/$owner/$repo'),
      headers: _headers,
    );
    if (res.statusCode == 404) return;
    if (res.statusCode == 403) {
      throw GitHubApiException(
        403,
        'Token hiện tại chưa có quyền xoá repo. Hãy vào GitHub → Settings → Developer settings → Personal access tokens, tick thêm quyền "delete_repo" (Classic) hoặc "Administration: Read and write" (Fine-grained) rồi lưu lại Token trong tab Cài đặt.',
      );
    }
    _ensureOk(res);
    final prefix = '$_baseUrl/repos/$owner/$repo';
    _etagCache.removeWhere((k, _) => k.startsWith(prefix));
    _etagBodyCache.removeWhere((k, _) => k.startsWith(prefix));
  }

  Future<List<String>> listBranches(String owner, String repo) async {
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/branches?per_page=100'),
      headers: _headers,
    );
    if (res.statusCode == 404 || res.statusCode == 409) {
      return <String>[];
    }
    _ensureOk(res);
    final list = _decodeBody(res) as List<dynamic>;
    return list
        .whereType<Map<String, dynamic>>()
        .map((e) => (e['name'] ?? '').toString())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Future<BranchTreeSnapshot> getBranchTree(
    String owner,
    String repo,
    String branch,
  ) async {
    final refRes = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/ref/heads/${Uri.encodeComponent(branch)}'),
      headers: _headers,
    );
    if (refRes.statusCode == 404 || refRes.statusCode == 409) {
      return const BranchTreeSnapshot(
        isEmptyRepo: true,
        commitSha: null,
        treeSha: null,
        entries: <RepoTreeEntry>[],
      );
    }
    _ensureOk(refRes);
    final refData = _decodeBody(refRes) as Map<String, dynamic>;
    final obj = refData['object'] as Map<String, dynamic>;
    final commitSha = (obj['sha'] ?? '').toString();

    final commitRes = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/commits/$commitSha'),
      headers: _headers,
    );
    _ensureOk(commitRes);
    final commitData = _decodeBody(commitRes) as Map<String, dynamic>;
    final treeObj = commitData['tree'] as Map<String, dynamic>;
    final treeSha = (treeObj['sha'] ?? '').toString();

    final treeRes = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/trees/$treeSha?recursive=1'),
      headers: _headers,
    );
    _ensureOk(treeRes);
    final treeData = _decodeBody(treeRes) as Map<String, dynamic>;
    final rawTree = treeData['tree'] as List<dynamic>? ?? <dynamic>[];
    final entries = rawTree
        .whereType<Map<String, dynamic>>()
        .map(RepoTreeEntry.fromJson)
        .toList();

    return BranchTreeSnapshot(
      isEmptyRepo: false,
      commitSha: commitSha,
      treeSha: treeSha,
      entries: entries,
    );
  }

  Future<String> _createBlob(
    String owner,
    String repo,
    Uint8List bytes, {
    String? filePath,
  }) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/blobs'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'content': base64Encode(bytes),
        'encoding': 'base64',
      }),
    );
    try {
      _ensureOk(res);
    } on GitHubApiException catch (e) {
      if (filePath != null && filePath.isNotEmpty) {
        final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
        throw GitHubApiException(e.statusCode, 'Blob $filePath ($mb MB): ${e.message}');
      }
      rethrow;
    }
    final data = _decodeBody(res) as Map<String, dynamic>;
    return (data['sha'] ?? '').toString();
  }

  Future<void> _putFileContents({
    required String owner,
    required String repo,
    required String branch,
    required String path,
    required Uint8List bytes,
    required String message,
    String? existingSha,
  }) async {
    final encodedPath = path.split('/').map(Uri.encodeComponent).join('/');
    final payload = <String, dynamic>{
      'message': message,
      'content': base64Encode(bytes),
      'branch': branch,
    };
    if (existingSha != null && existingSha.isNotEmpty) {
      payload['sha'] = existingSha;
    }
    final res = await _put(
      Uri.parse('$_baseUrl/repos/$owner/$repo/contents/$encodedPath'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
    _ensureOk(res);
  }

  Future<void> deleteSingleFile({
    required String owner,
    required String repo,
    required String branch,
    required String path,
    required String sha,
    required String message,
  }) async {
    final encodedPath = path.split('/').map(Uri.encodeComponent).join('/');
    final req = http.Request(
      'DELETE',
      Uri.parse('$_baseUrl/repos/$owner/$repo/contents/$encodedPath'),
    );
    req.headers.addAll({..._headers, 'Content-Type': 'application/json'});
    req.body = jsonEncode({
      'message': message,
      'sha': sha,
      'branch': branch,
    });
    final streamed = await _client.send(req).timeout(_defaultTimeout);
    final res = await http.Response.fromStream(streamed);
    _ensureOk(res);
  }

  Future<String> getFileTextContent(
    String owner,
    String repo,
    String branch,
    String path,
  ) async {
    final encodedPath = path.split('/').map(Uri.encodeComponent).join('/');
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/contents/$encodedPath?ref=${Uri.encodeComponent(branch)}'),
      headers: _headers,
    );
    _ensureOk(res);
    final data = _decodeBody(res) as Map<String, dynamic>;
    final rawContent = (data['content'] ?? '').toString().replaceAll('\n', '');
    return utf8.decode(base64Decode(rawContent), allowMalformed: true);
  }

  /// Pushes multiple added/modified/deleted files in ONE atomic Git commit
  /// (so GitHub Actions only triggers once, just like GitHub Desktop).
  Future<String> atomicPushFiles({
    required String owner,
    required String repo,
    required String branch,
    required List<StagedFile> files,
    required String commitMessage,
    void Function(int done, int total, String stage)? onProgress,
  }) async {
    final selected = files.where((f) => f.selected && f.status != FileChangeStatus.unchanged).toList();
    if (selected.isEmpty) {
      throw GitHubApiException(400, 'Không có thay đổi nào được chọn để đẩy lên.');
    }

    onProgress?.call(0, selected.length, 'Đang kiểm tra nhánh $branch...');
    var snapshot = await getBranchTree(owner, repo, branch);

    // Handle brand-new empty repo by seeding the first non-deleted file
    var remaining = List<StagedFile>.from(selected);
    if (snapshot.isEmptyRepo) {
      StagedFile? seed;
      for (final f in remaining) {
        if (f.status != FileChangeStatus.deleted && f.bytes != null) {
          seed = f;
          break;
        }
      }
      if (seed == null) {
        throw GitHubApiException(400, 'Kho lưu trữ đang trống, cần ít nhất 1 tệp mới.');
      }
      onProgress?.call(0, selected.length, 'Đang khởi tạo nhánh $branch...');
      await _putFileContents(
        owner: owner,
        repo: repo,
        branch: branch,
        path: seed.repoPath,
        bytes: seed.bytes!,
        message: remaining.length == 1 ? commitMessage : 'Initialize $branch',
      );
      remaining.remove(seed);
      snapshot = await getBranchTree(owner, repo, branch);
      if (remaining.isEmpty) {
        return snapshot.commitSha ?? '';
      }
    }

    final toUpload = remaining
        .where((f) => f.status != FileChangeStatus.deleted && f.bytes != null)
        .toList();
    final toDelete = remaining
        .where((f) => f.status == FileChangeStatus.deleted)
        .toList();

    final treeItems = <Map<String, dynamic>>[];
    int uploaded = 0;
    const int batchSize = 5;

    for (int i = 0; i < toUpload.length; i += batchSize) {
      final end = (i + batchSize > toUpload.length) ? toUpload.length : i + batchSize;
      final batch = toUpload.sublist(i, end);

      final futures = batch.map((file) async {
        final blobSha = await _createBlob(owner, repo, file.bytes!, filePath: file.repoPath);
        return <String, dynamic>{
          'path': file.repoPath,
          'mode': '100644',
          'type': 'blob',
          'sha': blobSha,
        };
      }).toList();

      final results = await Future.wait(futures);
      treeItems.addAll(results);
      uploaded += batch.length;
      onProgress?.call(
        uploaded,
        toUpload.length,
        'Đang tải lên $uploaded/${toUpload.length} tệp...',
      );
    }

    for (final del in toDelete) {
      treeItems.add(<String, dynamic>{
        'path': del.repoPath,
        'mode': '100644',
        'type': 'blob',
        'sha': null,
      });
    }

    onProgress?.call(toUpload.length, toUpload.length, 'Đang tạo Git Tree...');
    final treeRes = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/trees'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'base_tree': snapshot.treeSha,
        'tree': treeItems,
      }),
    );
    try {
      _ensureOk(treeRes);
    } on GitHubApiException catch (e) {
      throw GitHubApiException(e.statusCode, 'Git Tree (${treeItems.length} tệp): ${e.message}');
    }
    final newTreeSha = ((_decodeBody(treeRes) as Map<String, dynamic>)['sha'] ?? '').toString();

    onProgress?.call(toUpload.length, toUpload.length, 'Đang tạo Commit...');
    final commitRes = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/commits'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'message': commitMessage.trim().isEmpty ? 'Update via GitHub Push - DNT' : commitMessage.trim(),
        'tree': newTreeSha,
        'parents': [snapshot.commitSha],
      }),
    );
    _ensureOk(commitRes);
    final newCommitSha = ((_decodeBody(commitRes) as Map<String, dynamic>)['sha'] ?? '').toString();

    onProgress?.call(toUpload.length, toUpload.length, 'Đang cập nhật nhánh $branch...');
    final patchRes = await _patch(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/refs/heads/${Uri.encodeComponent(branch)}'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'sha': newCommitSha,
        'force': false,
      }),
    );
    _ensureOk(patchRes);

    return newCommitSha;
  }

  Future<List<WorkflowRunInfo>> listWorkflowRuns(
    String owner,
    String repo, {
    int perPage = 15,
  }) async {
    final res = await _getWithEtag(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs?per_page=$perPage'),
    );
    if (res.statusCode == 404 || res.body is! Map<String, dynamic>) return <WorkflowRunInfo>[];
    final data = res.body as Map<String, dynamic>;
    final raw = data['workflow_runs'] as List<dynamic>? ?? <dynamic>[];
    final fullName = '$owner/$repo';
    return raw
        .whereType<Map<String, dynamic>>()
        .map((e) => WorkflowRunInfo.fromJson(e, fullName))
        .toList();
  }

  Future<bool> cancelWorkflowRun(String owner, String repo, int runId) async {
    try {
      final res = await _post(
        Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/cancel'),
        headers: _headers,
      );
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<List<WorkflowJobInfo>> listRunJobs(
    String owner,
    String repo,
    int runId,
  ) async {
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/jobs?per_page=50'),
      headers: _headers,
    );
    if (res.statusCode == 404) return <WorkflowJobInfo>[];
    _ensureOk(res);
    final data = _decodeBody(res) as Map<String, dynamic>;
    final raw = data['jobs'] as List<dynamic>? ?? <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(WorkflowJobInfo.fromJson)
        .toList();
  }

  /// Downloads bytes from a GitHub Actions log endpoint (302 -> Azure Blob SAS)
  /// without ever forwarding Authorization headers to the redirected storage URL.
  Future<Uint8List?> _downloadRedirectedLogBytes(Uri apiUri, {int maxAttempts = 2}) async {
    lastLogError = null;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      final client = http.Client();
      try {
        final req = http.Request('GET', apiUri);
        req.headers.addAll(_headers);
        req.followRedirects = false;

        final streamed = await client.send(req).timeout(_defaultTimeout);
        final status = streamed.statusCode;

        if (status == 301 || status == 302 || status == 307 || status == 308) {
          final location = streamed.headers['location'];
          await streamed.stream.drain<void>();
          if (location != null && location.isNotEmpty) {
            final redirectUri = apiUri.resolve(location);
            final blobClient = http.Client();
            try {
              final logRes = await blobClient.get(
                redirectUri,
                headers: const <String, String>{
                  'User-Agent': 'GitHub-Push-DNT/1.0',
                  'Accept': '*/*',
                },
              ).timeout(_transferTimeout);
              if (logRes.statusCode >= 200 && logRes.statusCode < 300 && logRes.bodyBytes.isNotEmpty) {
                return logRes.bodyBytes;
              }
              lastLogError = 'Azure log HTTP ${logRes.statusCode}';
            } finally {
              blobClient.close();
            }
          } else {
            lastLogError = 'Redirect thiếu Location (HTTP $status)';
          }
        } else if (status >= 200 && status < 300) {
          final direct = await http.Response.fromStream(streamed).timeout(_transferTimeout);
          if (direct.bodyBytes.isNotEmpty) {
            return direct.bodyBytes;
          }
          lastLogError = 'Log trống (HTTP $status)';
        } else {
          await streamed.stream.drain<void>();
          if (status == 403) {
            lastLogError = 'HTTP 403 — Token thiếu quyền đọc Actions/workflow';
            break;
          } else if (status == 410) {
            lastLogError = 'HTTP 410 — Log build đã hết hạn trên GitHub';
            break;
          } else {
            lastLogError = 'GitHub log API HTTP $status';
          }
        }
      } catch (e) {
        lastLogError = 'Lỗi kết nối tải log: $e';
      } finally {
        client.close();
      }

      if (attempt < maxAttempts) {
        await Future<void>.delayed(const Duration(milliseconds: 2200));
      }
    }
    return null;
  }

  /// Downloads plain-text job logs safely with retry for post-failure flush lag.
  Future<String> downloadJobLog(String owner, String repo, int jobId) async {
    final bytes = await _downloadRedirectedLogBytes(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/jobs/$jobId/logs'),
      maxAttempts: 2,
    );
    if (bytes == null || bytes.isEmpty) return '';
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Fallback: downloads the full workflow run logs ZIP and extracts failed job text logs.
  Future<String> downloadRunLogsFallback(
    String owner,
    String repo,
    int runId, {
    List<String> preferredJobNames = const <String>[],
  }) async {
    final bytes = await _downloadRedirectedLogBytes(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/logs'),
      maxAttempts: 1,
    );
    if (bytes == null || bytes.isEmpty) return '';
    try {
      final archive = await _decodeLogZipInIsolate(bytes);
      final txtFiles = archive.files
          .where((f) => f.isFile && f.name.toLowerCase().endsWith('.txt'))
          .toList();
      if (txtFiles.isEmpty) {
        lastLogError = 'Gói log ZIP trên GitHub trống (job bị hủy hoặc dừng trước khi chạy step)';
        return '';
      }

      final normalizedPreferred = preferredJobNames
          .map((n) => n.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ''))
          .where((n) => n.isNotEmpty)
          .toList();

      // Prefer top-level job summary logs (no '/') matching failed job names
      final topLevel = txtFiles.where((f) => !f.name.contains('/')).toList();
      final candidates = topLevel.isNotEmpty ? topLevel : txtFiles;

      final matched = <ArchiveFile>[];
      if (normalizedPreferred.isNotEmpty) {
        for (final f in candidates) {
          final norm = f.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');
          if (normalizedPreferred.any((p) => norm.contains(p))) {
            matched.add(f);
          }
        }
      }
      final chosen = matched.isNotEmpty ? matched : candidates;
      final sb = StringBuffer();
      for (final f in chosen.take(3)) {
        final content = f.content;
        if (content is List<int>) {
          final text = utf8.decode(content, allowMalformed: true).trim();
          if (text.isNotEmpty) {
            sb.writeln(text);
          }
        }
      }
      return sb.toString().trim();
    } catch (e) {
      lastLogError = 'Lỗi giải nén ZIP log: $e';
      return '';
    }
  }

  /// Layer 3 fallback: fetches GitHub Check Run annotations for a job
  /// (captures startup/billing/YAML/runner errors when no step log file exists).
  Future<List<String>> listJobAnnotations(String owner, String repo, int jobId) async {
    try {
      final res = await _get(
        Uri.parse('$_baseUrl/repos/$owner/$repo/check-runs/$jobId/annotations?per_page=30'),
        headers: _headers,
      );
      if (res.statusCode < 200 || res.statusCode >= 300) return <String>[];
      final data = _decodeBody(res);
      if (data is! List) return <String>[];
      final out = <String>[];
      for (final item in data) {
        if (item is Map<String, dynamic>) {
          final msg = (item['message'] ?? '').toString().trim();
          if (msg.isEmpty) continue;
          final title = (item['title'] ?? '').toString().trim();
          final path = (item['path'] ?? '').toString().trim();
          final line = (item['start_line'] as num?)?.toInt() ?? 0;
          final loc = (path.isNotEmpty && path != '.github')
              ? (line > 0 ? '$path:$line: ' : '$path: ')
              : '';
          final prefix = title.isNotEmpty ? '[$title] ' : '';
          out.add('$loc$prefix$msg');
        }
      }
      return out;
    } catch (_) {
      return <String>[];
    }
  }

  Future<void> rerunFailedJobs(String owner, String repo, int runId) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/rerun-failed-jobs'),
      headers: _headers,
    );
    _ensureOk(res);
  }

  Future<void> rerunWorkflow(String owner, String repo, int runId) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/rerun'),
      headers: _headers,
    );
    _ensureOk(res);
  }

  /// Smart re-run: uses /rerun for cancelled runs, or tries /rerun-failed-jobs with /rerun fallback for failed runs.
  Future<void> rerunRunSmart(String owner, String repo, int runId, {bool isCancelled = false}) async {
    if (isCancelled) {
      await rerunWorkflow(owner, repo, runId);
      return;
    }
    try {
      await rerunFailedJobs(owner, repo, runId);
    } catch (_) {
      await rerunWorkflow(owner, repo, runId);
    }
  }


  Future<ReleaseInfo?> getLatestRelease(String owner, String repo) async {
    final res = await _getWithEtag(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases/latest'),
    );
    if (res.statusCode == 404 || res.body is! Map<String, dynamic>) return null;
    return ReleaseInfo.fromJson(res.body as Map<String, dynamic>);
  }

  Future<List<ReleaseInfo>> listReleases(String owner, String repo, {int perPage = 15, int page = 1}) async {
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases?per_page=$perPage&page=$page'),
      headers: _headers,
    );
    if (res.statusCode == 404) return <ReleaseInfo>[];
    _ensureOk(res);
    final data = _decodeBody(res);
    if (data is! List) return <ReleaseInfo>[];
    return data
        .whereType<Map<String, dynamic>>()
        .map(ReleaseInfo.fromJson)
        .toList();
  }

  Future<List<ReleaseInfo>> listAllReleases(
    String owner,
    String repo, {
    int maxPages = 5,
  }) async {
    final all = <ReleaseInfo>[];
    for (int page = 1; page <= maxPages; page++) {
      final batch = await listReleases(owner, repo, perPage: 100, page: page);
      if (batch.isEmpty) break;
      all.addAll(batch);
      if (batch.length < 100) break;
    }
    all.sort((a, b) {
      final ta = a.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final tb = b.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return tb.compareTo(ta);
    });
    return all;
  }

  Future<void> deleteRelease(
    String owner,
    String repo,
    int releaseId, {
    String? tagName,
    bool deleteTag = true,
  }) async {
    final res = await _delete(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases/$releaseId'),
      headers: _headers,
    );
    if (res.statusCode != 404) {
      _ensureOk(res);
    }
    if (deleteTag && tagName != null && tagName.trim().isNotEmpty) {
      try {
        final encodedTag = Uri.encodeComponent(tagName.trim());
        await _delete(
          Uri.parse('$_baseUrl/repos/$owner/$repo/git/refs/tags/$encodedTag'),
          headers: _headers,
        );
      } catch (_) {}
    }
    final latestKey = '$_baseUrl/repos/$owner/$repo/releases/latest';
    _etagCache.remove(latestKey);
    _etagBodyCache.remove(latestKey);
  }

  /// Creates a GitHub Release for [tagName] (or returns the existing one if the tag already has a release).
  Future<({int id, String htmlUrl})> createOrGetRelease({
    required String owner,
    required String repo,
    required String tagName,
    required String name,
    String body = '',
  }) async {
    final encodedTag = Uri.encodeComponent(tagName.trim());
    final existing = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases/tags/$encodedTag'),
      headers: _headers,
    );
    if (existing.statusCode == 200) {
      final data = _decodeBody(existing);
      if (data is Map<String, dynamic>) {
        return (
          id: (data['id'] as num?)?.toInt() ?? 0,
          htmlUrl: (data['html_url'] ?? '').toString(),
        );
      }
    }
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'tag_name': tagName.trim(),
        'name': name.trim().isNotEmpty ? name.trim() : tagName.trim(),
        'body': body,
        'draft': false,
        'prerelease': false,
      }),
    );
    _ensureOk(res);
    final data = _decodeBody(res) as Map<String, dynamic>;
    final latestKey = '$_baseUrl/repos/$owner/$repo/releases/latest';
    _etagCache.remove(latestKey);
    _etagBodyCache.remove(latestKey);
    return (
      id: (data['id'] as num?)?.toInt() ?? 0,
      htmlUrl: (data['html_url'] ?? '').toString(),
    );
  }

  /// Uploads a local APK/asset file directly to a GitHub Release (replacing any existing asset with the same name).
  Future<String> uploadReleaseAsset({
    required String owner,
    required String repo,
    required int releaseId,
    required String filePath,
    required String assetName,
  }) async {
    final file = File(filePath);
    if (!file.existsSync()) {
      throw GitHubApiException(400, 'Không tìm thấy file APK để tải lên: $filePath');
    }
    // Remove existing asset with the same name if re-uploading
    try {
      final listRes = await _get(
        Uri.parse('$_baseUrl/repos/$owner/$repo/releases/$releaseId/assets?per_page=100'),
        headers: _headers,
      );
      if (listRes.statusCode == 200) {
        final decoded = _decodeBody(listRes);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic> &&
                (item['name'] ?? '').toString().toLowerCase() == assetName.toLowerCase()) {
              final assetId = (item['id'] as num?)?.toInt() ?? 0;
              if (assetId > 0) {
                await _delete(
                  Uri.parse('$_baseUrl/repos/$owner/$repo/releases/assets/$assetId'),
                  headers: _headers,
                );
              }
            }
          }
        }
      }
    } catch (_) {}

    final bytes = await file.readAsBytes();
    final uploadUri = Uri.parse(
      'https://uploads.github.com/repos/$owner/$repo/releases/$releaseId/assets?name=${Uri.encodeComponent(assetName)}',
    );
    final res = await _post(
      uploadUri,
      headers: {
        ..._headers,
        'Content-Type': 'application/vnd.android.package-archive',
      },
      body: bytes,
      timeout: const Duration(seconds: 90),
    );
    _ensureOk(res);
    final data = _decodeBody(res);
    final latestKey = '$_baseUrl/repos/$owner/$repo/releases/latest';
    _etagCache.remove(latestKey);
    _etagBodyCache.remove(latestKey);
    if (data is Map<String, dynamic>) {
      return (data['browser_download_url'] ?? '').toString();
    }
    return '';
  }

  /// Keeps only the [keepCount] newest published GitHub Releases (>= 1) and deletes older releases + git tags.
  Future<int> pruneOldReleases(String owner, String repo, {required int keepCount}) async {
    if (keepCount < 1) return 0;
    final all = <ReleaseInfo>[];
    for (int page = 1; page <= 5; page++) {
      final batch = await listReleases(owner, repo, perPage: 100, page: page);
      if (batch.isEmpty) break;
      all.addAll(batch);
      if (batch.length < 100) break;
    }
    final published = all.where((r) => !r.isDraft && r.id > 0).toList()
      ..sort((a, b) {
        final ta = a.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final tb = b.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return tb.compareTo(ta);
      });
    if (published.length <= keepCount) return 0;

    int deleted = 0;
    for (final rel in published.sublist(keepCount)) {
      try {
        final delRel = await _delete(
          Uri.parse('$_baseUrl/repos/$owner/$repo/releases/${rel.id}'),
          headers: _headers,
        );
        if (delRel.statusCode >= 200 && delRel.statusCode < 300) {
          deleted++;
          if (rel.tagName.isNotEmpty) {
            final encodedTag = Uri.encodeComponent(rel.tagName);
            await _delete(
              Uri.parse('$_baseUrl/repos/$owner/$repo/git/refs/tags/$encodedTag'),
              headers: _headers,
            );
          }
        }
      } catch (_) {}
    }
    return deleted;
  }

  static bool _isErrorArtifactName(String name) {
    final lower = name.toLowerCase();
    return lower.contains('error') ||
        lower.contains('log') ||
        lower.contains('crash') ||
        lower.contains('fail') ||
        lower.contains('report') ||
        lower.contains('debug') ||
        lower.contains('loi');
  }

  /// Deletes uploaded GitHub Actions artifacts to reclaim storage quota while preserving
  /// any error/log artifacts and artifacts belonging to failed runs in [preserveRunIds].
  Future<({int deletedCount, int freedBytes})> pruneActionsArtifacts(
    String owner,
    String repo, {
    Set<int> preserveRunIds = const <int>{},
  }) async {
    int deletedCount = 0;
    int freedBytes = 0;
    for (int page = 1; page <= 5; page++) {
      final res = await _get(
        Uri.parse('$_baseUrl/repos/$owner/$repo/actions/artifacts?per_page=100&page=$page'),
        headers: _headers,
      );
      if (res.statusCode == 404) break;
      _ensureOk(res);
      final data = _decodeBody(res);
      if (data is! Map<String, dynamic>) break;
      final list = data['artifacts'];
      if (list is! List || list.isEmpty) break;

      for (final item in list) {
        if (item is! Map<String, dynamic>) continue;
        if (item['expired'] == true) continue;
        final id = (item['id'] as num?)?.toInt() ?? 0;
        if (id <= 0) continue;
        final name = (item['name'] ?? '').toString();
        if (_isErrorArtifactName(name)) continue;
        final wfRun = item['workflow_run'];
        final runId = (wfRun is Map<String, dynamic>)
            ? ((wfRun['id'] as num?)?.toInt() ?? 0)
            : 0;
        if (runId > 0 && preserveRunIds.contains(runId)) continue;

        final sizeBytes = (item['size_in_bytes'] as num?)?.toInt() ?? 0;
        try {
          final del = await _delete(
            Uri.parse('$_baseUrl/repos/$owner/$repo/actions/artifacts/$id'),
            headers: _headers,
          );
          if (del.statusCode >= 200 && del.statusCode < 300) {
            deletedCount++;
            freedBytes += sizeBytes;
          }
        } catch (_) {}
      }
      if (list.length < 100) break;
    }
    return (deletedCount: deletedCount, freedBytes: freedBytes);
  }

  Future<String> downloadFileToCache({
    required String url,
    required String fileName,
    bool useAuthHeader = false,
    void Function(int received, int total)? onProgress,
  }) async {
    final dir = await getTemporaryDirectory();
    final safeName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final outFile = File('${dir.path}/$safeName');

    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      req.headers['User-Agent'] = 'GitHub-Push-DNT/1.0';
      if (useAuthHeader && _token.isNotEmpty) {
        req.headers['Authorization'] = 'Bearer $_token';
      }
      final res = await client.send(req);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw GitHubApiException(res.statusCode, 'Không thể tải tệp về máy.');
      }
      final total = res.contentLength ?? 0;
      int received = 0;
      final sink = outFile.openWrite();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      return outFile.path;
    } finally {
      client.close();
    }
  }
}
