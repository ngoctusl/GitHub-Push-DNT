import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../core/app_version.dart';
import '../core/models.dart';
import '../services/build_monitor_manager.dart';
import '../services/github_api_service.dart';
import '../services/storage_service.dart';
import '../services/zip_auto_watcher_service.dart';

Future<Map<String, Uint8List>> _decodePushZipInIsolate(
  Uint8List zipBytes,
  bool ignoreJunk,
) {
  return Isolate.run<Map<String, Uint8List>>(() {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    final out = <String, Uint8List>{};
    for (final item in archive) {
      if (!item.isFile) continue;
      var norm = item.name.replaceAll('\\', '/').trim();
      while (norm.startsWith('/')) {
        norm = norm.substring(1);
      }
      if (norm.isEmpty) continue;
      if (ignoreJunk) {
        final l = norm.toLowerCase();
        if (l.startsWith('__macosx/') ||
            l.endsWith('/.ds_store') ||
            l == '.ds_store' ||
            l.endsWith('/thumbs.db') ||
            l == 'thumbs.db' ||
            l.contains('/.git/') ||
            l.startsWith('.git/')) {
          continue;
        }
      }
      final content = item.content;
      if (content is List<int>) {
        out[norm] = Uint8List.fromList(content);
      }
    }
    return out;
  });
}

class PushScreen extends StatefulWidget {
  final GitHubApiService api;
  final StorageService storage;
  final BuildMonitorManager monitor;
  final ZipAutoWatcherService zipWatcher;
  final List<GitHubRepo> repos;
  final GitHubRepo? selectedRepo;
  final String selectedBranch;
  final List<String> branches;
  final bool loadingRepos;
  final ValueChanged<GitHubRepo> onRepoSelected;
  final ValueChanged<String> onBranchSelected;
  final Future<void> Function() onRefreshRepos;
  final VoidCallback onSwitchToBuilds;

  const PushScreen({
    super.key,
    required this.api,
    required this.storage,
    required this.monitor,
    required this.zipWatcher,
    required this.repos,
    required this.selectedRepo,
    required this.selectedBranch,
    required this.branches,
    required this.loadingRepos,
    required this.onRepoSelected,
    required this.onBranchSelected,
    required this.onRefreshRepos,
    required this.onSwitchToBuilds,
  });

  @override
  State<PushScreen> createState() => _PushScreenState();
}

class _PushScreenState extends State<PushScreen> {
  final TextEditingController _commitController = TextEditingController();
  final TextEditingController _targetFolderController = TextEditingController();

  List<StagedFile> _stagedFiles = <StagedFile>[];
  String _sourceLabel = '';
  bool _stripTopFolder = true;
  bool _ignoreJunkFiles = true;
  bool _syncDeleteMissing = false;
  bool _isAnalyzing = false;
  bool _isPushing = false;
  int _pushDone = 0;
  int _pushTotal = 0;
  String _pushStageText = '';
  String? _lastZipPath;
  String? _lastZipName;
  String? _zipCheckLevel; // 'ok', 'warning', 'danger'
  String? _zipCheckMessage;

  @override
  void dispose() {
    _commitController.dispose();
    _targetFolderController.dispose();
    super.dispose();
  }

  static bool _isJunkPath(String posixPath) {
    final lower = posixPath.toLowerCase();
    final parts = lower.split('/');
    for (final seg in parts) {
      if (seg == '__pycache__' ||
          seg == '.git' ||
          seg == '.dart_tool' ||
          seg == 'build' ||
          seg == '.idea' ||
          seg == '.vscode' ||
          seg == '__macosx' ||
          seg == '.ds_store' ||
          seg == 'thumbs.db') {
        return true;
      }
    }
    if (lower.endsWith('.pyc') || lower.endsWith('.pyo')) return true;
    return false;
  }

  String _normalizePosix(String raw) {
    var s = raw.replaceAll('\\', '/').trim();
    while (s.startsWith('/')) {
      s = s.substring(1);
    }
    while (s.startsWith('./')) {
      s = s.substring(2);
    }
    return s;
  }

