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

  Future<void> _copyErrorForAi(WorkflowRunInfo run) async {
    try {
      final report = await widget.monitor.fetchFailedRunReport(run);
      await Clipboard.setData(ClipboardData(text: report.aiReadyPrompt));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Đã copy mã lỗi chuẩn! Bạn có thể dán trực tiếp cho AI nghiên cứu sửa phiên bản.'),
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

  Future<void> _viewErrorDetail(WorkflowRunInfo run) async {
    final report = await widget.monitor.fetchFailedRunReport(run);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => Padding(
          padding: const EdgeInsets.all(16),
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
                      icon: const Icon(Icons.auto_fix_high),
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
                    icon: const Icon(Icons.copy),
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
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    controller: scrollCtrl,
                    child: SelectableText(
                      report.aiReadyPrompt,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: Color(0xFFE2E8F0),
                        height: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.monitor,
      builder: (context, _) {
        final watched = widget.monitor.watchedRepos;
        final all = widget.monitor.allRuns;

        // Strictly keep ONLY 1 latest run (highest runNumber) per watched project
        final latestByRepo = <String, WorkflowRunInfo>{};
        for (final r in all) {
          final existing = latestByRepo[r.repoFullName];
          if (existing == null || r.runNumber > existing.runNumber) {
            latestByRepo[r.repoFullName] = r;
          }
        }

        final latestList = latestByRepo.values.toList()
          ..sort((a, b) {
            final ta = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            final tb = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            return tb.compareTo(ta);
          });

        final runs = latestList.where((r) {
          if (_filter == 'running') return r.isRunning;
          if (_filter == 'success') return r.isSuccess;
          if (_filter == 'failure') return r.isFailure;
          return true;
        }).toList();

        return RefreshIndicator(
          onRefresh: () => widget.monitor.refreshAll(silentFirstLoad: false),
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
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
                          Icon(
                            widget.monitor.activeRunningCount > 0
                                ? Icons.sensors
                                : Icons.notifications_active_outlined,
                            color: widget.monitor.activeRunningCount > 0
                                ? const Color(0xFF0284C7)
                                : const Color(0xFF15803D),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget.monitor.activeRunningCount > 0
                                  ? 'Đang theo dõi ${widget.monitor.activeRunningCount} build chạy ngầm'
                                  : 'Tự động theo dõi tất cả ${watched.length} dự án',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Kiểm tra ngay',
                            onPressed: () => widget.monitor.refreshAll(silentFirstLoad: false),
                            icon: const Icon(Icons.refresh),
                          ),
                        ],
                      ),

                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip('all', 'Tất cả'),
                    const SizedBox(width: 8),
                    _filterChip('running', 'Đang build'),
                    const SizedBox(width: 8),
                    _filterChip('success', 'Thành công'),
                    const SizedBox(width: 8),
                    _filterChip('failure', 'Thất bại'),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              if (runs.isEmpty)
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
                        'Chưa có dự án nào đang theo dõi',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Khi bạn đẩy code lên hoặc bấm theo dõi 1 dự án, phiên bản mới nhất của dự án đó sẽ hiện tại đây.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ),

              for (final run in runs) _buildRunCard(run),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(String key, String label) {
    final selected = _filter == key;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() => _filter = key),
    );
  }

  Widget _buildRunCard(WorkflowRunInfo run) {
    final Color accent;
    final IconData statusIcon;
    final String statusText;

    if (run.isRunning) {
      accent = const Color(0xFF0284C7);
      statusIcon = Icons.sync;
      statusText = run.status == 'queued' ? 'Đang chờ chạy' : 'Đang build...';
    } else if (run.isSuccess) {
      accent = const Color(0xFF15803D);
      statusIcon = Icons.check_circle;
      statusText = 'Release / Build thành công';
    } else {
      accent = const Color(0xFFDC2626);
      statusIcon = Icons.error;
      statusText = 'Build thất bại (${run.conclusion})';
    }

    final latestRelease = widget.monitor.latestReleaseFor(run.repoFullName);
    final downloadAsset = latestRelease?.primaryDownloadAsset;
    final loadingLog = widget.monitor.isLoadingReport(run.id);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: accent.withAlpha(110), width: 1.2),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (run.isRunning)
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: accent),
                  )
                else
                  Icon(statusIcon, color: accent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${run.repoFullName.split('/').last}  #${run.runNumber}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  _formatTime(run.updatedAt ?? run.createdAt),
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '$statusText • ${run.name}',
              style: TextStyle(color: accent, fontWeight: FontWeight.w600, fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              '${run.shortSha} (${run.headBranch}) — ${run.commitMessage.split('\n').first}',
              style: const TextStyle(fontSize: 13),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),

            if (run.isRunning) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => _cancelRunning(run),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('Hủy build'),
              ),
            ],

            if (run.isSuccess && latestRelease != null) ...[
              if (latestRelease.tagName.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.new_releases_outlined, size: 16, color: Color(0xFF15803D)),
                    const SizedBox(width: 6),
                    Text(
                      'Bản Release mới nhất: ${latestRelease.tagName}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF15803D),
                      ),
                    ),
                  ],
                ),
              ],
              if (downloadAsset != null) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonalIcon(
                    onPressed: () => _copyDirectDownloadLink(downloadAsset),
                    icon: const Icon(Icons.link, size: 18),
                    label: Text(
                      'Copy link tải trực tiếp (${latestRelease.tagName.isNotEmpty ? latestRelease.tagName : downloadAsset.name})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ],

            if (run.isFailure) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: loadingLog ? null : () => _copyErrorForAi(run),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFDC2626),
                    padding: const EdgeInsets.symmetric(vertical: 11),
                  ),
                  icon: loadingLog
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.content_copy),
                  label: Text(
                    loadingLog ? 'Đang trích xuất mã lỗi...' : 'Copy mã lỗi cho AI sửa',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: loadingLog ? null : () => _viewErrorDetail(run),
                  icon: const Icon(Icons.terminal, size: 18),
                  label: const Text('Xem chi tiết lỗi'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
