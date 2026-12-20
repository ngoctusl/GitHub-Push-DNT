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
  final VoidCallback? onSwitchToGemini;

  const BuildsScreen({
    super.key,
    required this.api,
    required this.monitor,
    required this.nativeBridge,
    required this.selectedRepo,
    this.onSwitchToGemini,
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
    final currentGeminiUrl = widget.monitor.geminiChatUrlFor(repoFullName) ?? '';
    bool alwaysAutoDl = widget.monitor.geminiAutoDownloadFor(repoFullName);
    final ctrl = TextEditingController(text: currentCustom);
    final urlCtrl = TextEditingController(text: currentGeminiUrl);

    final result = await showDialog<Map<String, dynamic>?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final isShareLink = urlCtrl.text.trim().toLowerCase().contains('share.gemini.google');
          return AlertDialog(
            title: const Text('Cấu hình dự án'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tên gốc GitHub: $originalName',
                    style: TextStyle(fontSize: 12.5, color: Theme.of(ctx).colorScheme.outline),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: ctrl,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Tên hiển thị trên thông báo',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: urlCtrl,
                    onChanged: (_) => setDlgState(() {}),
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'Link khung chat Gemini',
                      hintText: 'https://gemini.google.com/app/...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    isShareLink
                        ? 'Lưu ý: link share.gemini.google là bản chỉ đọc — hãy copy link dạng gemini.google.com/app/... từ thanh địa chỉ Chrome để mở đúng khung chat.'
                        : 'Khi build lỗi, app sẽ mở đúng khung chat này trong Gemini WebView và tự điền + gửi báo cáo lỗi (có nút dự phòng mở Chrome).',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isShareLink ? const Color(0xFFF59E0B) : Theme.of(ctx).colorScheme.outline,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Tự tải mọi ZIP mới khi chat',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Tự bấm tải mọi thẻ ZIP mới xuất hiện trong khung chat dự án này (kể cả khi bạn tự chat tay).',
                      style: TextStyle(fontSize: 11),
                    ),
                    value: alwaysAutoDl,
                    onChanged: (v) => setDlgState(() => alwaysAutoDl = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, {'name': '', 'url': '', 'autoDl': false}),
                child: const Text('Mặc định'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, {
                  'name': ctrl.text.trim(),
                  'url': urlCtrl.text.trim(),
                  'autoDl': alwaysAutoDl,
                }),
                child: const Text('Lưu'),
              ),
            ],
          );
        },
      ),
    );

    if (result == null) return;
    await widget.monitor.setRepoDisplayName(repoFullName, (result['name'] ?? '').toString());
    await widget.monitor.setRepoGeminiChatUrl(repoFullName, (result['url'] ?? '').toString());
    await widget.monitor.setRepoGeminiAutoDownload(repoFullName, result['autoDl'] == true);
    if (!mounted) return;
    final shown = widget.monitor.displayNameFor(repoFullName);
    final hasUrl = widget.monitor.geminiChatUrlFor(repoFullName) != null;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(hasUrl ? 'Đã lưu "$shown" & link chat Gemini' : 'Đã lưu cấu hình "$shown"'),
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

  Future<void> _sendErrorToGemini(WorkflowRunInfo run) async {
    final report = await widget.monitor.fetchFailedRunReport(run);
    await Clipboard.setData(ClipboardData(text: report.aiReadyPrompt));
    final chatUrl = widget.monitor.geminiChatUrlFor(run.repoFullName) ?? 'https://gemini.google.com/app';
    widget.onSwitchToGemini?.call();
    final ok = await widget.monitor.nativeBridge.sendErrorToGeminiTab(
      url: chatUrl,
      prompt: report.aiReadyPrompt,
      autoDownloadZip: widget.monitor.autoFixWithGemini,
    );
    if (!ok) {
      await widget.monitor.nativeBridge.openGeminiWebView(
        url: chatUrl,
        prompt: report.aiReadyPrompt,
        autoSend: true,
      );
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent;
    final Color titleColor;
    final IconData statusIcon;
    final String statusLabel;
    final progressEst = run.isRunning
        ? widget.monitor.estimateBuildProgress(item.repoFullName, run)
        : null;

    if (run.isRunning) {
      final isQueued = run.status == 'queued';
      accent = isQueued ? const Color(0xFF06B6D4) : const Color(0xFF3B82F6);
      titleColor = isQueued
          ? (isDark ? const Color(0xFF67E8F9) : const Color(0xFF0E7490))
          : (isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8));
      statusIcon = isQueued ? Icons.schedule_rounded : Icons.sync;
      final baseLabel = isQueued ? 'Chờ build' : 'Đang build';
      statusLabel = progressEst != null
          ? '$baseLabel ${progressEst.percent}% • ${progressEst.elapsedLabel}'
          : baseLabel;
    } else if (run.isSuccess) {
      accent = const Color(0xFF22C55E);
      titleColor = isDark ? const Color(0xFF7DD3FC) : const Color(0xFF0369A1);
      statusIcon = Icons.verified_rounded;
      statusLabel = 'Hoàn thành';
    } else if (run.isCancelled) {
      accent = const Color(0xFFF59E0B);
      titleColor = isDark ? const Color(0xFFFCD34D) : const Color(0xFFB45309);
      statusIcon = Icons.cancel_outlined;
      statusLabel = 'Đã hủy';
    } else {
      accent = const Color(0xFFEF4444);
      titleColor = isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C);
      statusIcon = Icons.error_rounded;
      statusLabel = 'Build lỗi';
    }

    final originalRepoName = item.repoFullName.split('/').last;
    final repoName = widget.monitor.displayNameFor(item.repoFullName);
    final isRenamed = widget.monitor.hasCustomDisplayName(item.repoFullName);
    final rel = item.latestRelease;
    final downloadAsset = rel?.primaryDownloadAsset;
    final loadingLatestErr = widget.monitor.isLoadingReport(run.id);

    final cardBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC);
    final historyBg = isDark ? const Color(0xFF0F172A) : const Color(0xFFEFF6FF);
    final borderColor = run.isSuccess
        ? (isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1))
        : accent.withAlpha(170);

    final versionText = (rel != null && rel.tagName.isNotEmpty) ? rel.tagName : '';
    final timeText = _formatTime(run.updatedAt ?? run.createdAt);
    final metaLine = run.isRunning
        ? statusLabel
        : [
            if (versionText.isNotEmpty) versionText,
            statusLabel,
            timeText,
          ].join(' • ');

    Widget? quickAction;
    final hasGeminiLink = widget.monitor.geminiChatUrlFor(item.repoFullName) != null;
    if (run.isFailure) {
      quickAction = Material(
        color: const Color(0xFFDC2626),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: loadingLatestErr
              ? null
              : () => hasGeminiLink ? _sendErrorToGemini(run) : _copyErrorForAi(run),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: loadingLatestErr
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Icon(
                      hasGeminiLink ? Icons.send_rounded : Icons.content_copy_rounded,
                      size: 17,
                      color: Colors.white,
                    ),
            ),
          ),
        ),
      );
    } else if (run.isCancelled) {
      final isRerunning = _rerunningIds.contains(run.id);
      quickAction = Material(
        color: const Color(0xFFF59E0B),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: isRerunning ? null : () => _rerunBuild(run),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: isRerunning
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF0F172A)),
                    )
                  : const Icon(Icons.replay_rounded, size: 18, color: Color(0xFF0F172A)),
            ),
          ),
        ),
      );
    } else if (downloadAsset != null) {
      quickAction = Material(
        color: const Color(0xFF38BDF8),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _copyDirectDownloadLink(downloadAsset),
          child: const SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: Icon(Icons.link_rounded, size: 19, color: Color(0xFF0F172A)),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        color: cardBg,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: borderColor,
            width: run.isSuccess ? 1.0 : 1.35,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.fromLTRB(14, 6, 10, 6),
            childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
            leading: run.isRunning
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.3, color: accent),
                  )
                : Icon(statusIcon, color: accent, size: 25),
            title: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        repoName,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15.5,
                          color: titleColor,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        metaLine,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: run.isRunning || run.isFailure || run.isCancelled ? FontWeight.w600 : FontWeight.w500,
                          color: run.isRunning
                              ? const Color(0xFF60A5FA)
                              : (run.isFailure
                                  ? const Color(0xFFF87171)
                                  : (run.isCancelled
                                      ? const Color(0xFFFBBF24)
                                      : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569)))),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (quickAction != null) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: run.isFailure ? (hasGeminiLink ? 'Gửi lỗi tới Gemini' : 'Copy lỗi cho AI') : (run.isCancelled ? 'Chạy lại build' : 'Copy link tải bản mới nhất'),
                    child: quickAction,
                  ),
                ],
              ],
            ),
            subtitle: progressEst != null
                ? Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progressEst.percent / 100.0,
                        minHeight: 4.5,
                        backgroundColor: accent.withAlpha(45),
                        valueColor: AlwaysStoppedAnimation<Color>(accent),
                      ),
                    ),
                  )
                : null,
            children: [
              // Distinct recessed history area so header surface & build history separate cleanly
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                decoration: BoxDecoration(
                  color: historyBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark ? const Color(0xFF263348) : const Color(0xFFCBD5E1),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            isRenamed
                                ? 'Lịch sử build (${item.recentRuns.length}) • $originalRepoName'
                                : 'Lịch sử build (${item.recentRuns.length})',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => _editDisplayName(item.repoFullName),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          ),
                          icon: const Icon(Icons.edit_outlined, size: 14),
                          label: Text(hasGeminiLink ? 'Cấu hình • Gemini' : 'Đổi tên / Gemini', style: const TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    for (final r in item.recentRuns)
                      _buildRecentRunItem(r, isLatest: r.id == item.latestRun.id),
                  ],
                ),
              ),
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
    } else if (r.isCancelled) {
      c = const Color(0xFFF59E0B);
      icon = Icons.cancel_outlined;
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
          color: ((r.isFailure || r.isCancelled) && isLatest) || r.isRunning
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
          if (r.isCancelled && isLatest) ...[
            const SizedBox(height: 8),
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
                    : const Icon(Icons.replay_rounded, size: 15),
                label: Text(
                  _rerunningIds.contains(r.id) ? 'Đang chạy lại...' : 'Chạy lại (Re-run)',
                  style: const TextStyle(fontSize: 12),
                ),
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
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: loadingLog ? null : () => _sendErrorToGemini(r),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 15),
                    label: const Text(
                      'Gửi tới Gemini',
                      style: TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _rerunningIds.contains(r.id) ? null : () => _rerunBuild(r),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: _rerunningIds.contains(r.id)
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.replay, size: 15),
                    label: Text(
                      _rerunningIds.contains(r.id) ? 'Đang chạy lại...' : 'Chạy lại',
                      style: const TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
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
