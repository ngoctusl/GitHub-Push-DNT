import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../core/models.dart';
import '../services/build_monitor_manager.dart';
import '../services/github_api_service.dart';

class RepoBrowserScreen extends StatefulWidget {
  final GitHubApiService api;
  final BuildMonitorManager monitor;
  final GitHubRepo? selectedRepo;
  final String selectedBranch;

  const RepoBrowserScreen({
    super.key,
    required this.api,
    required this.monitor,
    required this.selectedRepo,
    required this.selectedBranch,
  });

  @override
  State<RepoBrowserScreen> createState() => _RepoBrowserScreenState();
}

class _RepoBrowserScreenState extends State<RepoBrowserScreen> {
  bool _loading = false;
  String? _error;
  List<RepoTreeEntry> _allEntries = <RepoTreeEntry>[];
  String _currentDir = '';
  String? _loadedKey;

  @override
  void initState() {
    super.initState();
    _loadTreeIfNeeded();
  }

  @override
  void didUpdateWidget(covariant RepoBrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedRepo?.fullName != widget.selectedRepo?.fullName ||
        oldWidget.selectedBranch != widget.selectedBranch) {
      _currentDir = '';
      _loadTreeIfNeeded(force: true);
    }
  }

  Future<void> _loadTreeIfNeeded({bool force = false}) async {
    final repo = widget.selectedRepo;
    if (repo == null) return;
    final key = '${repo.fullName}@${widget.selectedBranch}';
    if (!force && _loadedKey == key) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final snap = await widget.api.getBranchTree(repo.owner, repo.name, widget.selectedBranch);
      if (!mounted) return;
      setState(() {
        _allEntries = snap.entries;
        _loadedKey = key;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<_BrowserNode> _childrenOfCurrentDir() {
    final prefix = _currentDir.isEmpty ? '' : '$_currentDir/';
    final folders = <String>{};
    final files = <RepoTreeEntry>[];

    for (final entry in _allEntries) {
      if (prefix.isNotEmpty && !entry.path.startsWith(prefix)) continue;
      final rel = prefix.isEmpty ? entry.path : entry.path.substring(prefix.length);
      if (rel.isEmpty) continue;
      final slashIdx = rel.indexOf('/');
      if (slashIdx > 0) {
        folders.add(rel.substring(0, slashIdx));
      } else if (entry.type == 'tree') {
        folders.add(rel);
      } else {
        files.add(entry);
      }
    }

    final nodes = <_BrowserNode>[];
    final sortedFolders = folders.toList()..sort();
    for (final f in sortedFolders) {
      nodes.add(_BrowserNode(
        name: f,
        fullPath: prefix.isEmpty ? f : '$prefix$f',
        isDir: true,
      ));
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final name = file.path.contains('/') ? file.path.split('/').last : file.path;
      nodes.add(_BrowserNode(
        name: name,
        fullPath: file.path,
        isDir: false,
        entry: file,
      ));
    }
    return nodes;
  }

  Future<void> _openAndEditFile(RepoTreeEntry entry) async {
    final repo = widget.selectedRepo;
    if (repo == null) return;

    if (entry.size > 350 * 1024) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('File quá lớn để sửa trực tiếp (>350KB).')),
      );
      return;
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    String content;
    try {
      content = await widget.api.getFileTextContent(
        repo.owner,
        repo.name,
        widget.selectedBranch,
        entry.path,
      );
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không đọc được file: $e')),
        );
      }
      return;
    }
    if (mounted) Navigator.pop(context);
    if (!mounted) return;

    final textCtrl = TextEditingController(text: content);
    final msgCtrl = TextEditingController(text: 'Cập nhật ${entry.path}');

    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(entry.path, style: const TextStyle(fontSize: 15)),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 280,
                child: TextField(
                  controller: textCtrl,
                  maxLines: null,
                  expands: true,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: msgCtrl,
                decoration: const InputDecoration(
                  labelText: 'Commit message',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Đóng'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lưu & Push'),
          ),
        ],
      ),
    );

    if (save != true) return;
    try {
      final bytes = Uint8List.fromList(utf8.encode(textCtrl.text));
      await widget.api.atomicPushFiles(
        owner: repo.owner,
        repo: repo.name,
        branch: widget.selectedBranch,
        files: [
          StagedFile(
            repoPath: entry.path,
            bytes: bytes,
            size: bytes.length,
            status: FileChangeStatus.modified,
            selected: true,
          ),
        ],
        commitMessage: msgCtrl.text.trim(),
      );
      await widget.monitor.trackFreshPush(repo.fullName);
      await _loadTreeIfNeeded(force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã lưu & đẩy file lên GitHub!'),
          backgroundColor: Color(0xFF15803D),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Lỗi lưu file: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    }
  }

  Future<void> _confirmDeleteFile(RepoTreeEntry entry) async {
    final repo = widget.selectedRepo;
    if (repo == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Xác nhận xóa tệp'),
        content: Text('Bạn có chắc muốn xóa "${entry.path}" trên nhánh ${widget.selectedBranch}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.deleteSingleFile(
        owner: repo.owner,
        repo: repo.name,
        branch: widget.selectedBranch,
        path: entry.path,
        sha: entry.sha,
        message: 'Xóa ${entry.path}',
      );
      await _loadTreeIfNeeded(force: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Đã xóa ${entry.path}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Lỗi xóa tệp: $e'), backgroundColor: const Color(0xFFB91C1C)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.selectedRepo;
    if (repo == null) {
      return const Center(child: Text('Hãy chọn 1 Repository ở tab Đẩy lên.'));
    }

    final nodes = _childrenOfCurrentDir();

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(90),
          child: Row(
            children: [
              if (_currentDir.isNotEmpty)
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () {
                    final idx = _currentDir.lastIndexOf('/');
                    setState(() {
                      _currentDir = idx > 0 ? _currentDir.substring(0, idx) : '';
                    });
                  },
                ),
              if (_currentDir.isNotEmpty) const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _currentDir.isEmpty
                      ? '${repo.name} (${widget.selectedBranch}) /'
                      : '${repo.name} / $_currentDir',
                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: const Icon(Icons.refresh, size: 20),
                onPressed: () => _loadTreeIfNeeded(force: true),
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Text('Lỗi tải cây thư mục: $_error'))
                  : nodes.isEmpty
                      ? const Center(child: Text('Thư mục trống'))
                      : ListView.separated(
                          itemCount: nodes.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) {
                            final node = nodes[i];
                            if (node.isDir) {
                              return ListTile(
                                leading: const Icon(Icons.folder, color: Color(0xFF0284C7)),
                                title: Text(node.name),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () => setState(() => _currentDir = node.fullPath),
                              );
                            }
                            final entry = node.entry!;
                            return ListTile(
                              leading: const Icon(Icons.insert_drive_file_outlined),
                              title: Text(node.name),
                              subtitle: Text('${(entry.size / 1024).toStringAsFixed(1)} KB'),
                              onTap: () => _openAndEditFile(entry),
                              trailing: IconButton(
                                icon: const Icon(Icons.delete_outline, color: Color(0xFFDC2626)),
                                onPressed: () => _confirmDeleteFile(entry),
                              ),
                            );
                          },
                        ),
        ),
      ],
    );
  }
}

class _BrowserNode {
  final String name;
  final String fullPath;
  final bool isDir;
  final RepoTreeEntry? entry;

  _BrowserNode({
    required this.name,
    required this.fullPath,
    required this.isDir,
    this.entry,
  });
}
