import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/models.dart';
import '../services/build_monitor_manager.dart';
import '../services/github_api_service.dart';
import '../services/native_bridge_service.dart';

class BuildsScreen extends StatefulWidget {
  final GitHubApiService api;
  final BuildMonitorManager monitor;
  final NativeBridgeService nativeBridge;
  final GitHubRepo? selectedRepo;

  const BuildsScreen({
    super.key,
    required this.api,
    required this.monitor,
    required this.nativeBridge,
    required this.selectedRepo,
  });

  @override
  State<BuildsScreen> createState() => _BuildsScreenState();
}

class _BuildsScreenState extends State<BuildsScreen> {
  String _filter = 'all'; // all, running, success, failure
  final Set<int> _rerunningIds = <int>{};
  final Set<int> _copyingOldLinkIds = <int>{};

  Future<void> _copyErrorForAi(WorkflowRunInfo run) async {
    try {
      final report = await widget.monitor.fetchFailedRunReport(run);
      await Clipboard.setData(ClipboardData(text: report.aiReadyPrompt));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã copy mã lỗi chuẩn! Dán trực tiếp cho AI sửa ngay.'),
          backgroundColor: Color(0xFF1D4ED8),
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không tải được mã lỗi: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    }
  }

  Future<void> _editDisplayName(String repoFullName) async {
    final originalName = repoFullName.split('/').last;
    final currentCustom = widget.monitor.hasCustomDisplayName(repoFullName)
        ? widget.monitor.displayNameFor(repoFullName)
        : originalName;
    final ctrl = TextEditingController(text: currentCustom);

    final result = await showDialog<String?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Đổi tên hiển thị dự án'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tên này sẽ hiện trên thông báo và danh sách dự án.\nTên gốc GitHub: $originalName',
              style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.outline),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Tên hiển thị',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('Mặc định'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );

    if (result == null) return;
    await widget.monitor.setRepoDisplayName(repoFullName, result);
    if (!mounted) return;
    final shown = widget.monitor.displayNameFor(repoFullName);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã đổi tên hiển thị thành "$shown"'),
        backgroundColor: const Color(0xFF15803D),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _copyDirectDownloadLink(ReleaseAssetInfo asset) async {
    await Clipboard.setData(ClipboardData(text: asset.downloadUrl));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Đã copy link tải trực tiếp: ${asset.name}'),
        backgroundColor: const Color(0xFF15803D),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _copyOldRunDownloadLink(WorkflowRunInfo run) async {
    setState(() => _copyingOldLinkIds.add(run.id));
    try {
      final asset = await widget.monitor.findDownloadAssetForRun(run);
      if (asset == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Không tìm thấy tệp tải Release cho bản #${run.runNumber}.'),
            backgroundColor: const Color(0xFFD97706),
            duration: const Duration(seconds: 3),
          ),
        );
        return;
      }
      await Clipboard.setData(ClipboardData(text: asset.downloadUrl));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đã copy link tải trực tiếp: ${asset.name}'),
          backgroundColor: const Color(0xFF15803D),
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không lấy được link tải: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    } finally {
      if (mounted) setState(() => _copyingOldLinkIds.remove(run.id));
    }
  }

  Future<void> _viewErrorDetail(WorkflowRunInfo run) async {
    var report = await widget.monitor.fetchFailedRunReport(run);
    if (!mounted) return;
    bool reloading = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.bug_report_outlined, color: Color(0xFFDC2626)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Mã lỗi: ${run.repoFullName.split('/').last} #${run.runNumber}',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tải lại log',
                    onPressed: reloading
                        ? null
                        : () async {
                            setSheetState(() => reloading = true);
                            try {
                              final fresh = await widget.monitor.fetchFailedRunReport(run, forceRefresh: true);
                              if (ctx.mounted) {
                                setSheetState(() {
                                  report = fresh;
                                  reloading = false;
                                });
                              }
                            } catch (_) {
                              if (ctx.mounted) setSheetState(() => reloading = false);
                            }
                          },
                    icon: reloading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: report.aiReadyPrompt));
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Đã copy prompt + mã lỗi cho AI!'),
                              backgroundColor: Color(0xFF1D4ED8),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: const Text('Copy chuẩn cho AI'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: report.rawErrorExcerpt));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Đã copy nguyên đoạn log lỗi.')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Log thô'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SingleChildScrollView(
                    controller: scrollCtrl,
                    child: SelectableText(
                      report.aiReadyPrompt,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: Color(0xFFE2E8F0),
                        height: 1.45,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Future<void> _rerunBuild(WorkflowRunInfo run) async {
    final parts = run.repoFullName.split('/');
    if (parts.length != 2) return;
    setState(() => _rerunningIds.add(run.id));
    try {
      await widget.api.rerunRunSmart(
        parts[0],
        parts[1],
        run.id,
        isCancelled: run.conclusion == 'cancelled',
      );
      await widget.monitor.refreshRepo(run.repoFullName, silentFirstLoad: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đã gửi lệnh chạy lại build #${run.runNumber}!'),
          backgroundColor: const Color(0xFF15803D),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không thể chạy lại build: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    } finally {
      if (mounted) setState(() => _rerunningIds.remove(run.id));
    }
  }

  Future<void> _cancelRunning(WorkflowRunInfo run) async {
    final parts = run.repoFullName.split('/');
    if (parts.length != 2) return;
    try {
      await widget.api.cancelWorkflowRun(parts[0], parts[1], run.id);
      await widget.monitor.refreshRepo(run.repoFullName, silentFirstLoad: false);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Đã gửi lệnh hủy build #${run.runNumber}.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không hủy được build: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    }
  }

  String _formatTime(DateTime? dt) {
    if (dt == null) return '';
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    return '$hh:$mm • $dd/$mo';
  }

  Widget _statPill(String label, int count, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        decoration: BoxDecoration(
          color: color.withAlpha(22),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: color),
            ),
            const SizedBox(height: 1),
            Text(
              label,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500, color: color),
              overflow: TextOverflow.ellipsis,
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
        final watched = widget.monitor.watchedRepos;

        // Build 1 entry per repo that has at least 1 workflow run
        final repoEntries = <_ProjectOverview>[];
        for (final repoFullName in watched) {
          final repoRuns = widget.monitor.runsForRepo(repoFullName);
          if (repoRuns.isEmpty) continue;
          repoEntries.add(
            _ProjectOverview(
              repoFullName: repoFullName,
              latestRun: repoRuns.first,
              recentRuns: repoRuns,
              latestRelease: widget.monitor.latestReleaseFor(repoFullName),
            ),
          );
        }

        repoEntries.sort((a, b) {
          if (a.latestRun.isRunning != b.latestRun.isRunning) {
            return a.latestRun.isRunning ? -1 : 1;
          }
          final ta = a.latestRun.updatedAt ??
              a.latestRun.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final tb = b.latestRun.updatedAt ??
              b.latestRun.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          return tb.compareTo(ta);
        });

        final runningCount = repoEntries.where((e) => e.latestRun.isRunning).length;
        final successCount = repoEntries.where((e) => e.latestRun.isSuccess).length;
        final failureCount = repoEntries.where((e) => e.latestRun.isFailure).length;

        final filtered = repoEntries.where((e) {
          if (_filter == 'running') return e.latestRun.isRunning;
          if (_filter == 'success') return e.latestRun.isSuccess;
          if (_filter == 'failure') return e.latestRun.isFailure;
          return true;
        }).toList();

        return RefreshIndicator(
          onRefresh: () => widget.monitor.refreshAll(silentFirstLoad: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
            children: [
              // Compact summary header
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: (runningCount > 0
                                      ? const Color(0xFF0284C7)
                                      : const Color(0xFF15803D))
                                  .withAlpha(28),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              runningCount > 0 ? Icons.sensors : Icons.layers_outlined,
                              size: 20,
                              color: runningCount > 0
                                  ? const Color(0xFF0284C7)
                                  : const Color(0xFF15803D),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  runningCount > 0
                                      ? 'Đang build $runningCount dự án'
                                      : 'Đang theo dõi ${watched.length} dự án',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                ),
                                Text(
                                  'Chạm vào từng dự án để xem link tải & lịch sử phiên bản',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Theme.of(context).colorScheme.outline,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton.filledTonal(
                            tooltip: 'Kiểm tra ngay',
                            onPressed: () => widget.monitor.refreshAll(silentFirstLoad: false),
                            icon: const Icon(Icons.refresh, size: 20),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _statPill('Đang build', runningCount, const Color(0xFF0284C7)),
                          const SizedBox(width: 8),
                          _statPill('Thành công', successCount, const Color(0xFF16A34A)),
                          const SizedBox(width: 8),
                          _statPill('Bị lỗi', failureCount, const Color(0xFFDC2626)),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Compact filter chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip('all', 'Tất cả (${repoEntries.length})'),
                    const SizedBox(width: 8),
                    _filterChip('running', 'Đang build'),
                    const SizedBox(width: 8),
                    _filterChip('success', 'Thành công'),
                    const SizedBox(width: 8),
                    _filterChip('failure', 'Thất bại'),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
                  child: Column(
                    children: [
                      Icon(
                        Icons.rocket_launch_outlined,
                        size: 52,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Chưa có dự án nào phù hợp bộ lọc',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Mỗi dự án hiển thị 1 thẻ trạng thái mới nhất; bấm vào thẻ để xem chi tiết.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    ],
                  ),
                ),

              for (final entry in filtered) _buildExpandableProjectCard(entry),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(String key, String label) {
    final selected = _filter == key;
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      selected: selected,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = key),
    );
  }

  Widget _buildExpandableProjectCard(_ProjectOverview item) {
    final run = item.latestRun;
    final Color accent;
    final IconData statusIcon;
    final String statusLabel;
    final progressEst = run.isRunning
        ? widget.monitor.estimateBuildProgress(item.repoFullName, run)
        : null;

    if (run.isRunning) {
      accent = const Color(0xFF0284C7);
      statusIcon = Icons.sync;
      final baseLabel = run.status == 'queued' ? 'Đang chờ' : 'Đang build';
      statusLabel = progressEst != null
          ? '$baseLabel • ${progressEst.percent}%'
          : baseLabel;
    } else if (run.isSuccess) {
      accent = const Color(0xFF16A34A);
      statusIcon = Icons.check_circle;
      statusLabel = 'Hoàn thành';
    } else {
      accent = const Color(0xFFDC2626);
      statusIcon = Icons.error;
      statusLabel = 'Bị lỗi';
    }

    final originalRepoName = item.repoFullName.split('/').last;
    final repoName = widget.monitor.displayNameFor(item.repoFullName);
    final isRenamed = widget.monitor.hasCustomDisplayName(item.repoFullName);
    final rel = item.latestRelease;
    final downloadAsset = rel?.primaryDownloadAsset;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: run.isSuccess
                ? Theme.of(context).colorScheme.outlineVariant.withAlpha(140)
                : accent.withAlpha(130),
            width: run.isSuccess ? 1.0 : 1.3,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            leading: run.isRunning
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.3, color: accent),
                  )
                : Icon(statusIcon, color: accent, size: 24),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    repoName,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: accent.withAlpha(26),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      color: accent,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (rel != null && rel.tagName.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF16A34A).withAlpha(22),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            rel.tagName,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF16A34A),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Expanded(
                        child: Text(
                          run.commitMessage.split('\n').first,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _formatTime(run.updatedAt ?? run.createdAt),
                        style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.outline),
                      ),
                    ],
                  ),
                  if (progressEst != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: progressEst.percent / 100.0,
                              minHeight: 5,
                              backgroundColor: accent.withAlpha(35),
                              valueColor: AlwaysStoppedAnimation<Color>(accent),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          progressEst.elapsedLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: accent,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            children: [
              const Divider(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      isRenamed ? 'Tên gốc GitHub: $originalRepoName' : 'Đặt tên dễ nhớ cho thông báo',
                      style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.outline),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _editDisplayName(item.repoFullName),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: const Text('Đổi tên', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 6),

              // 1. Always show latest successful Release + 1-tap Copy direct download link
              if (rel != null && downloadAsset != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF1D4ED8).withAlpha(64),
                        const Color(0xFF0284C7).withAlpha(34),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFF38BDF8), width: 1.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.verified_rounded, size: 18, color: Color(0xFF38BDF8)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Bản mới nhất: ${rel.tagName.isNotEmpty ? rel.tagName : downloadAsset.name}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                                color: Color(0xFF7DD3FC),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0284C7),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: const Text(
                              'MỚI NHẤT',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => _copyDirectDownloadLink(downloadAsset),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF2563EB),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                          ),
                          icon: const Icon(Icons.link, size: 18),
                          label: Text(
                            'Copy link tải (${downloadAsset.name})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // 2. Recent versions/builds (running, succeeded, or failed with copy error / details)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Các phiên bản build gần đây (${item.recentRuns.length}):',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              for (final r in item.recentRuns) _buildRecentRunItem(r, isLatest: r.id == item.latestRun.id),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecentRunItem(WorkflowRunInfo r, {required bool isLatest}) {
    final Color c;
    final IconData icon;
    if (r.isRunning) {
      c = const Color(0xFF0284C7);
      icon = Icons.sync;
    } else if (r.isSuccess) {
      c = const Color(0xFF16A34A);
      icon = Icons.check_circle_outline;
    } else {
      c = const Color(0xFFDC2626);
      icon = Icons.error_outline;
    }
    final loadingLog = widget.monitor.isLoadingReport(r.id);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withAlpha(55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: (r.isFailure && isLatest) || r.isRunning
              ? c.withAlpha(110)
              : Theme.of(context).colorScheme.outlineVariant.withAlpha(90),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (r.isRunning)
                SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c),
                )
              else
                Icon(icon, size: 17, color: c),
              const SizedBox(width: 6),
              Text(
                '#${r.runNumber}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12.5,
                  color: r.isSuccess
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : c,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  r.commitMessage.split('\n').first,
                  style: const TextStyle(fontSize: 12.5),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _formatTime(r.updatedAt ?? r.createdAt),
                style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.outline),
              ),
              if (r.isSuccess && !isLatest) ...[
                const SizedBox(width: 4),
                SizedBox(
                  width: 28,
                  height: 28,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Copy link tải bản này',
                    onPressed: _copyingOldLinkIds.contains(r.id) ? null : () => _copyOldRunDownloadLink(r),
                    icon: _copyingOldLinkIds.contains(r.id)
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Icon(Icons.link_rounded, size: 17, color: Color(0xFF38BDF8)),
                  ),
                ),
              ],
            ],
          ),
          if (r.isRunning) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _cancelRunning(r),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.stop_circle_outlined, size: 16),
                label: const Text('Hủy build', style: TextStyle(fontSize: 12.5)),
              ),
            ),
          ],
          if (r.isFailure && isLatest) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: FilledButton.icon(
                    onPressed: loadingLog ? null : () => _copyErrorForAi(r),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFDC2626),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: loadingLog
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.content_copy, size: 15),
                    label: Text(
                      loadingLog ? 'Đang lấy...' : 'Copy lỗi cho AI',
                      style: const TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  flex: 2,
                  child: OutlinedButton.icon(
                    onPressed: loadingLog ? null : () => _viewErrorDetail(r),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.terminal, size: 15),
                    label: const Text('Chi tiết', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _rerunningIds.contains(r.id) ? null : () => _rerunBuild(r),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  visualDensity: VisualDensity.compact,
                ),
                icon: _rerunningIds.contains(r.id)
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.replay, size: 16),
                label: Text(
                  _rerunningIds.contains(r.id) ? 'Đang gửi lệnh chạy lại...' : 'Chạy lại (Re-run)',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ProjectOverview {
  final String repoFullName;
  final WorkflowRunInfo latestRun;
  final List<WorkflowRunInfo> recentRuns;
  final ReleaseInfo? latestRelease;

  const _ProjectOverview({
    required this.repoFullName,
    required this.latestRun,
    required this.recentRuns,
    required this.latestRelease,
  });
}
