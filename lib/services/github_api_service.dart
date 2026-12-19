import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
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

class GitHubApiService {
  static const String _baseUrl = 'https://api.github.com';
  static const Duration _defaultTimeout = Duration(seconds: 20);
  static const Duration _transferTimeout = Duration(seconds: 45);
  final http.Client _client = http.Client();
  String _token;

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

  String get token => _token;

  void updateToken(String newToken) {
    _token = newToken.trim();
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

  Future<String> _createBlob(String owner, String repo, Uint8List bytes) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/git/blobs'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'content': base64Encode(bytes),
        'encoding': 'base64',
      }),
    );
    _ensureOk(res);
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
        final blobSha = await _createBlob(owner, repo, file.bytes!);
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
    _ensureOk(treeRes);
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
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs?per_page=$perPage'),
      headers: _headers,
    );
    if (res.statusCode == 404) return <WorkflowRunInfo>[];
    _ensureOk(res);
    final data = _decodeBody(res) as Map<String, dynamic>;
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

  /// Downloads plain-text job logs safely by handling GitHub's 302 redirect
  /// without leaking Authorization headers to Azure Blob Storage.
  Future<String> downloadJobLog(String owner, String repo, int jobId) async {
    final client = http.Client();
    try {
      final req = http.Request(
        'GET',
        Uri.parse('$_baseUrl/repos/$owner/$repo/actions/jobs/$jobId/logs'),
      );
      req.headers.addAll(_headers);
      req.followRedirects = false;

      final streamed = await client.send(req);
      if (streamed.statusCode == 301 ||
          streamed.statusCode == 302 ||
          streamed.statusCode == 307 ||
          streamed.statusCode == 308) {
        final location = streamed.headers['location'];
        if (location != null && location.isNotEmpty) {
          final logRes = await _get(Uri.parse(location));
          if (logRes.statusCode >= 200 && logRes.statusCode < 300) {
            return utf8.decode(logRes.bodyBytes, allowMalformed: true);
          }
        }
      }
      final direct = await http.Response.fromStream(streamed);
      if (direct.statusCode >= 200 && direct.statusCode < 300) {
        return utf8.decode(direct.bodyBytes, allowMalformed: true);
      }
      return '';
    } finally {
      client.close();
    }
  }

  Future<void> rerunFailedJobs(String owner, String repo, int runId) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/rerun-failed-jobs'),
      headers: _headers,
    );
    _ensureOk(res);
  }

  Future<void> cancelWorkflowRun(String owner, String repo, int runId) async {
    final res = await _post(
      Uri.parse('$_baseUrl/repos/$owner/$repo/actions/runs/$runId/cancel'),
      headers: _headers,
    );
    _ensureOk(res);
  }

  Future<ReleaseInfo?> getLatestRelease(String owner, String repo) async {
    final res = await _get(
      Uri.parse('$_baseUrl/repos/$owner/$repo/releases/latest'),
      headers: _headers,
    );
    if (res.statusCode == 404) return null;
    _ensureOk(res);
    return ReleaseInfo.fromJson(_decodeBody(res) as Map<String, dynamic>);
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