  Future<void> _pickZipFile() async {
    if (widget.selectedRepo == null) {
      _showSnack('Hãy chọn 1 Repository trước (hoặc bấm Tạo dự án mới).');
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['zip'],
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.first;
    if (picked.path == null) {
      _showSnack('Không đọc được đường dẫn file ZIP.');
      return;
    }
    _lastZipPath = picked.path;
    _lastZipName = picked.name;
    await _analyzeZipArchive(picked.path!, picked.name);
  }

  Future<void> _analyzeZipArchive(String zipPath, String zipName) async {
    final repo = widget.selectedRepo;
    if (repo == null) return;

    setState(() {
      _isAnalyzing = true;
      _sourceLabel = 'Gói ZIP: $zipName';
      _zipCheckLevel = null;
      _zipCheckMessage = null;
    });

    try {
      final zipBytes = await File(zipPath).readAsBytes();
      final ignoreJunk = _ignoreJunkFiles;
      final rawEntries = await _decodePushZipInIsolate(zipBytes, ignoreJunk);

      if (rawEntries.isEmpty) {
        setState(() {
          _stagedFiles = <StagedFile>[];
          _isAnalyzing = false;
        });
        _showSnack('File ZIP không chứa tệp hợp lệ nào.');
        return;
      }

      String? commonRoot;
      if (_stripTopFolder) {
        final roots = <String>{};
        bool allNested = true;
        for (final key in rawEntries.keys) {
          final slashIdx = key.indexOf('/');
          if (slashIdx <= 0) {
            allNested = false;
            break;
          }
          roots.add(key.substring(0, slashIdx));
        }
        if (allNested && roots.length == 1) {
          commonRoot = '${roots.first}/';
        }
      }

      final mappedLocal = <String, Uint8List>{};
      for (final entry in rawEntries.entries) {
        var targetPath = entry.key;
        if (commonRoot != null && targetPath.startsWith(commonRoot)) {
          targetPath = targetPath.substring(commonRoot.length);
        }
        if (targetPath.isEmpty) continue;
        mappedLocal[targetPath] = entry.value;
      }

      final remoteSnapshot = await widget.api.getBranchTree(
        repo.owner,
        repo.name,
        widget.selectedBranch,
      );
      final remoteShas = <String, String>{};
      for (final e in remoteSnapshot.entries) {
        if (e.type == 'blob') {
          remoteShas[e.path] = e.sha;
        }
      }

      final staged = <StagedFile>[];
      for (final entry in mappedLocal.entries) {
        final localSha = GitHubApiService.computeGitBlobSha(entry.value);
        final remoteSha = remoteShas[entry.key];
        FileChangeStatus status;
        bool selected = true;
        if (remoteSha == null) {
          status = FileChangeStatus.added;
        } else if (remoteSha != localSha) {
          status = FileChangeStatus.modified;
        } else {
          status = FileChangeStatus.unchanged;
          selected = false;
        }
        staged.add(
          StagedFile(
            repoPath: entry.key,
            bytes: entry.value,
            size: entry.value.length,
            status: status,
            selected: selected,
          ),
        );
      }

      if (_syncDeleteMissing) {
        for (final remotePath in remoteShas.keys) {
          if (!mappedLocal.containsKey(remotePath)) {
            staged.add(
              StagedFile(
                repoPath: remotePath,
                bytes: null,
                size: 0,
                status: FileChangeStatus.deleted,
                selected: true,
              ),
            );
          }
        }
      }

      staged.sort((a, b) {
        if (a.status != b.status) {
          return a.status.index.compareTo(b.status.index);
        }
        return a.repoPath.compareTo(b.repoPath);
      });

      // Verify ZIP project identity & version against target GitHub repo
      String? checkLevel;
      String? checkMsg;
      String? detectedVer;
      try {
        String? localName;
        String? localVer;
        if (mappedLocal.containsKey('pubspec.yaml')) {
          final txt = utf8.decode(mappedLocal['pubspec.yaml']!, allowMalformed: true);
          localName = RegExp(r'^name:\s*([a-zA-Z0-9_.\-]+)', multiLine: true).firstMatch(txt)?.group(1)?.trim();
          localVer = RegExp(r'^version:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?(?:\+[0-9]+)?)', multiLine: true).firstMatch(txt)?.group(1)?.trim();
        } else if (mappedLocal.containsKey('app/build.gradle.kts') || mappedLocal.containsKey('app/build.gradle')) {
          final gKey = mappedLocal.containsKey('app/build.gradle.kts') ? 'app/build.gradle.kts' : 'app/build.gradle';
          final txt = utf8.decode(mappedLocal[gKey]!, allowMalformed: true);
          localVer = RegExp(r'versionName\s*=?\s*[\x22\x27]([0-9]+\.[0-9]+(?:\.[0-9]+)?)[\x22\x27]').firstMatch(txt)?.group(1)?.trim();
        } else if (mappedLocal.containsKey('manifest.json')) {
          final txt = utf8.decode(mappedLocal['manifest.json']!, allowMalformed: true);
          localName = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(txt)?.group(1)?.trim();
          localVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(txt)?.group(1)?.trim();
        } else if (mappedLocal.containsKey('package.json')) {
          final txt = utf8.decode(mappedLocal['package.json']!, allowMalformed: true);
          localName = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(txt)?.group(1)?.trim();
          localVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(txt)?.group(1)?.trim();
        }

        String? remoteName;
        String? remoteVer;
        if (remoteShas.containsKey('pubspec.yaml')) {
          final rTxt = await widget.api.getFileTextContent(repo.owner, repo.name, widget.selectedBranch, 'pubspec.yaml');
          remoteName = RegExp(r'^name:\s*([a-zA-Z0-9_.\-]+)', multiLine: true).firstMatch(rTxt)?.group(1)?.trim();
          remoteVer = RegExp(r'^version:\s*([0-9]+\.[0-9]+(?:\.[0-9]+)?(?:\+[0-9]+)?)', multiLine: true).firstMatch(rTxt)?.group(1)?.trim();
        } else if (remoteShas.containsKey('app/build.gradle.kts') || remoteShas.containsKey('app/build.gradle')) {
          final gKey = remoteShas.containsKey('app/build.gradle.kts') ? 'app/build.gradle.kts' : 'app/build.gradle';
          final rTxt = await widget.api.getFileTextContent(repo.owner, repo.name, widget.selectedBranch, gKey);
          remoteVer = RegExp(r'versionName\s*=?\s*[\x22\x27]([0-9]+\.[0-9]+(?:\.[0-9]+)?)[\x22\x27]').firstMatch(rTxt)?.group(1)?.trim();
        } else if (remoteShas.containsKey('manifest.json')) {
          final rTxt = await widget.api.getFileTextContent(repo.owner, repo.name, widget.selectedBranch, 'manifest.json');
          remoteName = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(rTxt)?.group(1)?.trim();
          remoteVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(rTxt)?.group(1)?.trim();
        } else if (remoteShas.containsKey('package.json')) {
          final rTxt = await widget.api.getFileTextContent(repo.owner, repo.name, widget.selectedBranch, 'package.json');
          remoteName = RegExp(r'"name"\s*:\s*"([^"]+)"').firstMatch(rTxt)?.group(1)?.trim();
          remoteVer = RegExp(r'"version"\s*:\s*"([0-9]+\.[0-9]+(?:\.[0-9]+)?)"').firstMatch(rTxt)?.group(1)?.trim();
        }

        detectedVer = localVer;
        final nameMismatch = localName != null &&
            remoteName != null &&
            ZipAutoWatcherService.normalizeSlug(localName) != ZipAutoWatcherService.normalizeSlug(remoteName);

        if (nameMismatch) {
          checkLevel = 'danger';
          checkMsg = 'CẢNH BÁO NHẦM DỰ ÁN: Trong ZIP là "$localName" nhưng Repo đang chọn là "$remoteName" (${repo.name})!';
        } else if (localVer != null && remoteVer != null) {
          final cmp = AppVersion.compareVersions(localVer, remoteVer);
          if (cmp > 0) {
            checkLevel = 'ok';
            checkMsg = 'Đúng dự án & đúng bản cập nhật mới: v$remoteVer -> v$localVer';
          } else if (cmp == 0) {
            checkLevel = 'warning';
            checkMsg = 'Cảnh báo: Bản ZIP (v$localVer) trùng phiên bản hiện tại trên GitHub (v$remoteVer).';
          } else {
            checkLevel = 'danger';
            checkMsg = 'CẢNH BÁO BẢN CŨ: Bản ZIP (v$localVer) THẤP HƠN bản đang có trên GitHub (v$remoteVer)!';
          }
        } else if (localVer != null) {
          checkLevel = 'ok';
          checkMsg = 'Phát hiện phiên bản v$localVer trong ZIP.';
        }
      } catch (_) {}

      final baseName = p.basenameWithoutExtension(zipName);
      if (_commitController.text.trim().isEmpty) {
        final verTag = (detectedVer != null && detectedVer.isNotEmpty) ? 'v$detectedVer ' : '';
        _commitController.text = verTag.isNotEmpty ? '$verTag($baseName)' : baseName;
      }

      setState(() {
        _stagedFiles = staged;
        _zipCheckLevel = checkLevel;
        _zipCheckMessage = checkMsg;
        _isAnalyzing = false;
      });
    } catch (e) {
      setState(() => _isAnalyzing = false);
      _showSnack('Lỗi đọc file ZIP: $e');
    }
  }

  Future<void> _pickIndividualFiles() async {
    if (widget.selectedRepo == null) {
      _showSnack('Hãy chọn 1 Repository trước.');
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;

    final repo = widget.selectedRepo!;
    setState(() {
      _isAnalyzing = true;
      _lastZipPath = null;
      _lastZipName = null;
      _sourceLabel = 'Chọn ${result.files.length} tệp lẻ';
      _zipCheckLevel = null;
      _zipCheckMessage = null;
    });

    try {
      final remoteSnapshot = await widget.api.getBranchTree(
        repo.owner,
        repo.name,
        widget.selectedBranch,
      );
      final remoteShas = <String, String>{};
      for (final e in remoteSnapshot.entries) {
        if (e.type == 'blob') {
          remoteShas[e.path] = e.sha;
        }
      }

      final prefix = _normalizePosix(_targetFolderController.text);
      final staged = <StagedFile>[];

      for (final file in result.files) {
        if (file.path == null) continue;
        final bytes = await File(file.path!).readAsBytes();
        final repoPath = prefix.isEmpty ? file.name : '$prefix/${file.name}';
        final localSha = GitHubApiService.computeGitBlobSha(bytes);
        final remoteSha = remoteShas[repoPath];
        final status = remoteSha == null
            ? FileChangeStatus.added
            : (remoteSha != localSha
                ? FileChangeStatus.modified
                : FileChangeStatus.unchanged);
        staged.add(
          StagedFile(
            repoPath: repoPath,
            bytes: bytes,
            size: bytes.length,
            status: status,
            selected: status != FileChangeStatus.unchanged,
          ),
        );
      }

      if (_commitController.text.trim().isEmpty) {
        final names = staged.map((f) => p.basename(f.repoPath)).take(2).join(', ');
        _commitController.text = staged.length == 1
            ? 'Cập nhật $names'
            : 'Cập nhật ${staged.length} tệp ($names...)';
      }

      setState(() {
        _stagedFiles = staged;
        _isAnalyzing = false;
      });
    } catch (e) {
      setState(() => _isAnalyzing = false);
      _showSnack('Lỗi đọc tệp: $e');
    }
  }

  Future<void> _executePush() async {
    final repo = widget.selectedRepo;
    if (repo == null) return;
    final activeChanges = _stagedFiles
        .where((f) => f.selected && f.status != FileChangeStatus.unchanged)
        .toList();
    if (activeChanges.isEmpty) {
      _showSnack('Không có tệp nào thay đổi để đẩy lên.');
      return;
    }

    if ((_zipCheckLevel == 'danger' || _zipCheckLevel == 'warning') && _zipCheckMessage != null) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            _zipCheckLevel == 'danger' ? 'Cảnh báo nhầm bản / dự án!' : 'Xác nhận phiên bản ZIP',
          ),
          content: Text('$_zipCheckMessage\n\nBạn có chắc vẫn muốn đẩy gói ZIP này lên ${repo.name} không?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy bỏ')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Vẫn đẩy lên'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    // Remind user if this repo currently has an active running build
    final runningBuilds = widget.monitor.runsForRepo(repo.fullName).where((r) => r.isRunning).toList();
    if (runningBuilds.isNotEmpty) {
      final activeRun = runningBuilds.first;
      final est = widget.monitor.estimateBuildProgress(repo.fullName, activeRun);
      final cancelMax = widget.zipWatcher.cancelOldBuildMaxPercent;
      final cancelNote = (cancelMax > 0 && est.percent < cancelMax)
          ? 'Bản cũ đang dưới $cancelMax% nên sẽ tự hủy để chạy bản mới.'
          : 'GitHub sẽ tạo bản build mới từ đầu (bản cũ vẫn chạy song song).';
      final proceedRunning = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Dự án đang có build chạy'),
          content: Text(
            '${repo.name} đang chạy build #${activeRun.runNumber} (${est.percent}% • ${est.remainingLabel}).\n\n$cancelNote\n\nBạn vẫn muốn đẩy bản cập nhật ngay bây giờ?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Đợi build xong')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Vẫn đẩy lên'),
            ),
          ],
        ),
      );
      if (proceedRunning != true) return;
    }

    setState(() {
      _isPushing = true;
      _pushDone = 0;
      _pushTotal = activeChanges.length;
      _pushStageText = 'Đang chuẩn bị đẩy lên GitHub...';
    });

    try {
      final cancelMaxPush = widget.zipWatcher.cancelOldBuildMaxPercent;
      if (cancelMaxPush > 0) {
        await widget.monitor.cancelEarlyRunningBuilds(repo.fullName, maxPercent: cancelMaxPush);
      }
      final newSha = await widget.api.atomicPushFiles(
        owner: repo.owner,
        repo: repo.name,
        branch: widget.selectedBranch,
        files: activeChanges,
        commitMessage: _commitController.text.trim().isEmpty
            ? 'Cập nhật từ GitHub Push - DNT'
            : _commitController.text.trim(),
        onProgress: (done, total, stage) {
          if (mounted) {
            setState(() {
              _pushDone = done;
              _pushTotal = total;
              _pushStageText = stage;
            });
          }
        },
      );

      // Auto-assign ZIP watch rule from the first ZIP pushed for this repo
      String? autoRuleKw;
      if (_lastZipName != null && _lastZipName!.trim().isNotEmpty) {
        autoRuleKw = await widget.zipWatcher.autoAssignRepoRuleIfMissing(
          zipName: _lastZipName,
          repoFullName: repo.fullName,
          fallbackRepoName: repo.name,
        );
      }

      // Post-push ZIP cleanup (delete pushed ZIP / delete older ZIP versions)
      String? cleanupNote;
      if (_lastZipPath != null || _lastZipName != null) {
        cleanupNote = await widget.zipWatcher.handlePostPushZipCleanup(
          zipPath: _lastZipPath,
          zipName: _lastZipName,
          projectName: repo.name,
        );
      }

      await widget.monitor.trackFreshPush(
        repo.fullName,
        pushedFilesCount: activeChanges.length,
      );

      if (!mounted) return;
      final shortSha = newSha.length >= 7 ? newSha.substring(0, 7) : newSha;
      setState(() {
        _isPushing = false;
        _stagedFiles = <StagedFile>[];
        _commitController.clear();
        _sourceLabel = '';
        _lastZipPath = null;
        _lastZipName = null;
        _zipCheckLevel = null;
        _zipCheckMessage = null;
      });

      final ruleNote = autoRuleKw != null ? ' • Đã tự gán quy tắc "$autoRuleKw"' : '';
      final extra = '${cleanupNote != null ? ' • $cleanupNote' : ''}$ruleNote';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Đẩy thành công (${activeChanges.length} tệp • $shortSha$extra)! Đang theo dõi Release...',
          ),
          backgroundColor: const Color(0xFF15803D),
          action: SnackBarAction(
            label: 'Xem Build',
            textColor: Colors.white,
            onPressed: widget.onSwitchToBuilds,
          ),
          duration: const Duration(seconds: 5),
        ),
      );
      widget.onSwitchToBuilds();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isPushing = false);
      _showSnack('Đẩy thất bại: $e', isError: true);
    }
  }

  Future<void> _showCreateRepoDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    bool isPrivate = false;

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Tạo dự án (Repository) mới'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Tên dự án (Repository)',
                  hintText: 'VD: GitHub-Push-DNT',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtrl,
                decoration: const InputDecoration(
                  labelText: 'Mô tả (tùy chọn)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Kho riêng tư (Private)'),
                value: isPrivate,
                onChanged: (v) => setDialogState(() => isPrivate = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Hủy'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Tạo ngay'),
            ),
          ],
        ),
      ),
    );

    if (created != true || nameCtrl.text.trim().isEmpty) return;

    try {
      final newRepo = await widget.api.createRepo(
        name: nameCtrl.text.trim(),
        description: descCtrl.text.trim(),
        isPrivate: isPrivate,
      );
      await widget.monitor.watchRepo(newRepo.fullName, triggerImmediate: false);
      widget.monitor.markRepoEmptyIfUnloaded(newRepo.fullName);
      await widget.onRefreshRepos();
      widget.onRepoSelected(newRepo);
      _showSnack('Đã tạo dự án mới: ${newRepo.fullName}');
    } catch (e) {
      _showSnack('Không thể tạo repo: $e', isError: true);
    }
  }

  Future<void> _showRepoPickerSheet() async {
    String query = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final filtered = widget.repos.where((r) {
            if (query.isEmpty) return true;
            return r.fullName.toLowerCase().contains(query.toLowerCase());
          }).toList();

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.75,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Chọn Repository',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _showCreateRepoDialog();
                        },
                        icon: const Icon(Icons.add),
                        label: const Text('Tạo mới'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Tìm tên repo...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => setSheetState(() => query = v),
                  ),
                ),
                Expanded(
                  child: ListView.separated(
                    controller: scrollCtrl,
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, i) {
                      final r = filtered[i];
                      final isSelected = widget.selectedRepo?.fullName == r.fullName;
                      return ListTile(
                        leading: Icon(
                          r.isPrivate ? Icons.lock_outline : Icons.book_outlined,
                          color: isSelected ? Theme.of(context).colorScheme.primary : null,
                        ),
                        title: Text(
                          r.name,
                          style: TextStyle(
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                          ),
                        ),
                        subtitle: Text('${r.owner} • Nhánh: ${r.defaultBranch}'),
                        trailing: isSelected
                            ? Icon(Icons.check_circle, color: Theme.of(context).colorScheme.primary)
                            : null,
                        onTap: () {
                          widget.onRepoSelected(r);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? const Color(0xFFB91C1C) : null,
      ),
    );
  }

  Widget _buildStatusBadge(FileChangeStatus status) {
    switch (status) {
      case FileChangeStatus.added:
        return _chip('+', const Color(0xFF15803D));
      case FileChangeStatus.modified:
        return _chip('~', const Color(0xFFD97706));
      case FileChangeStatus.deleted:
        return _chip('-', const Color(0xFFDC2626));
      case FileChangeStatus.unchanged:
        return _chip('=', Colors.grey);
    }
  }

  Widget _chip(String label, Color color) {
    return Container(
      width: 24,
      height: 24,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withAlpha(32),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withAlpha(120)),
      ),
      child: Text(
        label,
        style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 13),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final addedCount = _stagedFiles.where((f) => f.status == FileChangeStatus.added).length;
    final modCount = _stagedFiles.where((f) => f.status == FileChangeStatus.modified).length;
    final delCount = _stagedFiles.where((f) => f.status == FileChangeStatus.deleted).length;
    final unchCount = _stagedFiles.where((f) => f.status == FileChangeStatus.unchanged).length;
    final selectedToPush = _stagedFiles
        .where((f) => f.selected && f.status != FileChangeStatus.unchanged)
        .length;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // Repo & Branch selector card with direct "+ Tạo dự án mới" button
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.folder_special_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Kho lưu trữ đích',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _showCreateRepoDialog,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Tạo dự án mới'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Làm mới danh sách repo',
                      onPressed: widget.loadingRepos ? null : widget.onRefreshRepos,
                      icon: widget.loadingRepos
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: widget.repos.isEmpty ? _showCreateRepoDialog : _showRepoPickerSheet,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                      border: Border.all(color: Theme.of(context).dividerColor),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.selectedRepo?.fullName ?? 'Chạm để chọn Repository...',
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const Icon(Icons.keyboard_arrow_down),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Icon(Icons.account_tree_outlined, size: 18),
                    const SizedBox(width: 8),
                    const Text('Nhánh:', style: TextStyle(fontWeight: FontWeight.w500)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: widget.branches.contains(widget.selectedBranch)
                            ? widget.selectedBranch
                            : (widget.branches.isNotEmpty ? widget.branches.first : null),
                        isDense: true,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        ),
                        items: (widget.branches.isEmpty ? [widget.selectedBranch] : widget.branches)
                            .toSet()
                            .map((b) => DropdownMenuItem(value: b, child: Text(b)))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) widget.onBranchSelected(v);
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Source picker buttons (ZIP vs Individual Files)
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: (_isAnalyzing || _isPushing) ? null : _pickZipFile,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: const Icon(Icons.folder_zip_outlined),
                label: const Text('Đẩy gói ZIP'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: (_isAnalyzing || _isPushing) ? null : _pickIndividualFiles,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                icon: const Icon(Icons.upload_file_outlined),
                label: const Text('Chọn file lẻ'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // Quick scan Download folder button
        AnimatedBuilder(
          animation: widget.zipWatcher,
          builder: (context, _) {
            return SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: widget.zipWatcher.isScanning
                    ? null
                    : () async {
                        await widget.zipWatcher.scanNow(manual: true);
                        if (mounted && widget.zipWatcher.lastScanStatus != null) {
                          _showSnack(widget.zipWatcher.lastScanStatus!);
                        }
                      },
                icon: widget.zipWatcher.isScanning
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.radar),
                label: Text(
                  widget.zipWatcher.enabled
                      ? 'Quét ZIP mới ngay (Tự canh: ${widget.zipWatcher.mode == "auto" ? "Tự đẩy" : "Hỏi trước"})'
                      : 'Quét thư mục Download tìm ZIP mới',
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 6),

        // Optional target subfolder, ZIP sync & cleanup toggles
        AnimatedBuilder(
          animation: widget.zipWatcher,
          builder: (context, _) {
            return Card(
              child: Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                  leading: Icon(Icons.tune_rounded, size: 20, color: Theme.of(context).colorScheme.primary),
                  title: const Text(
                    'Tùy chọn đồng bộ & dọn ZIP',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
              children: [
                SwitchListTile(
                  dense: true,
                  title: const Text('Tự bỏ thư mục gốc trùng lặp trong ZIP'),
                  subtitle: const Text('Khuyên bật để giải nén đúng vào gốc Repo'),
                  value: _stripTopFolder,
                  onChanged: (v) {
                    setState(() => _stripTopFolder = v);
                    if (_lastZipPath != null && _lastZipName != null) {
                      _analyzeZipArchive(_lastZipPath!, _lastZipName!);
                    }
                  },
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Tự lọc file rác (__pycache__, build/, .DS_Store)'),
                  value: _ignoreJunkFiles,
                  onChanged: (v) {
                    setState(() => _ignoreJunkFiles = v);
                    if (_lastZipPath != null && _lastZipName != null) {
                      _analyzeZipArchive(_lastZipPath!, _lastZipName!);
                    }
                  },
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Xóa file trên GitHub không có trong ZIP'),
                  subtitle: const Text('Đồng bộ sạch 100% giống GitHub Desktop'),
                  value: _syncDeleteMissing,
                  onChanged: (v) {
                    setState(() => _syncDeleteMissing = v);
                    if (_lastZipPath != null && _lastZipName != null) {
                      _analyzeZipArchive(_lastZipPath!, _lastZipName!);
                    }
                  },
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Xóa file ZIP trên máy sau khi đẩy xong'),
                  subtitle: const Text('Giải phóng bộ nhớ ngay sau khi giải nén & đẩy thành công'),
                  value: widget.zipWatcher.deleteZipAfterPush,
                  onChanged: (v) => widget.zipWatcher.setDeleteZipAfterPush(v),
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Chỉ giữ bản ZIP mới nhất, xóa bản cũ hơn'),
                  subtitle: const Text('Tự dọn các bản ZIP phiên bản cũ của cùng dự án'),
                  value: widget.zipWatcher.keepLatestZipOnly,
                  onChanged: (v) => widget.zipWatcher.setKeepLatestZipOnly(v),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                  child: TextField(
                    controller: _targetFolderController,
                    decoration: const InputDecoration(
                      labelText: 'Thư mục đích khi chọn file lẻ (để trống = gốc repo)',
                      hintText: 'VD: lib/screens hoặc .github/workflows',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
              ),
            );
          },
        ),

        if (_isAnalyzing) ...[
          const SizedBox(height: 20),
          const Center(
            child: Column(
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 10),
                Text('Đang giải nén & so sánh SHA với GitHub...'),
              ],
            ),
          ),
        ],

        if (_stagedFiles.isNotEmpty && !_isAnalyzing) ...[
          const SizedBox(height: 10),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: Theme.of(context).dividerColor),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _sourceLabel,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ),
                      TextButton(
                        onPressed: _isPushing
                            ? null
                            : () => setState(() {
                                  _stagedFiles = <StagedFile>[];
                                  _sourceLabel = '';
                                  _zipCheckLevel = null;
                                  _zipCheckMessage = null;
                                }),
                        child: const Text('Xóa danh sách'),
                      ),
                    ],
                  ),
                  if (_zipCheckMessage != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: (_zipCheckLevel == 'danger'
                                ? const Color(0xFFDC2626)
                                : (_zipCheckLevel == 'warning'
                                    ? const Color(0xFFD97706)
                                    : const Color(0xFF15803D)))
                            .withAlpha(28),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _zipCheckLevel == 'danger'
                              ? const Color(0xFFDC2626)
                              : (_zipCheckLevel == 'warning'
                                  ? const Color(0xFFD97706)
                                  : const Color(0xFF15803D)),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _zipCheckLevel == 'ok'
                                ? Icons.verified_outlined
                                : Icons.warning_amber_rounded,
                            size: 20,
                            color: _zipCheckLevel == 'danger'
                                ? const Color(0xFFDC2626)
                                : (_zipCheckLevel == 'warning'
                                    ? const Color(0xFFD97706)
                                    : const Color(0xFF15803D)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _zipCheckMessage!,
                              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Chip(
                        label: Text('+ Thêm: $addedCount'),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: const Color(0xFF15803D).withAlpha(28),
                      ),
                      Chip(
                        label: Text('~ Sửa: $modCount'),
                        visualDensity: VisualDensity.compact,
                        backgroundColor: const Color(0xFFD97706).withAlpha(28),
                      ),
                      if (delCount > 0)
                        Chip(
                          label: Text('- Xóa: $delCount'),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: const Color(0xFFDC2626).withAlpha(28),
                        ),
                      Chip(
                        label: Text('= Giữ nguyên: $unchCount'),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _stagedFiles.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, idx) {
                        final f = _stagedFiles[idx];
                        final isUnchanged = f.status == FileChangeStatus.unchanged;
                        return CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: f.selected,
                          onChanged: (isUnchanged || _isPushing)
                              ? null
                              : (v) => setState(() => f.selected = v ?? false),
                          secondary: _buildStatusBadge(f.status),
                          title: Text(
                            f.repoPath,
                            style: TextStyle(
                              fontSize: 13,
                              color: isUnchanged ? Colors.grey : null,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            isUnchanged
                                ? 'Giống hệt bản trên GitHub (bỏ qua)'
                                : f.status == FileChangeStatus.deleted
                                    ? 'Sẽ xóa khỏi GitHub'
                                    : '${(f.size / 1024).toStringAsFixed(1)} KB',
                            style: const TextStyle(fontSize: 11),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _commitController,
                    enabled: !_isPushing,
                    decoration: const InputDecoration(
                      labelText: 'Nội dung Commit (Commit message)',
                      hintText: 'VD: Cập nhật phiên bản mới...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_isPushing) ...[
                    LinearProgressIndicator(
                      value: _pushTotal > 0 ? _pushDone / _pushTotal : null,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _pushStageText,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 10),
                  ],
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: (_isPushing || selectedToPush == 0) ? null : _executePush,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        backgroundColor: const Color(0xFF15803D),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: Text(
                        selectedToPush == 0
                            ? 'Không có thay đổi mới để đẩy'
                            : 'Đẩy $selectedToPush tệp lên GitHub (1 Commit)',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}
