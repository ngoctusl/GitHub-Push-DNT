import 'dart:typed_data';

class GitHubUser {
  final String login;
  final String name;
  final String avatarUrl;

  const GitHubUser({
    required this.login,
    required this.name,
    required this.avatarUrl,
  });

  factory GitHubUser.fromJson(Map<String, dynamic> json) {
    return GitHubUser(
      login: (json['login'] ?? '').toString(),
      name: (json['name'] ?? json['login'] ?? '').toString(),
      avatarUrl: (json['avatar_url'] ?? '').toString(),
    );
  }
}

class GitHubRepo {
  final int id;
  final String name;
  final String fullName;
  final String owner;
  final String description;
  final String defaultBranch;
  final bool isPrivate;
  final DateTime? pushedAt;

  const GitHubRepo({
    required this.id,
    required this.name,
    required this.fullName,
    required this.owner,
    required this.description,
    required this.defaultBranch,
    required this.isPrivate,
    this.pushedAt,
  });

  factory GitHubRepo.fromJson(Map<String, dynamic> json) {
    final ownerMap = json['owner'] is Map<String, dynamic>
        ? json['owner'] as Map<String, dynamic>
        : <String, dynamic>{};
    return GitHubRepo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      fullName: (json['full_name'] ?? '').toString(),
      owner: (ownerMap['login'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      defaultBranch: (json['default_branch'] ?? 'main').toString(),
      isPrivate: json['private'] == true,
      pushedAt: json['pushed_at'] != null
          ? DateTime.tryParse(json['pushed_at'].toString())
          : null,
    );
  }
}

class RepoTreeEntry {
  final String path;
  final String type; // 'blob' or 'tree'
  final String sha;
  final int size;

  const RepoTreeEntry({
    required this.path,
    required this.type,
    required this.sha,
    required this.size,
  });

  factory RepoTreeEntry.fromJson(Map<String, dynamic> json) {
    return RepoTreeEntry(
      path: (json['path'] ?? '').toString(),
      type: (json['type'] ?? 'blob').toString(),
      sha: (json['sha'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
    );
  }
}

enum FileChangeStatus {
  added,
  modified,
  deleted,
  unchanged,
}

class StagedFile {
  final String repoPath;
  final Uint8List? bytes;
  final int size;
  final FileChangeStatus status;
  bool selected;

  StagedFile({
    required this.repoPath,
    required this.bytes,
    required this.size,
    required this.status,
    this.selected = true,
  });
}

class WorkflowRunInfo {
  final int id;
  final String repoFullName;
  final String name;
  final String headBranch;
  final String headSha;
  final String commitMessage;
  final String status; // queued, in_progress, completed
  final String conclusion; // success, failure, cancelled, timed_out, ''
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final int runNumber;

  const WorkflowRunInfo({
    required this.id,
    required this.repoFullName,
    required this.name,
    required this.headBranch,
    required this.headSha,
    required this.commitMessage,
    required this.status,
    required this.conclusion,
    required this.createdAt,
    required this.updatedAt,
    required this.runNumber,
  });

  bool get isCompleted => status == 'completed';
  bool get isSuccess => isCompleted && conclusion == 'success';
  bool get isCancelled => isCompleted && conclusion == 'cancelled';
  bool get isFailure =>
      isCompleted &&
      (conclusion == 'failure' ||
          conclusion == 'timed_out' ||
          conclusion == 'action_required');
  bool get isRunning => !isCompleted;

  String get shortSha => headSha.length >= 7 ? headSha.substring(0, 7) : headSha;

  WorkflowRunInfo copyWithStatus(String newStatus, String newConclusion) {
    return WorkflowRunInfo(
      id: id,
      repoFullName: repoFullName,
      name: name,
      headBranch: headBranch,
      headSha: headSha,
      commitMessage: commitMessage,
      status: newStatus,
      conclusion: newConclusion,
      createdAt: createdAt,
      updatedAt: DateTime.now(),
      runNumber: runNumber,
    );
  }

  factory WorkflowRunInfo.fromJson(Map<String, dynamic> json, String repoFullName) {
    final headCommit = json['head_commit'] is Map<String, dynamic>
        ? json['head_commit'] as Map<String, dynamic>
        : <String, dynamic>{};
    return WorkflowRunInfo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      repoFullName: repoFullName,
      name: (json['name'] ?? json['display_title'] ?? 'Workflow').toString(),
      headBranch: (json['head_branch'] ?? 'main').toString(),
      headSha: (json['head_sha'] ?? '').toString(),
      commitMessage: (headCommit['message'] ?? json['display_title'] ?? '').toString(),
      status: (json['status'] ?? '').toString(),
      conclusion: (json['conclusion'] ?? '').toString(),
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
      runNumber: (json['run_number'] as num?)?.toInt() ?? 0,
    );
  }
}

class WorkflowJobInfo {
  final int id;
  final String name;
  final String status;
  final String conclusion;
  final List<String> failedSteps;

