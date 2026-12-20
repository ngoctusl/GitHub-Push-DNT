import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/build_monitor_manager.dart';
import '../services/native_bridge_service.dart';

class GeminiScreen extends StatefulWidget {
  final BuildMonitorManager monitor;
  final NativeBridgeService nativeBridge;

  const GeminiScreen({
    super.key,
    required this.monitor,
    required this.nativeBridge,
  });

  @override
  State<GeminiScreen> createState() => _GeminiScreenState();
}

class _GeminiScreenState extends State<GeminiScreen> {
  String _selectedRepo = '';
  String _currentUrl = 'https://gemini.google.com/app';
  Timer? _urlSyncTimer;
  bool? _lastSyncedAlwaysDl;
  bool _toolbarExpanded = false;

  @override
  void initState() {
    super.initState();
    widget.nativeBridge.onGeminiUrlChanged = (url) {
      if (!mounted) return;
      final trimmed = url.trim();
      if (trimmed.isNotEmpty && trimmed != _currentUrl) {
        setState(() => _currentUrl = trimmed);
      }
    };
    _syncCurrentUrl();
    _urlSyncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      _syncCurrentUrl();
    });
  }

  @override
  void dispose() {
    _urlSyncTimer?.cancel();
    widget.nativeBridge.onGeminiUrlChanged = null;
    super.dispose();
  }

  Future<void> _syncCurrentUrl() async {
    final url = await widget.nativeBridge.getGeminiTabUrl();
    if (!mounted) return;
    final trimmed = (url ?? '').trim();
    if (trimmed.isNotEmpty && trimmed != _currentUrl) {
      setState(() => _currentUrl = trimmed);
    }
  }

  String _normalizeUrl(String url) {
    final trimmed = url.trim();
    final noHash = trimmed.split('#').first;
    final noQuery = noHash.split('?').first;
    return noQuery.replaceFirst(RegExp(r'/+$'), '').toLowerCase();
  }

  String? _matchedRepoForUrl(String url) {
    final norm = _normalizeUrl(url);
    if (norm.isEmpty) return null;
    for (final repo in widget.monitor.configuredGeminiRepos) {
      final saved = widget.monitor.geminiChatUrlFor(repo);
      if (saved != null && _normalizeUrl(saved) == norm) {
        return repo;
      }
    }
    return null;
  }

  bool _isSpecificGeminiChatUrl(String url) {
    final lower = _normalizeUrl(url);
    if (!lower.contains('gemini.google.com')) return false;
    final appIdx = lower.indexOf('/app/');
    if (appIdx >= 0 && lower.length > appIdx + 5) return true;
    final gemIdx = lower.indexOf('/gem/');
    if (gemIdx >= 0 && lower.length > gemIdx + 5) return true;
    return false;
  }

  String _shortUrlLabel(String url) {
    return url
        .trim()
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceFirst(RegExp(r'^www\.'), '');
  }

  Future<void> _copyCurrentUrl() async {
    await Clipboard.setData(ClipboardData(text: _currentUrl));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã copy link: ${_shortUrlLabel(_currentUrl)}'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _showProjectZipSheet(String? matchedRepo) async {
    final pageZips = await widget.nativeBridge.getGeminiPageZips();
    if (!mounted) return;
    final repoName = matchedRepo != null
        ? widget.monitor.displayNameFor(matchedRepo)
        : 'Chưa gắn dự án';
    final rel = matchedRepo != null
        ? widget.monitor.latestReleaseFor(matchedRepo)
        : null;
    final asset = rel?.primaryDownloadAsset;
    final runs = matchedRepo != null
        ? widget.monitor.runsForRepo(matchedRepo)
        : const [];
    final latestRun = runs.isNotEmpty ? runs.first : null;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.58,
        maxChildSize: 0.88,
        builder: (_, scrollCtrl) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF475569),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF38BDF8).withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(Icons.folder_zip_rounded, size: 20, color: Color(0xFF38BDF8)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repoName,
                          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (matchedRepo != null)
                          Text(
                            matchedRepo,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      _showAttachProjectSheet();
                    },
                    child: Text(
                      matchedRepo != null ? 'Đổi dự án' : 'Gắn dự án',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListView(
                  controller: scrollCtrl,
                  children: [
                    if (matchedRepo != null) ...[
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF0B1120) : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Theme.of(sheetCtx).dividerColor),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.verified_rounded, size: 16, color: Color(0xFF22C55E)),
                                const SizedBox(width: 6),
                                Text(
                                  rel != null && rel.tagName.isNotEmpty
                                      ? 'Bản mới nhất trên GitHub: ${rel.tagName}'
                                      : 'Chưa có Release trên GitHub',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                                ),
                              ],
                            ),
                            if (latestRun != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                latestRun.isRunning
                                    ? 'Trạng thái: Đang build #${latestRun.runNumber}'
                                    : (latestRun.isSuccess
                                        ? 'Trạng thái: Build #${latestRun.runNumber} thành công'
                                        : 'Trạng thái: Build #${latestRun.runNumber} bị lỗi/hủy'),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: latestRun.isRunning
                                      ? const Color(0xFF38BDF8)
                                      : (latestRun.isSuccess
                                          ? const Color(0xFF22C55E)
                                          : const Color(0xFFEF4444)),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                            if (asset != null) ...[
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      asset.name,
                                      style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: () async {
                                      await Clipboard.setData(ClipboardData(text: asset.downloadUrl));
                                      if (mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(content: Text('Đã copy link tải: ${asset.name}')),
                                        );
                                      }
                                    },
                                    icon: const Icon(Icons.link_rounded, size: 15),
                                    label: const Text('Copy link', style: TextStyle(fontSize: 11.5)),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    Text(
                      'Tệp ZIP phát hiện trên khung chat này (${pageZips.length})',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    if (pageZips.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF0B1120) : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Theme.of(sheetCtx).dividerColor),
                        ),
                        child: Text(
                          'Chưa thấy thẻ ZIP nào trong khung chat đang mở. Khi Gemini trả file ZIP mới, danh sách này sẽ tự cập nhật.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      for (final z in pageZips)
                        Container(
                          margin: const EdgeInsets.only(bottom: 7),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                          decoration: BoxDecoration(
                            color: isDark ? const Color(0xFF0B1120) : const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.3)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.archive_rounded, size: 17, color: Color(0xFF38BDF8)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  z,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showDebugLogsSheet() async {
    String logs = await widget.nativeBridge.getGeminiDebugLogs();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF475569),
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      const Icon(Icons.bug_report_rounded, size: 19, color: Color(0xFF38BDF8)),
                      const SizedBox(width: 7),
                      const Expanded(
                        child: Text(
                          'Log chẩn đoán tự tải ZIP (tạm)',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Làm mới',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.refresh_rounded, size: 19),
                        onPressed: () async {
                          final fresh = await widget.nativeBridge.getGeminiDebugLogs();
                          if (sheetCtx.mounted) setSheetState(() => logs = fresh);
                        },
                      ),
                      IconButton(
                        tooltip: 'Xóa log',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.delete_outline_rounded, size: 19),
                        onPressed: () async {
                          await widget.nativeBridge.clearGeminiDebugLogs();
                          final fresh = await widget.nativeBridge.getGeminiDebugLogs();
                          if (sheetCtx.mounted) setSheetState(() => logs = fresh);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: logs));
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Đã copy toàn bộ log chẩn đoán!'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('Copy toàn bộ log gửi AI'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        child: const Text('Đóng'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF090E1A),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF1F2D45)),
                      ),
                      child: SingleChildScrollView(
                        controller: scrollCtrl,
                        child: SelectableText(
                          logs,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            height: 1.45,
                            color: Color(0xFFE2E8F0),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showAttachProjectSheet() async {
    await _syncCurrentUrl();
    if (!mounted) return;

    final current = _currentUrl.trim();
    final isSpecific = _isSpecificGeminiChatUrl(current);
    final repos = [...widget.monitor.watchedRepos]
      ..sort((a, b) => widget.monitor
          .displayNameFor(a)
          .toLowerCase()
          .compareTo(widget.monitor.displayNameFor(b).toLowerCase()));

    final isDark = Theme.of(context).brightness == Brightness.dark;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF0F172A) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1F2D45) : const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const Text(
                  'Gắn khung chat đang mở cho dự án',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF111827) : Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    current,
                    style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (!isSpecific) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF59E0B).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.45)),
                    ),
                    child: const Text(
                      'Bạn đang ở Trang chủ Gemini. Hãy bấm vào 1 cuộc trò chuyện cụ thể trước rồi bấm Gắn dự án để app gửi lỗi vào đúng đoạn chat đó.',
                      style: TextStyle(fontSize: 11.5, color: Color(0xFFF59E0B)),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                if (repos.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      'Chưa có dự án nào được tải từ GitHub. Hãy vào tab Dự án để tải danh sách trước.',
                      style: TextStyle(fontSize: 13),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(sheetCtx).size.height * 0.48,
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: repos.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, idx) {
                        final repo = repos[idx];
                        final displayName = widget.monitor.displayNameFor(repo);
                        final existingUrl = widget.monitor.geminiChatUrlFor(repo);
                        final isSame = existingUrl != null &&
                            _normalizeUrl(existingUrl) == _normalizeUrl(current);

                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          leading: Icon(
                            isSame
                                ? Icons.verified_rounded
                                : (existingUrl != null
                                    ? Icons.chat_bubble_outline_rounded
                                    : Icons.add_link_rounded),
                            color: isSame
                                ? const Color(0xFF22C55E)
                                : (existingUrl != null
                                    ? const Color(0xFF38BDF8)
                                    : Theme.of(sheetCtx).colorScheme.outline),
                            size: 20,
                          ),
                          title: Text(
                            displayName,
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            isSame
                                ? 'Đang gắn đúng khung chat này'
                                : (existingUrl != null
                                    ? 'Đã có link khác • Chạm để thay bằng chat này'
                                    : repo),
                            style: TextStyle(
                              fontSize: 11,
                              color: isSame
                                  ? const Color(0xFF22C55E)
                                  : Theme.of(sheetCtx).colorScheme.outline,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () async {
                            await widget.monitor.setRepoGeminiChatUrl(repo, current);
                            if (mounted) {
                              setState(() => _selectedRepo = repo);
                            }
                            if (sheetCtx.mounted) {
                              Navigator.of(sheetCtx).pop();
                            }
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Đã gắn khung chat này cho $displayName'),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            }
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCollapsedBar({
    required BuildContext context,
    required bool isDark,
    required bool autoFix,
    required String? matchedRepo,
    required bool repoAutoDl,
  }) {
    final label = matchedRepo != null
        ? widget.monitor.displayNameFor(matchedRepo)
        : _shortUrlLabel(_currentUrl);

    return InkWell(
      onTap: () => setState(() => _toolbarExpanded = true),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF111827) : Colors.white,
          border: Border(
            bottom: BorderSide(
              color: isDark ? const Color(0xFF1F2D45) : const Color(0xFFE2E8F0),
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(
              matchedRepo != null ? Icons.verified_rounded : Icons.tune_rounded,
              size: 15,
              color: matchedRepo != null
                  ? const Color(0xFF22C55E)
                  : const Color(0xFF38BDF8),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: matchedRepo != null
                      ? const Color(0xFF22C55E)
                      : (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155)),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (autoFix) ...[
              Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF22C55E).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Text(
                  'Tự sửa',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF22C55E),
                  ),
                ),
              ),
            ],
            Builder(
              builder: (_) {
                final rel = matchedRepo != null
                    ? widget.monitor.latestReleaseFor(matchedRepo)
                    : null;
                final ver = (rel != null && rel.tagName.isNotEmpty)
                    ? rel.tagName
                    : 'ZIP';
                return InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _showProjectZipSheet(matchedRepo),
                  child: Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0EA5E9).withValues(alpha: repoAutoDl ? 0.22 : 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: const Color(0xFF38BDF8).withValues(alpha: repoAutoDl ? 0.65 : 0.35),
                      ),
                    ),
                    child: Text(
                      repoAutoDl ? '⬇ $ver' : '📦 $ver',
                      style: const TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF38BDF8),
                      ),
                    ),
                  ),
                );
              },
            ),
            InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _showDebugLogsSheet,
              child: Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.4)),
                ),
                child: const Text(
                  'Log',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFF59E0B),
                  ),
                ),
              ),
            ),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 19,
              color: Theme.of(context).colorScheme.outline,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.monitor,
      builder: (context, _) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final configuredRepos = widget.monitor.configuredGeminiRepos;
        final autoFix = widget.monitor.autoFixWithGemini;
        final matchedRepo = _matchedRepoForUrl(_currentUrl);
        final isSpecificChat = _isSpecificGeminiChatUrl(_currentUrl);
        final repoAutoDl =
            matchedRepo != null && widget.monitor.geminiAutoDownloadFor(matchedRepo);
        if (_lastSyncedAlwaysDl != repoAutoDl) {
          _lastSyncedAlwaysDl = repoAutoDl;
          widget.nativeBridge.setGeminiAlwaysAutoDownload(repoAutoDl);
        }

        return Column(
          children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              child: !_toolbarExpanded
                  ? _buildCollapsedBar(
                      context: context,
                      isDark: isDark,
                      autoFix: autoFix,
                      matchedRepo: matchedRepo,
                      repoAutoDl: repoAutoDl,
                    )
                  : Container(
                      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF111827) : Colors.white,
                        border: Border(
                          bottom: BorderSide(
                            color: isDark ? const Color(0xFF1F2D45) : const Color(0xFFE2E8F0),
                          ),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              SizedBox(
                                width: 24,
                                height: 24,
                                child: Checkbox(
                                  value: autoFix,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  onChanged: (val) async {
                                    await widget.monitor.setAutoFixWithGemini(val == true);
                                  },
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: InkWell(
                                  onTap: () async {
                                    await widget.monitor.setAutoFixWithGemini(!autoFix);
                                  },
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text(
                                        'Tự gửi lỗi & tải ZIP mới',
                                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      Text(
                                        autoFix
                                            ? 'Bật • Tự gửi log lỗi vào đúng khung chat (tối đa 2 lần/lỗi)'
                                            : 'Tắt • Chỉ gửi khi bạn bấm nút trên thẻ lỗi',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: autoFix
                                              ? const Color(0xFF22C55E)
                                              : Theme.of(context).colorScheme.outline,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Tải lại trang Gemini',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.refresh_rounded, size: 19),
                                onPressed: () => widget.nativeBridge.reloadGeminiTab(),
                              ),
                              IconButton(
                                tooltip: 'Mở bằng Chrome (dự phòng)',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                onPressed: () async {
                                  final current = await widget.nativeBridge.getGeminiTabUrl();
                                  await widget.nativeBridge.openExternalUrl(
                                    (current != null && current.isNotEmpty)
                                        ? current
                                        : 'https://gemini.google.com/app',
                                  );
                                },
                              ),
                              IconButton(
                                tooltip: 'Thu gọn thanh công cụ',
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 21),
                                onPressed: () => setState(() => _toolbarExpanded = false),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Container(
                            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
                            decoration: BoxDecoration(
                              color: isDark ? const Color(0xFF0F172A) : Colors.white,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: matchedRepo != null
                                    ? const Color(0xFF22C55E).withValues(alpha: 0.55)
                                    : (isSpecificChat
                                        ? const Color(0xFF38BDF8).withValues(alpha: 0.45)
                                        : (isDark
                                            ? const Color(0xFF334155)
                                            : const Color(0xFFCBD5E1))),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  matchedRepo != null
                                      ? Icons.verified_rounded
                                      : (isSpecificChat
                                          ? Icons.link_rounded
                                          : Icons.public_rounded),
                                  size: 16,
                                  color: matchedRepo != null
                                      ? const Color(0xFF22C55E)
                                      : (isSpecificChat
                                          ? const Color(0xFF38BDF8)
                                          : Theme.of(context).colorScheme.outline),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: InkWell(
                                    onTap: _copyCurrentUrl,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          _shortUrlLabel(_currentUrl),
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontFamily: 'monospace',
                                            color: isDark
                                                ? const Color(0xFFCBD5E1)
                                                : const Color(0xFF334155),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (matchedRepo != null)
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  'Đã gắn: ${widget.monitor.displayNameFor(matchedRepo)}',
                                                  style: const TextStyle(
                                                    fontSize: 10,
                                                    fontWeight: FontWeight.w600,
                                                    color: Color(0xFF22C55E),
                                                  ),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              InkWell(
                                                borderRadius: BorderRadius.circular(6),
                                                onTap: () async {
                                                  await widget.monitor.setRepoGeminiAutoDownload(
                                                    matchedRepo,
                                                    !repoAutoDl,
                                                  );
                                                },
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                  decoration: BoxDecoration(
                                                    color: repoAutoDl
                                                        ? const Color(0xFF0EA5E9).withValues(alpha: 0.22)
                                                        : (isDark
                                                            ? const Color(0xFF1E293B)
                                                            : const Color(0xFFE2E8F0)),
                                                    borderRadius: BorderRadius.circular(5),
                                                    border: Border.all(
                                                      color: repoAutoDl
                                                          ? const Color(0xFF38BDF8)
                                                          : Colors.transparent,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    repoAutoDl ? '⬇ Tự tải ZIP: Bật' : '⬇ Tự tải ZIP: Tắt',
                                                    style: TextStyle(
                                                      fontSize: 9.5,
                                                      fontWeight: FontWeight.w700,
                                                      color: repoAutoDl
                                                          ? const Color(0xFF38BDF8)
                                                          : Theme.of(context).colorScheme.outline,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: _copyCurrentUrl,
                                  child: const Padding(
                                    padding: EdgeInsets.all(5),
                                    child: Icon(Icons.copy_rounded, size: 15),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                SizedBox(
                                  height: 26,
                                  child: FilledButton.tonal(
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(horizontal: 8),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      backgroundColor: matchedRepo != null
                                          ? const Color(0xFF22C55E).withValues(alpha: 0.18)
                                          : (isSpecificChat
                                              ? const Color(0xFF2563EB)
                                              : null),
                                      foregroundColor: matchedRepo != null
                                          ? const Color(0xFF22C55E)
                                          : (isSpecificChat ? Colors.white : null),
                                    ),
                                    onPressed: _showAttachProjectSheet,
                                    child: Text(
                                      matchedRepo != null ? 'Đổi dự án' : 'Gắn dự án',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (configuredRepos.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            SizedBox(
                              height: 30,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: configuredRepos.length + 1,
                                separatorBuilder: (_, __) => const SizedBox(width: 6),
                                itemBuilder: (context, index) {
                                  if (index == 0) {
                                    return ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(horizontal: 6),
                                      label: const Text('Trang chủ', style: TextStyle(fontSize: 11.5)),
                                      onPressed: () {
                                        setState(() {
                                          _selectedRepo = '';
                                          _currentUrl = 'https://gemini.google.com/app';
                                        });
                                        widget.nativeBridge.loadGeminiTabUrl('https://gemini.google.com/app');
                                      },
                                    );
                                  }
                                  final repoFull = configuredRepos[index - 1];
                                  final name = widget.monitor.displayNameFor(repoFull);
                                  final url = widget.monitor.geminiChatUrlFor(repoFull) ?? '';
                                  final active =
                                      matchedRepo == repoFull || (_selectedRepo == repoFull && matchedRepo == null);
                                  return ChoiceChip(
                                    selected: active,
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 6),
                                    label: Text(name, style: const TextStyle(fontSize: 11.5)),
                                    onSelected: (_) {
                                      setState(() {
                                        _selectedRepo = repoFull;
                                        if (url.isNotEmpty) _currentUrl = url;
                                      });
                                      if (url.isNotEmpty) {
                                        widget.nativeBridge.loadGeminiTabUrl(url);
                                      }
                                    },
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
            const Expanded(
              child: AndroidView(
                viewType: 'com.dnt.github_push_dnt/gemini_webview',
                creationParams: <String, dynamic>{
                  'url': 'https://gemini.google.com/app',
                },
                creationParamsCodec: StandardMessageCodec(),
              ),
            ),
          ],
        );
      },
    );
  }
}
