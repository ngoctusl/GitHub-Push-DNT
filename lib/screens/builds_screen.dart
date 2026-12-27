import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/models.dart';
import '../services/build_monitor_manager.dart';
import '../services/github_api_service.dart';
import '../services/native_bridge_service.dart';
import '../services/zip_auto_watcher_service.dart';

class BuildsScreen extends StatefulWidget {
  final GitHubApiService api;
  final BuildMonitorManager monitor;
  final NativeBridgeService nativeBridge;
  final ZipAutoWatcherService zipWatcher;
  final GitHubRepo? selectedRepo;
  final VoidCallback? onSwitchToGemini;

  const BuildsScreen({
    super.key,
    required this.api,
    required this.monitor,
    required this.nativeBridge,
    required this.zipWatcher,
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
  bool _isBulkCleaning = false;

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
    final savedKeep = widget.monitor.keepReleasesFor(repoFullName);
    bool autoPruneReleases = savedKeep >= 1;
    int keepReleases = savedKeep >= 1 ? savedKeep : 3;
    bool autoPruneArtifacts = widget.monitor.pruneArtifactsFor(repoFullName);
    bool autoMonitorFiles = widget.zipWatcher.isRepoAutoMonitorEnabled(repoFullName);
    bool cleaningNow = false;
    String? cleanupFeedback;

    final ctrl = TextEditingController(text: currentCustom);
    final urlCtrl = TextEditingController(text: currentGeminiUrl);

    final result = await showDialog<Map<String, dynamic>?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final isShareLink = urlCtrl.text.trim().toLowerCase().contains('share.gemini.google');
          final cs = Theme.of(ctx).colorScheme;
          return AlertDialog(
            title: const Text('Cấu hình dự án'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Tên gốc GitHub: $originalName',
                    style: TextStyle(fontSize: 12.5, color: cs.outline),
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
                        : 'Khi build lỗi, app sẽ mở đúng khung chat này trong Gemini WebView và tự điền + gửi báo cáo lỗi.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: isShareLink ? const Color(0xFFF59E0B) : cs.outline,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: autoMonitorFiles
                          ? const Color(0xFF22C55E).withValues(alpha: 0.10)
                          : cs.surfaceContainerHighest.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: autoMonitorFiles
                            ? const Color(0xFF22C55E).withValues(alpha: 0.45)
                            : cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.file_download_done_rounded,
                          size: 18,
                          color: autoMonitorFiles ? const Color(0xFF22C55E) : cs.outline,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Theo dõi & tự tải/đẩy file ZIP',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'Tắt nếu chỉ muốn theo dõi build mà không tự tải/đẩy ZIP cho dự án này',
                                style: TextStyle(fontSize: 10.5, color: Colors.grey),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: autoMonitorFiles,
                          onChanged: (v) => setDlgState(() => autoMonitorFiles = v),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.auto_delete_outlined, size: 17, color: Color(0xFF38BDF8)),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: Text(
                                'Tự xoá Release cũ khi build xong',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            Switch(
                              value: autoPruneReleases,
                              onChanged: (v) => setDlgState(() => autoPruneReleases = v),
                            ),
                          ],
                        ),
                        if (autoPruneReleases) ...[
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Text(
                                'Giữ lại mới nhất:',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                              const Spacer(),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: keepReleases > 1
                                    ? () => setDlgState(() => keepReleases--)
                                    : null,
                                icon: const Icon(Icons.remove_circle_outline, size: 20),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF0EA5E9).withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '$keepReleases bản',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF38BDF8),
                                  ),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: keepReleases < 50
                                    ? () => setDlgState(() => keepReleases++)
                                    : null,
                                icon: const Icon(Icons.add_circle_outline, size: 20),
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 6,
                            children: [1, 2, 3, 5].map((n) {
                              final selected = keepReleases == n;
                              return ChoiceChip(
                                label: Text('$n bản', style: const TextStyle(fontSize: 11.5)),
                                selected: selected,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => setDlgState(() => keepReleases = n),
                              );
                            }).toList(),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Icon(Icons.cleaning_services_outlined, size: 17, color: Color(0xFFF59E0B)),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: Text(
                                'Tự xoá Artifact (trừ lỗi) khi build xong',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            Switch(
                              value: autoPruneArtifacts,
                              onChanged: (v) => setDlgState(() => autoPruneArtifacts = v),
                            ),
                          ],
                        ),
                        Text(
                          'Xoá sạch file đã up lên upload-artifact để giải phóng bộ nhớ GitHub Actions, tự động giữ lại file/log thông báo lỗi.',
                          style: TextStyle(fontSize: 11, color: cs.outline),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              ),
                              onPressed: cleaningNow
                                  ? null
                                  : () async {
                                      setDlgState(() {
                                        cleaningNow = true;
                                        cleanupFeedback = null;
                                      });
                                      try {
                                        final delRel = await widget.monitor.pruneRepoReleasesNow(
                                          repoFullName,
                                          overrideKeep: keepReleases,
                                        );
                                        setDlgState(() {
                                          cleanupFeedback = delRel > 0
                                              ? 'Đã xoá $delRel Release cũ (giữ $keepReleases bản mới nhất).'
                                              : 'Release đã gọn (chỉ có <= $keepReleases bản).';
                                        });
                                      } catch (e) {
                                        setDlgState(() => cleanupFeedback = 'Lỗi dọn Release: $e');
                                      } finally {
                                        setDlgState(() => cleaningNow = false);
                                      }
                                    },
                              icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                              label: Text('Dọn Release ($keepReleases)', style: const TextStyle(fontSize: 11.5)),
                            ),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              ),
                              onPressed: cleaningNow
                                  ? null
                                  : () async {
                                      setDlgState(() {
                                        cleaningNow = true;
                                        cleanupFeedback = null;
                                      });
                                      try {
                                        final res = await widget.monitor.pruneRepoArtifactsNow(repoFullName);
                                        final mb = (res.freedBytes / (1024 * 1024)).toStringAsFixed(1);
                                        setDlgState(() {
                                          cleanupFeedback = res.deletedCount > 0
                                              ? 'Đã xoá ${res.deletedCount} Artifact (giải phóng $mb MB, giữ nguyên log lỗi).'
                                              : 'Không có Artifact nào cần xoá.';
                                        });
                                      } catch (e) {
                                        setDlgState(() => cleanupFeedback = 'Lỗi xoá Artifact: $e');
                                      } finally {
                                        setDlgState(() => cleaningNow = false);
                                      }
                                    },
                              icon: const Icon(Icons.cleaning_services_rounded, size: 15),
                              label: const Text('Xoá Artifact ngay', style: TextStyle(fontSize: 11.5)),
                            ),
                          ],
                        ),
                        if (cleaningNow)
                          const Padding(
                            padding: EdgeInsets.only(top: 6),
                            child: LinearProgressIndicator(minHeight: 2.5),
                          ),
                        if (cleanupFeedback != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              cleanupFeedback!,
                              style: const TextStyle(fontSize: 11.5, color: Color(0xFF4ADE80)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, {
                  'name': '',
                  'url': '',
                  'keepReleases': 3,
                  'pruneArtifacts': false,
                  'autoMonitorFiles': true,
                }),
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
                  'keepReleases': autoPruneReleases ? keepReleases : 0,
                  'pruneArtifacts': autoPruneArtifacts,
                  'autoMonitorFiles': autoMonitorFiles,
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
    await widget.monitor.setRepoKeepReleases(repoFullName, (result['keepReleases'] as int?) ?? 3);
    await widget.monitor.setRepoPruneArtifacts(repoFullName, result['pruneArtifacts'] == true);
    final wantMonitor = result['autoMonitorFiles'] != false;
    final monitorSaved = await widget.zipWatcher.setRepoAutoMonitor(repoFullName, wantMonitor);
    if (!monitorSaved && wantMonitor && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('Đã đủ 5/5 tab dự án tự tải ZIP — hãy tắt bớt 1 dự án trước.'),
        ),
      );
    }
    if (!mounted) return;
    final shown = widget.monitor.displayNameFor(repoFullName);
    final keepNow = widget.monitor.keepReleasesFor(repoFullName);
    final artNow = widget.monitor.pruneArtifactsFor(repoFullName);
    final summary = <String>[
      if (keepNow >= 1) 'giữ $keepNow Release',
      if (artNow) 'tự xoá Artifact',
    ];
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          summary.isNotEmpty
              ? 'Đã lưu "$shown" (${summary.join(', ')})'
              : 'Đã lưu cấu hình "$shown"',
        ),
        backgroundColor: const Color(0xFF15803D),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _bulkCleanupAllRepos() async {
    if (_isBulkCleaning) return;
    bool cleanReleases = true;
    bool cleanArtifacts = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Dọn tất cả dự án'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Quét toàn bộ ${widget.monitor.watchedRepos.length} dự án đang theo dõi:',
                style: TextStyle(fontSize: 13, color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cleanReleases,
                onChanged: (v) => setDlgState(() => cleanReleases = v == true),
                title: const Text('Dọn Release cũ theo cấu hình từng dự án', style: TextStyle(fontSize: 13)),
                subtitle: const Text('Mặc định giữ 3 bản mới nhất (tôn trọng mức riêng của từng dự án)', style: TextStyle(fontSize: 11.5)),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: cleanArtifacts,
                onChanged: (v) => setDlgState(() => cleanArtifacts = v == true),
                title: const Text('Xoá sạch Artifact (trừ file/log lỗi)', style: TextStyle(fontSize: 13)),
                subtitle: const Text('Giải phóng bộ nhớ GitHub Actions, giữ nguyên lịch sử & log lỗi', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Hủy'),
            ),
            FilledButton.icon(
              onPressed: (cleanReleases || cleanArtifacts)
                  ? () => Navigator.pop(ctx, true)
                  : null,
              icon: const Icon(Icons.cleaning_services_rounded, size: 17),
              label: const Text('Dọn ngay'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _isBulkCleaning = true);
    try {
      final res = await widget.monitor.pruneAllReposNow(
        pruneReleases: cleanReleases,
        pruneArtifacts: cleanArtifacts,
      );
      if (!mounted) return;
      final mb = (res.freedBytes / (1024 * 1024)).toStringAsFixed(1);
      final msg = (res.deletedReleases > 0 || res.deletedArtifacts > 0)
          ? 'Đã dọn ${res.deletedReleases} Release cũ & ${res.deletedArtifacts} Artifact ($mb MB) trên ${res.cleanedRepos} dự án.'
          : 'Tất cả dự án đã gọn, không có Release cũ hay Artifact cần xoá.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: const Color(0xFF15803D),
          duration: const Duration(seconds: 4),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Lỗi khi dọn: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    } finally {
      if (mounted) setState(() => _isBulkCleaning = false);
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

  static String _cleanCommitTitle(String raw) {
    final first = raw.split('\n').first.trim();
    final cleaned = first
        .replaceFirst(
          RegExp(r'^(?:Tự động cập nhật|Cập nhật từ|Cập nhật)\s+', caseSensitive: false),
          '',
        )
        .trim();
    return cleaned.isNotEmpty ? cleaned : first;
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

  Widget _statPill(String label, int count, Color color, String filterKey) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final active = _filter == filterKey;
    return Expanded(
      child: Material(
        color: color.withValues(alpha: active ? (isDark ? 0.24 : 0.16) : (isDark ? 0.10 : 0.07)),
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: () => setState(() => _filter = active ? 'all' : filterKey),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: active
                    ? color.withValues(alpha: 0.75)
                    : color.withValues(alpha: isDark ? 0.22 : 0.16),
                width: active ? 1.4 : 1.0,
              ),
            ),
            child: Column(
              children: [
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                    color: color,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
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
        final watched = widget.monitor.watchedRepos;

        // Build 1 entry per watched repo once fetched (or if actively pre-building),
        // preventing false "Chưa có build" flashes on cold start before GitHub responds.
        final repoEntries = <_ProjectOverview>[];
        for (final repoFullName in watched) {
          final fetched = widget.monitor.hasFetchedRuns(repoFullName);
          final hasPreBuild = widget.monitor.preBuildFor(repoFullName) != null;
          if (!fetched && !hasPreBuild) continue;
          final repoRuns = widget.monitor.runsForRepo(repoFullName);
          repoEntries.add(
            _ProjectOverview(
              repoFullName: repoFullName,
              latestRun: repoRuns.isNotEmpty ? repoRuns.first : null,
              recentRuns: repoRuns,
              latestRelease: widget.monitor.latestReleaseFor(repoFullName),
            ),
          );
        }
        final isInitialLoading = repoEntries.isEmpty && watched.isNotEmpty;

        bool isEntryActive(_ProjectOverview e) =>
            (e.latestRun?.isRunning ?? false) || widget.monitor.preBuildFor(e.repoFullName) != null;

        repoEntries.sort((a, b) {
          final aActive = isEntryActive(a);
          final bActive = isEntryActive(b);
          if (aActive != bActive) {
            return aActive ? -1 : 1;
          }
          final ta = a.latestRun?.updatedAt ??
              a.latestRun?.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final tb = b.latestRun?.updatedAt ??
              b.latestRun?.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final cmp = tb.compareTo(ta);
          if (cmp != 0) return cmp;
          return a.repoFullName.toLowerCase().compareTo(b.repoFullName.toLowerCase());
        });

        final runningCount = repoEntries.where(isEntryActive).length;
        final successCount = repoEntries.where((e) => !isEntryActive(e) && (e.latestRun?.isSuccess ?? false)).length;
        final failureCount = repoEntries.where((e) => !isEntryActive(e) && (e.latestRun?.isFailure ?? false)).length;

        final filtered = repoEntries.where((e) {
          if (_filter == 'running') return isEntryActive(e);
          if (_filter == 'success') return !isEntryActive(e) && (e.latestRun?.isSuccess ?? false);
          if (_filter == 'failure') return !isEntryActive(e) && (e.latestRun?.isFailure ?? false);
          return true;
        }).toList();

        final heroAccent = runningCount > 0 ? const Color(0xFF38BDF8) : const Color(0xFF22C55E);

        return RefreshIndicator(
          onRefresh: () => widget.monitor.refreshAll(silentFirstLoad: false),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            children: [
              // Elevated overview hero card
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isDark
                        ? [
                            heroAccent.withValues(alpha: 0.12),
                            const Color(0xFF111827),
                          ]
                        : [
                            heroAccent.withValues(alpha: 0.08),
                            Colors.white,
                          ],
                  ),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: runningCount > 0
                        ? heroAccent.withValues(alpha: 0.35)
                        : Theme.of(context).dividerColor,
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: heroAccent.withValues(alpha: isDark ? 0.18 : 0.14),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: heroAccent.withValues(alpha: 0.3)),
                          ),
                          child: Icon(
                            runningCount > 0 ? Icons.sensors_rounded : Icons.layers_rounded,
                            size: 21,
                            color: heroAccent,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                runningCount > 0
                                    ? 'Đang build $runningCount dự án'
                                    : 'Theo dõi ${watched.length} dự án',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15.5,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Chạm dự án để xem lịch sử • Chạm ô số để lọc nhanh',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Material(
                          color: const Color(0xFFF59E0B).withValues(alpha: isDark ? 0.16 : 0.12),
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: _isBulkCleaning ? null : _bulkCleanupAllRepos,
                            child: Tooltip(
                              message: 'Dọn Release cũ & Artifact tất cả dự án',
                              child: SizedBox(
                                width: 36,
                                height: 36,
                                child: _isBulkCleaning
                                    ? const Padding(
                                        padding: EdgeInsets.all(9),
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFF59E0B),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.cleaning_services_rounded,
                                        size: 18,
                                        color: Color(0xFFF59E0B),
                                      ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Material(
                          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: isDark ? 0.6 : 0.7),
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => widget.monitor.refreshAll(silentFirstLoad: false),
                            child: const SizedBox(
                              width: 38,
                              height: 38,
                              child: Icon(Icons.refresh_rounded, size: 20),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _statPill('Đang build', runningCount, const Color(0xFF38BDF8), 'running'),
                        const SizedBox(width: 8),
                        _statPill('Thành công', successCount, const Color(0xFF22C55E), 'success'),
                        const SizedBox(width: 8),
                        _statPill('Bị lỗi', failureCount, const Color(0xFFEF4444), 'failure'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Sleek pill filter bar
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
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 44, horizontal: 20),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardTheme.color,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Column(
                    children: [
                      if (isInitialLoading) ...[
                        SizedBox(
                          width: 30,
                          height: 30,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.8,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Đang đồng bộ ${watched.length} dự án...',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Đang tải trạng thái build mới nhất từ GitHub.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ] else ...[
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.rocket_launch_rounded,
                            size: 32,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Chưa có dự án nào phù hợp bộ lọc',
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Mỗi dự án hiển thị trạng thái mới nhất; chạm vào thẻ để xem lịch sử build.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selected = _filter == key;
    final primary = Theme.of(context).colorScheme.primary;

    return InkWell(
      borderRadius: BorderRadius.circular(99),
      onTap: () => setState(() => _filter = key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7.5),
        decoration: BoxDecoration(
          color: selected
              ? primary
              : (isDark ? const Color(0xFF111827) : Colors.white),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: selected ? primary : Theme.of(context).dividerColor,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            color: selected
                ? Theme.of(context).colorScheme.onPrimary
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildExpandableProjectCard(_ProjectOverview item) {
    final run = item.latestRun;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color accent;
    final IconData statusIcon;
    final String statusLabel;
    final isRunRunning = run != null && run.isRunning;
    final preBuild = isRunRunning ? null : widget.monitor.preBuildFor(item.repoFullName);
    final isActive = isRunRunning || preBuild != null;
    final progressEst = isRunRunning
        ? widget.monitor.estimateBuildProgress(item.repoFullName, run)
        : null;
    final double? activeProgressRatio = progressEst != null
        ? (progressEst.percent / 100.0).clamp(0.03, 1.0)
        : (preBuild != null ? (preBuild.percent / 100.0).clamp(0.03, 1.0) : null);

    String activeVersionText = '';
    if (isRunRunning) {
      activeVersionText = widget.monitor.targetVersionForRun(run) ?? '#${run.runNumber}';
    } else if (preBuild != null && (preBuild.targetVersion ?? '').trim().isNotEmpty) {
      final tv = preBuild.targetVersion!.trim();
      activeVersionText = tv.startsWith('v') || tv.startsWith('V') ? tv : 'v$tv';
    }

    if (isRunRunning) {
      final isQueued = run.status == 'queued';
      accent = isQueued ? const Color(0xFF06B6D4) : const Color(0xFF38BDF8);
      statusIcon = isQueued ? Icons.schedule_rounded : Icons.sync_rounded;
      final baseLabel = isQueued ? 'Chờ $activeVersionText' : 'Build $activeVersionText';
      statusLabel = progressEst != null
          ? '$baseLabel • ${progressEst.percent}% • ${progressEst.remainingLabel}'
          : baseLabel;
    } else if (preBuild != null) {
      accent = const Color(0xFF06B6D4);
      statusIcon = Icons.cloud_upload_rounded;
      final preTitle = activeVersionText.isNotEmpty ? 'Build $activeVersionText' : preBuild.label;
      statusLabel = '$preTitle • ${preBuild.elapsedLabel}';
    } else if (run == null) {
      accent = const Color(0xFF94A3B8);
      statusIcon = Icons.folder_open_rounded;
      statusLabel = 'Chưa có build';
    } else if (run.isSuccess) {
      accent = const Color(0xFF22C55E);
      statusIcon = Icons.verified_rounded;
      statusLabel = 'Hoàn thành';
    } else if (run.isCancelled) {
      accent = const Color(0xFFF59E0B);
      statusIcon = Icons.cancel_rounded;
      statusLabel = 'Đã hủy';
    } else {
      accent = const Color(0xFFEF4444);
      statusIcon = Icons.error_rounded;
      statusLabel = 'Build lỗi';
    }

    final originalRepoName = item.repoFullName.split('/').last;
    final repoName = widget.monitor.displayNameFor(item.repoFullName);
    final isRenamed = widget.monitor.hasCustomDisplayName(item.repoFullName);
    final rel = item.latestRelease;
    final downloadAsset = rel?.primaryDownloadAsset;
    final loadingLatestErr = run != null && widget.monitor.isLoadingReport(run.id);

    final cardBg = isDark ? const Color(0xFF111827) : Colors.white;
    final historyBg = isDark ? const Color(0xFF0B1120) : const Color(0xFFF8FAFC);
    final isNeutralBorder = !isActive && (run == null || run.isSuccess);
    final borderColor = isNeutralBorder
        ? Theme.of(context).dividerColor
        : accent.withValues(alpha: isDark ? 0.55 : 0.45);

    final versionText = (rel != null && rel.tagName.isNotEmpty) ? rel.tagName : '';
    final displayVersionText = isActive ? '' : versionText;
    final timeText = run != null ? _formatTime(run.updatedAt ?? run.createdAt) : '';

    Widget? quickAction;
    final hasGeminiLink = widget.monitor.geminiChatUrlFor(item.repoFullName) != null;
    if (run != null && run.isFailure) {
      quickAction = Material(
        color: const Color(0xFFEF4444),
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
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
                      size: 16,
                      color: Colors.white,
                    ),
            ),
          ),
        ),
      );
    } else if (run != null && run.isCancelled) {
      final isRerunning = _rerunningIds.contains(run.id);
      quickAction = Material(
        color: const Color(0xFFF59E0B),
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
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
                  : const Icon(Icons.replay_rounded, size: 17, color: Color(0xFF0F172A)),
            ),
          ),
        ),
      );
    } else if (downloadAsset != null) {
      quickAction = Material(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(11),
        child: InkWell(
          borderRadius: BorderRadius.circular(11),
          onTap: () => _copyDirectDownloadLink(downloadAsset),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: Icon(
                Icons.link_rounded,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        color: cardBg,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: borderColor,
            width: isNeutralBorder ? 1.0 : 1.35,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
            childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            leading: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: isDark ? 0.16 : 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Center(
                child: isActive
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.3, color: accent),
                      )
                    : Icon(statusIcon, color: accent, size: 21),
              ),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        repoName,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15.5,
                          letterSpacing: -0.2,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: isDark ? 0.18 : 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              statusLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: accent,
                              ),
                            ),
                          ),
                          if (displayVersionText.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: isActive
                                    ? accent.withValues(alpha: isDark ? 0.16 : 0.10)
                                    : Theme.of(context)
                                        .colorScheme
                                        .surfaceContainerHighest
                                        .withValues(alpha: isDark ? 0.7 : 0.65),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                displayVersionText,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
                                  color: isActive
                                      ? accent
                                      : Theme.of(context).colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          if (!isActive && timeText.isNotEmpty)
                            Text(
                              timeText,
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (quickAction != null) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: (run?.isFailure ?? false)
                        ? (hasGeminiLink ? 'Gửi lỗi tới Gemini' : 'Copy lỗi cho AI')
                        : ((run?.isCancelled ?? false) ? 'Chạy lại build' : 'Copy link tải bản mới nhất'),
                    child: quickAction,
                  ),
                ],
              ],
            ),
            subtitle: activeProgressRatio != null
                ? Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: activeProgressRatio,
                        minHeight: 5.5,
                        backgroundColor: accent.withValues(alpha: 0.18),
                        valueColor: AlwaysStoppedAnimation<Color>(accent),
                      ),
                    ),
                  )
                : null,
            children: [
              // Clean recessed history panel
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                decoration: BoxDecoration(
                  color: historyBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Theme.of(context).dividerColor.withValues(alpha: 0.85),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Lịch sử build (${item.recentRuns.length})',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: Theme.of(context).colorScheme.onSurface,
                                ),
                              ),
                              if (isRenamed)
                                Text(
                                  originalRepoName,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Material(
                          color: Theme.of(context).colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                          borderRadius: BorderRadius.circular(99),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(99),
                            onTap: () => _editDisplayName(item.repoFullName),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    hasGeminiLink ? Icons.auto_awesome_rounded : Icons.tune_rounded,
                                    size: 13.5,
                                    color: Theme.of(context).colorScheme.primary,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    hasGeminiLink ? 'Cấu hình • Gemini' : 'Cấu hình',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Builder(
                      builder: (_) {
                        if (!widget.monitor.hasReleasesLoaded(item.repoFullName)) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            widget.monitor.ensureReleasesLoaded(item.repoFullName);
                          });
                        }
                        if (item.recentRuns.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              'Chưa có lần chạy GitHub Actions nào.',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          );
                        }
                        return Column(
                          children: [
                            for (final r in item.recentRuns)
                              _buildRecentRunItem(
                                r,
                                isLatest: item.latestRun != null && r.id == item.latestRun!.id,
                              ),
                          ],
                        );
                      },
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

  Widget _buildRecentRunItem(WorkflowRunInfo r, {required bool isLatest}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color c;
    final IconData icon;
    if (r.isRunning) {
      c = const Color(0xFF38BDF8);
      icon = Icons.sync_rounded;
    } else if (r.isSuccess) {
      c = const Color(0xFF22C55E);
      icon = Icons.check_circle_outline_rounded;
    } else if (r.isCancelled) {
      c = const Color(0xFFF59E0B);
      icon = Icons.cancel_outlined;
    } else {
      c = const Color(0xFFEF4444);
      icon = Icons.error_outline_rounded;
    }
    final loadingLog = widget.monitor.isLoadingReport(r.id);
    final highlight = ((r.isFailure || r.isCancelled) && isLatest) || r.isRunning;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF131C2E) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: highlight ? c.withValues(alpha: 0.5) : Theme.of(context).dividerColor,
        ),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 3.5,
              decoration: BoxDecoration(
                color: c.withValues(alpha: highlight ? 0.95 : 0.45),
                borderRadius: const BorderRadius.horizontal(left: Radius.circular(12)),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (r.isRunning)
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: c),
                          )
                        else
                          Icon(icon, size: 16, color: c),
                        const SizedBox(width: 6),
                        Text(
                          '#${r.runNumber}',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                            color: r.isSuccess
                                ? Theme.of(context).colorScheme.onSurfaceVariant
                                : c,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _cleanCommitTitle(r.commitMessage),
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _formatTime(r.updatedAt ?? r.createdAt),
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        if (r.isSuccess &&
                            !isLatest &&
                            widget.monitor.hasReleasesLoaded(r.repoFullName) &&
                            widget.monitor.cachedDownloadAssetForRun(r) != null) ...[
                          const SizedBox(width: 4),
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              tooltip: 'Copy link tải bản này',
                              onPressed: _copyingOldLinkIds.contains(r.id)
                                  ? null
                                  : () => _copyOldRunDownloadLink(r),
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
                        if (r.isFailure && !isLatest) ...[
                          const SizedBox(width: 4),
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: IconButton(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              tooltip: 'Copy lỗi bản này cho AI',
                              onPressed: loadingLog ? null : () => _copyErrorForAi(r),
                              icon: loadingLog
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: Color(0xFFEF4444),
                                      ),
                                    )
                                  : const Icon(
                                      Icons.content_copy_rounded,
                                      size: 16,
                                      color: Color(0xFFEF4444),
                                    ),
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
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.stop_circle_outlined, size: 15),
                          label: const Text('Hủy build', style: TextStyle(fontSize: 12)),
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
                            padding: const EdgeInsets.symmetric(vertical: 7),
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
                                backgroundColor: const Color(0xFFEF4444),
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
                                  : const Icon(Icons.content_copy_rounded, size: 15),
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
                              icon: const Icon(Icons.terminal_rounded, size: 15),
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
                                  : const Icon(Icons.replay_rounded, size: 15),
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
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectOverview {
  final String repoFullName;
  final WorkflowRunInfo? latestRun;
  final List<WorkflowRunInfo> recentRuns;
  final ReleaseInfo? latestRelease;

  const _ProjectOverview({
    required this.repoFullName,
    required this.latestRun,
    required this.recentRuns,
    required this.latestRelease,
  });
}