  const WorkflowJobInfo({
    required this.id,
    required this.name,
    required this.status,
    required this.conclusion,
    required this.failedSteps,
  });

  bool get isFailure =>
      conclusion == 'failure' ||
      conclusion == 'cancelled' ||
      conclusion == 'timed_out';

  factory WorkflowJobInfo.fromJson(Map<String, dynamic> json) {
    final stepsRaw = json['steps'];
    final failed = <String>[];
    if (stepsRaw is List) {
      for (final s in stepsRaw) {
        if (s is Map<String, dynamic>) {
          final conc = (s['conclusion'] ?? '').toString();
          if (conc == 'failure' || conc == 'cancelled' || conc == 'timed_out') {
            failed.add((s['name'] ?? 'Step').toString());
          }
        }
      }
    }
    return WorkflowJobInfo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? 'Job').toString(),
      status: (json['status'] ?? '').toString(),
      conclusion: (json['conclusion'] ?? '').toString(),
      failedSteps: failed,
    );
  }
}

class ReleaseAssetInfo {
  final String name;
  final String downloadUrl;
  final int size;
  final String? digestSha256;

  const ReleaseAssetInfo({
    required this.name,
    required this.downloadUrl,
    required this.size,
    this.digestSha256,
  });

  static String? parseSha256Digest(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    final m = RegExp(r'(?:sha256:)?([0-9a-fA-F]{64})').firstMatch(s);
    return m?.group(1)?.toLowerCase();
  }

  factory ReleaseAssetInfo.fromJson(Map<String, dynamic> json) {
    return ReleaseAssetInfo(
      name: (json['name'] ?? '').toString(),
      downloadUrl: (json['browser_download_url'] ?? '').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      digestSha256: parseSha256Digest(json['digest']),
    );
  }
}

class ReleaseInfo {
  final int id;
  final String tagName;
  final String name;
  final String body;
  final DateTime? publishedAt;
  final List<ReleaseAssetInfo> assets;
  final bool isDraft;

  const ReleaseInfo({
    this.id = 0,
    required this.tagName,
    required this.name,
    required this.body,
    required this.publishedAt,
    required this.assets,
    this.isDraft = false,
  });

  ReleaseAssetInfo? get apkAsset {
    final apks = assets.where((a) => a.name.toLowerCase().endsWith('.apk')).toList();
    if (apks.isEmpty) return null;
    for (final a in apks) {
      final n = a.name.toLowerCase();
      if (n.contains('arm64') || n.contains('universal')) return a;
    }
    return apks.first;
  }

  ReleaseAssetInfo? get primaryDownloadAsset {
    final apk = apkAsset;
    if (apk != null) return apk;
    return assets.isNotEmpty ? assets.first : null;
  }

  factory ReleaseInfo.fromJson(Map<String, dynamic> json) {
    final list = <ReleaseAssetInfo>[];
    if (json['assets'] is List) {
      for (final item in json['assets'] as List) {
        if (item is Map<String, dynamic>) {
          list.add(ReleaseAssetInfo.fromJson(item));
        }
      }
    }
    return ReleaseInfo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      tagName: (json['tag_name'] ?? '').toString(),
      name: (json['name'] ?? json['tag_name'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      publishedAt: json['published_at'] != null
          ? DateTime.tryParse(json['published_at'].toString())
          : (json['created_at'] != null
              ? DateTime.tryParse(json['created_at'].toString())
              : null),
      assets: list,
      isDraft: json['draft'] == true,
    );
  }
}

class FailedRunReport {
  final WorkflowRunInfo run;
  final List<WorkflowJobInfo> failedJobs;
  final String aiReadyPrompt;
  final String rawErrorExcerpt;

  const FailedRunReport({
    required this.run,
    required this.failedJobs,
    required this.aiReadyPrompt,
    required this.rawErrorExcerpt,
  });
}
