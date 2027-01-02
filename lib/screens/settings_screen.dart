import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/app_version.dart';
import '../core/models.dart';
import '../services/app_updater_service.dart';
import '../services/build_monitor_manager.dart';
import '../services/local_kotlin_builder_service.dart';
import '../services/native_bridge_service.dart';
import '../services/zip_auto_watcher_service.dart';

class SettingsScreen extends StatefulWidget {
  final GitHubUser? currentUser;
  final String currentToken;
  final List<GitHubRepo> repos;
  final BuildMonitorManager monitor;
  final AppUpdaterService updater;
  final ZipAutoWatcherService zipWatcher;
  final LocalKotlinBuilderService localBuilder;
  final NativeBridgeService nativeBridge;
  final Future<void> Function(String token) onSaveToken;
  final Future<void> Function() onLogout;

  const SettingsScreen({
    super.key,
    required this.currentUser,
    required this.currentToken,
    required this.repos,
    required this.monitor,
    required this.updater,
    required this.zipWatcher,
    required this.localBuilder,
    required this.nativeBridge,
    required this.onSaveToken,
    required this.onLogout,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  static const String _githubNewTokenUrl =
      'https://github.com/settings/tokens/new?description=GitHub-Push-DNT&scopes=repo,workflow,delete_repo';

  late final TextEditingController _tokenCtrl;
  bool _obscureToken = true;
  bool _savingToken = false;
  bool _waitingForBrowserToken = false;
  bool _accountExpanded = false;
  bool _permNotif = false;
  bool _permStorage = false;
  bool _permInstall = false;
  bool _permBattery = false;
  bool _permOverlay = false;
  String _deviceLabel = 'Android';
  String _networkPolicy = 'any';
  String _currentNetType = 'any';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tokenCtrl = TextEditingController(text: widget.currentToken);
    _accountExpanded = widget.currentUser == null;
    _refreshSystemPermissions();
  }

  Future<void> _refreshSystemPermissions() async {
    final notif = await widget.nativeBridge.hasNotificationPermission();
    final storage = await widget.nativeBridge.hasStoragePermission();
    final install = await widget.nativeBridge.hasInstallPermission();
    final battery = await widget.nativeBridge.hasBatteryOptimizationIgnored();
    final overlay = await widget.nativeBridge.hasOverlayPermission();
    final brand = await widget.nativeBridge.getDeviceBrandLabel();
    final netPolicy = await widget.monitor.storage.getNetworkPolicy();
    final netType = await widget.nativeBridge.getNetworkType();
    if (!mounted) return;
    setState(() {
      _permNotif = notif;
      _permStorage = storage;
      _permInstall = install;
      _permBattery = battery;
      _permOverlay = overlay;
      _deviceLabel = brand;
      _networkPolicy = netPolicy;
      _currentNetType = netType;
    });
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentToken != widget.currentToken && _tokenCtrl.text != widget.currentToken) {
      _tokenCtrl.text = widget.currentToken;
    }
    if (oldWidget.currentUser != null && widget.currentUser == null) {
      _accountExpanded = true;
    } else if (oldWidget.currentUser == null && widget.currentUser != null) {
      _accountExpanded = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tokenCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.zipWatcher.refreshPermission();
      _refreshSystemPermissions();
      if (_waitingForBrowserToken && !_savingToken) {
        _tryAutoConnectFromClipboard();
      }
    }
  }

  bool _looksLikeGitHubToken(String text) {
    final t = text.trim();
    return t.startsWith('ghp_') || t.startsWith('github_pat_') || t.startsWith('gho_');
  }

  Future<void> _openGitHubLoginForToken() async {
    setState(() => _waitingForBrowserToken = true);
    final opened = await widget.nativeBridge.openExternalUrl(_githubNewTokenUrl);
    if (!opened && mounted) {
      setState(() {
        _waitingForBrowserToken = false;
        _accountExpanded = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Không mở được trình duyệt trên máy.'),
          backgroundColor: Color(0xFFB91C1C),
        ),
      );
    }
  }

  Future<void> _tryAutoConnectFromClipboard({bool manualTrigger = false}) async {
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final raw = (clip?.text ?? '').trim();
      if (_looksLikeGitHubToken(raw)) {
        if (!mounted) return;
        setState(() {
          _waitingForBrowserToken = false;
          _tokenCtrl.text = raw;
        });
        await _submitToken(autoDetected: true);
      } else if (manualTrigger && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Bộ nhớ tạm chưa có mã GitHub (bắt đầu bằng ghp_...).'),
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _submitToken({bool autoDetected = false}) async {
    final token = _tokenCtrl.text.trim();
    if (token.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Vui lòng dán GitHub Personal Access Token.')),
      );
      return;
    }
    setState(() => _savingToken = true);
    try {
      await widget.onSaveToken(token);
      if (!mounted) return;
      setState(() => _waitingForBrowserToken = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            autoDetected
                ? 'Đã tự động nhận mã từ GitHub và kết nối thành công!'
                : 'Kết nối GitHub thành công!',
          ),
          backgroundColor: const Color(0xFF15803D),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Mã không hợp lệ hoặc mất mạng: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    } finally {
      if (mounted) setState(() => _savingToken = false);
    }
  }

  Future<void> _confirmLogout() async {
    final login = widget.currentUser?.login ?? '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Đăng xuất tài khoản GitHub?'),
        content: Text(
          'Bạn chắc chắn muốn ngắt kết nối tài khoản${login.isNotEmpty ? ' @$login' : ''}?\n'
          'Ứng dụng sẽ tạm dừng đẩy code và theo dõi dự án cho đến khi bạn kết nối lại.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB91C1C)),
            child: const Text('Đăng xuất'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.onLogout();
    }
  }

  Future<void> _pickWatchFolder() async {
    final selectedDir = await FilePicker.platform.getDirectoryPath();
    if (selectedDir != null && selectedDir.isNotEmpty) {
      await widget.zipWatcher.setWatchFolder(selectedDir);
    }
  }

  Future<void> _runManualOldZipCleanup() async {
    final res = await widget.zipWatcher.cleanupOldZips();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          res.deletedCount > 0
              ? 'Đã xóa ${res.deletedCount} bản ZIP cũ, giữ lại bản mới nhất của từng dự án.'
              : 'Không có bản ZIP cũ hơn nào cần xóa.',
        ),
      ),
    );
  }

  Future<void> _showCustomMaxZipSizeDialog() async {
    final current = widget.zipWatcher.maxZipSizeMb;
    final ctrl = TextEditingController(text: current <= 0 ? '0' : '$current');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cài dung lượng ZIP tối đa'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: ctrl,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                labelText: 'Dung lượng tối đa (MB)',
                hintText: 'Nhập 0 để không giới hạn',
                suffixText: 'MB',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Nhập 0 nếu muốn không giới hạn dung lượng. File ZIP vượt quá mức này sẽ bị bỏ qua khi tự quét.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Lưu')),
        ],
      ),
    );
    if (ok == true) {
      final parsed = int.tryParse(ctrl.text.trim()) ?? 200;
      await widget.zipWatcher.setMaxZipSizeMb(parsed);
    }
  }

  Future<void> _showAddZipRuleDialog({
    String? initialKeyword,
    String? initialRepoFullName,
  }) async {
    if (widget.repos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Hãy kết nối GitHub để tải danh sách dự án trước.')),
      );
      return;
    }
    final isEdit = initialKeyword != null;
    GitHubRepo selectedRepo = widget.repos.first;
    if (initialRepoFullName != null && initialRepoFullName.trim().isNotEmpty) {
      final targetLower = initialRepoFullName.trim().toLowerCase();
      for (final r in widget.repos) {
        if (r.fullName.trim().toLowerCase() == targetLower) {
          selectedRepo = r;
          break;
        }
      }
    }
    final kwCtrl = TextEditingController(
      text: isEdit ? initialKeyword : selectedRepo.name,
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(isEdit ? 'Sửa quy tắc canh tên ZIP' : 'Thêm quy tắc canh tên ZIP'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<GitHubRepo>(
                value: selectedRepo,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Chọn dự án (Repository)',
                  border: OutlineInputBorder(),
                ),
                items: widget.repos
                    .map((r) => DropdownMenuItem(
                          value: r,
                          child: Text(r.name, overflow: TextOverflow.ellipsis),
                        ))
                    .toList(),
                onChanged: (r) {
                  if (r != null) {
                    final prevName = selectedRepo.name;
                    setDlgState(() {
                      selectedRepo = r;
                      if (!isEdit || kwCtrl.text.trim().isEmpty || kwCtrl.text.trim() == prevName) {
                        kwCtrl.text = r.name;
                      }
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: kwCtrl,
                decoration: const InputDecoration(
                  labelText: 'Từ khóa trong tên file ZIP',
                  hintText: 'VD: VnEdu-Tools hoặc Form-Timer',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Bất kỳ file ZIP nào chứa từ khóa này (không phân biệt hoa/thường/dấu) sẽ khớp thẳng vào Repo trên.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isEdit ? 'Cập nhật' : 'Lưu quy tắc'),
            ),
          ],
        ),
      ),
    );

    if (ok == true && kwCtrl.text.trim().isNotEmpty) {
      if (isEdit) {
        await widget.zipWatcher.updateRepoRule(
          initialKeyword,
          kwCtrl.text.trim(),
          selectedRepo.fullName,
        );
      } else {
        await widget.zipWatcher.addRepoRule(kwCtrl.text.trim(), selectedRepo.fullName);
      }
    }
  }

  Widget _maxZipChip(ZipAutoWatcherService w, int mb, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: w.maxZipSizeMb == mb,
      onSelected: (_) => w.setMaxZipSizeMb(mb),
    );
  }

  Widget _permissionRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool granted,
    required Future<void> Function() onRequest,
  }) {
    final color = granted ? const Color(0xFF16A34A) : const Color(0xFFD97706);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: color, size: 22),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 11.5)),
      trailing: granted
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF16A34A).withAlpha(24),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Text(
                'Đã cấp',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF16A34A)),
              ),
            )
          : FilledButton.tonal(
              onPressed: () async {
                await onRequest();
                await Future.delayed(const Duration(milliseconds: 300));
                await _refreshSystemPermissions();
              },
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Cấp quyền', style: TextStyle(fontSize: 12)),
            ),
    );
  }

  Widget _localStatusChip(String label, bool ok) {
    final c = ok ? const Color(0xFF16A34A) : const Color(0xFFD97706);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c.withAlpha(24),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: c.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.schedule_rounded, size: 13, color: c),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalKotlinBuilderCard() {
    return AnimatedBuilder(
      animation: widget.localBuilder,
      builder: (context, _) {
        final lb = widget.localBuilder;
        final st = lb.envStatus;
        final cs = Theme.of(context).colorScheme;
        return Card(
          elevation: 0,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: st.isFullyReady && lb.enabled
                  ? const Color(0xFF16A34A).withAlpha(110)
                  : Theme.of(context).dividerColor,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0EA5E9).withAlpha(26),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.bolt_rounded,
                        size: 20,
                        color: Color(0xFF0EA5E9),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Build Kotlin siêu tốc trên điện thoại',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            st.detail,
                            style: TextStyle(
                              fontSize: 12,
                              color: st.isFullyReady
                                  ? const Color(0xFF16A34A)
                                  : cs.onSurfaceVariant,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: lb.enabled,
                      onChanged: (v) => lb.setEnabled(v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Tự nhận diện ZIP thuần Kotlin → build tăng dần trên máy (~15–45s qua Termux) → cài APK ngay & tự đẩy code [skip ci] + upload APK lên GitHub Release. App Flutter vẫn tự động dùng GitHub Actions.',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, height: 1.35),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _localStatusChip(
                      st.termuxInstalled ? 'Termux: Đã cài' : 'Termux: Chưa cài',
                      st.termuxInstalled,
                    ),
                    _localStatusChip(
                      st.runCommandGranted ? 'RUN_COMMAND: Đã cấp' : 'RUN_COMMAND: Chưa cấp',
                      st.runCommandGranted,
                    ),
                    _localStatusChip(
                      st.envReady ? 'JDK 17 + SDK: Sẵn sàng' : 'JDK 17 + SDK: Chưa cài',
                      st.envReady,
                    ),
                  ],
                ),
                if (lb.enabled) ...[
                  const SizedBox(height: 6),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Tự mở cài đặt APK ngay khi build xong',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    value: lb.autoInstallApk,
                    onChanged: (v) => lb.setAutoInstallApk(v),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (st.termuxInstalled && !st.runCommandGranted)
                      FilledButton.tonalIcon(
                        onPressed: () async {
                          await widget.nativeBridge.requestTermuxRunCommandPermission();
                          await Future.delayed(const Duration(milliseconds: 400));
                          await lb.refreshEnvStatus();
                        },
                        icon: const Icon(Icons.security_rounded, size: 16),
                        label: const Text('Cấp quyền Termux', style: TextStyle(fontSize: 12)),
                      ),
                    FilledButton.icon(
                      onPressed: () async {
                        await lb.ensureBuilderScriptsOnDisk();
                        await Clipboard.setData(
                          const ClipboardData(
                            text: LocalKotlinBuilderService.oneLineTermuxSetupCommand,
                          ),
                        );
                        final opened = await widget.nativeBridge.openTermuxApp();
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              opened
                                  ? 'Đã copy lệnh cài! Trong Termux, ấn giữ → Paste → Enter để cài tự động.'
                                  : 'Đã copy lệnh cài! Hãy cài Termux từ F-Droid trước, rồi dán lệnh vào Termux.',
                            ),
                            backgroundColor: const Color(0xFF0284C7),
                            duration: const Duration(seconds: 5),
                          ),
                        );
                      },
                      icon: const Icon(Icons.terminal_rounded, size: 16),
                      label: const Text(
                        'Copy lệnh cài & Mở Termux',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    if (st.isFullyReady)
                      FilledButton.tonalIcon(
                        onPressed: () async {
                          await lb.ensureBuilderScriptsOnDisk();
                          await Clipboard.setData(
                            const ClipboardData(
                              text: 'bash /sdcard/Download/DNT_Builder/dnt_daemon.sh',
                            ),
                          );
                          await widget.nativeBridge.openTermuxApp();
                          if (!mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Đã copy lệnh Daemon! Dán vào Termux + Enter (không lo HyperOS chặn chạy nền).',
                              ),
                              backgroundColor: Color(0xFF0284C7),
                              duration: Duration(seconds: 5),
                            ),
                          );
                        },
                        icon: const Icon(Icons.play_arrow_rounded, size: 16),
                        label: const Text('Bật Daemon nền', style: TextStyle(fontSize: 12)),
                      ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final res = await lb.pruneAllLocalArtifacts((repoLower) {
                          for (final full in widget.monitor.watchedRepos) {
                            if (full.split('/').last.toLowerCase() == repoLower) {
                              return widget.monitor.keepReleasesFor(full);
                            }
                          }
                          return 3;
                        });
                        if (!mounted) return;
                        final mb = (res.freedBytes / (1024 * 1024)).toStringAsFixed(1);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              (res.deletedApks > 0 || res.deletedLogs > 0)
                                  ? 'Đã dọn ${res.deletedApks} APK cũ & ${res.deletedLogs} file log (giải phóng $mb MB).'
                                  : 'Thư mục build trên máy đã gọn sạch (theo mức giữ Release từng dự án).',
                            ),
                            backgroundColor: const Color(0xFF15803D),
                            duration: const Duration(seconds: 4),
                          ),
                        );
                      },
                      icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                      label: const Text('Dọn APK & log cũ', style: TextStyle(fontSize: 12)),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await lb.ensureBuilderScriptsOnDisk();
                        final fresh = await lb.refreshEnvStatus();
                        if (!mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(fresh.detail),
                            backgroundColor: fresh.isFullyReady
                                ? const Color(0xFF15803D)
                                : const Color(0xFFD97706),
                            duration: const Duration(seconds: 3),
                          ),
                        );
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Kiểm tra lại', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        _buildLocalKotlinBuilderCard(),
        const SizedBox(height: 12),
        // GitHub Account & 1-Tap Login Token Card (collapsed when connected to avoid accidental logout)
        Builder(
          builder: (context) {
            final isConnected = widget.currentUser != null;
            final showExpanded = !isConnected || _accountExpanded;
            return Card(
              elevation: 0,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InkWell(
                      onTap: isConnected
                          ? () => setState(() => _accountExpanded = !_accountExpanded)
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: isConnected
                                    ? const Color(0xFF15803D).withAlpha(24)
                                    : const Color(0xFFD97706).withAlpha(24),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                isConnected ? Icons.verified_user : Icons.key_outlined,
                                size: 20,
                                color: isConnected
                                    ? const Color(0xFF15803D)
                                    : const Color(0xFFD97706),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Kết nối tài khoản GitHub',
                                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isConnected
                                        ? 'Đã kết nối • @${widget.currentUser!.login}'
                                        : 'Chưa kết nối — chạm để nhập mã hoặc đăng nhập nhanh',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: isConnected
                                          ? const Color(0xFF16A34A)
                                          : const Color(0xFFD97706),
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isConnected)
                              Icon(
                                _accountExpanded ? Icons.expand_less : Icons.expand_more,
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (showExpanded)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isConnected) ...[
                              const Divider(height: 1),
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF15803D).withAlpha(24),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.verified_user, color: Color(0xFF15803D)),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            widget.currentUser!.name,
                                            style: const TextStyle(fontWeight: FontWeight.bold),
                                          ),
                                          Text(
                                            '@${widget.currentUser!.login}',
                                            style: const TextStyle(fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: _confirmLogout,
                                      style: TextButton.styleFrom(
                                        foregroundColor: const Color(0xFFEF4444),
                                      ),
                                      child: const Text('Đăng xuất'),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                            ],
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                onPressed: _savingToken ? null : _openGitHubLoginForToken,
                                style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 13),
                                  backgroundColor: const Color(0xFF1E3A8A),
                                ),
                                icon: const Icon(Icons.login),
                                label: Text(
                                  isConnected
                                      ? 'Lấy mã GitHub mới'
                                      : 'Đăng nhập GitHub lấy mã nhanh',
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest
                                    .withAlpha(90),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                _waitingForBrowserToken
                                    ? 'Đang chờ bạn copy mã trên GitHub...\n1. Đăng nhập GitHub trên trình duyệt.\n2. Kéo xuống cuối bấm "Generate token" rồi bấm Copy.\n3. Quay lại app này -> tự động kết nối!'
                                    : 'Cách nhanh nhất: Bấm nút xanh ở trên -> trình duyệt mở sẵn trang tích đủ quyền (repo + workflow) -> bấm Generate token -> Copy -> quay lại app sẽ tự dán và đăng nhập.',
                                style: const TextStyle(fontSize: 12, height: 1.4),
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _tokenCtrl,
                              obscureText: _obscureToken,
                              decoration: InputDecoration(
                                labelText: 'Mã kết nối GitHub (ghp_...)',
                                hintText: 'Tự động điền sau khi copy hoặc dán thủ công',
                                border: const OutlineInputBorder(),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscureToken ? Icons.visibility : Icons.visibility_off,
                                  ),
                                  onPressed: () =>
                                      setState(() => _obscureToken = !_obscureToken),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                OutlinedButton.icon(
                                  onPressed: _savingToken
                                      ? null
                                      : () => _tryAutoConnectFromClipboard(manualTrigger: true),
                                  icon: const Icon(Icons.content_paste_go, size: 18),
                                  label: const Text('Dán & Kết nối'),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: FilledButton.icon(
                                    onPressed: _savingToken ? null : () => _submitToken(),
                                    icon: _savingToken
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(Icons.save_outlined),
                                    label: Text(_savingToken ? 'Đang kiểm tra...' : 'Lưu mã'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 12),

        // Auto-Detect, Per-Project ZIP Rules & Cleanup Card
        AnimatedBuilder(
          animation: widget.zipWatcher,
          builder: (context, _) {
            final w = widget.zipWatcher;
            final maxLabel = w.maxZipSizeMb <= 0 ? 'Không giới hạn' : '${w.maxZipSizeMb} MB';
            return Card(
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
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF38BDF8).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.radar_rounded, size: 20, color: Color(0xFF38BDF8)),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Tự phát hiện, Đẩy & Dọn file ZIP',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                      decoration: BoxDecoration(
                        color: w.fullAutoModeActive
                            ? const Color(0xFF22C55E).withValues(alpha: 0.10)
                            : Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: w.fullAutoModeActive
                              ? const Color(0xFF22C55E).withValues(alpha: 0.45)
                              : Theme.of(context).dividerColor,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                              'Chế độ Tự động giám sát, tải ZIP & cập nhật',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                            ),
                            subtitle: Text(
                              w.fullAutoModeActive
                                  ? 'Đang bật toàn trình: Giám sát Gemini -> Tải ZIP -> Đẩy & hủy build cũ (< ${w.cancelOldBuildMaxPercent}%)'
                                  : '1 chạm bật đồng bộ: Tự canh Gemini tải ZIP mới, tự đẩy GitHub & hủy build cũ dưới ngưỡng %',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            value: w.fullAutoModeActive,
                            onChanged: (v) async {
                              final ok = await w.setFullAutoMode(v);
                              if (!ok && mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Hãy cấp quyền Quản lý tệp trong Cài đặt rồi bật lại công tắc.'),
                                  ),
                                );
                              }
                            },
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                              'Tự động giám sát & tải file ZIP mới trên Gemini',
                              style: TextStyle(fontSize: 13),
                            ),
                            subtitle: const Text(
                              'Tự phát hiện và tải ngay file ZIP mới xuất hiện trong khung chat Gemini (bỏ qua file cũ)',
                              style: TextStyle(fontSize: 11),
                            ),
                            value: w.geminiContinuousZipWatch,
                            onChanged: (v) => w.setGeminiContinuousZipWatch(v),
                          ),
                          const Divider(height: 14),
                          Row(
                            children: [
                              const Icon(Icons.cancel_schedule_send_outlined, size: 17, color: Color(0xFFF59E0B)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  w.cancelOldBuildMaxPercent <= 0
                                      ? 'Hủy build bản cũ: Đang tắt (giữ bản cũ chạy song song)'
                                      : 'Hủy build bản cũ nếu tiến độ < ${w.cancelOldBuildMaxPercent}%',
                                  style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final pct in const [0, 20, 30, 50, 70, 85])
                                ChoiceChip(
                                  label: Text(
                                    pct == 0 ? 'Tắt' : '$pct%',
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                  selected: w.cancelOldBuildMaxPercent == pct,
                                  onSelected: (_) => w.setCancelOldBuildMaxPercent(pct),
                                ),
                            ],
                          ),
                          Slider(
                            value: w.cancelOldBuildMaxPercent.toDouble(),
                            min: 0,
                            max: 95,
                            divisions: 19,
                            label: w.cancelOldBuildMaxPercent == 0
                                ? 'Tắt'
                                : '${w.cancelOldBuildMaxPercent}%',
                            onChanged: (val) => w.setCancelOldBuildMaxPercent(val.round()),
                          ),
                          const Divider(height: 14),
                          Builder(
                            builder: (_) {
                              final allRepoNames = <String>{
                                ...widget.monitor.configuredGeminiRepos,
                                ...widget.monitor.watchedRepos,
                                ...widget.repos.map((r) => r.fullName),
                              }.toList()
                                ..sort((a, b) {
                                  final aHas = (widget.monitor.geminiChatUrlFor(a) ?? '').isNotEmpty ? 0 : 1;
                                  final bHas = (widget.monitor.geminiChatUrlFor(b) ?? '').isNotEmpty ? 0 : 1;
                                  if (aHas != bHas) return aHas.compareTo(bHas);
                                  return widget.monitor
                                      .displayNameFor(a)
                                      .toLowerCase()
                                      .compareTo(widget.monitor.displayNameFor(b).toLowerCase());
                                });
                              final enabledCount = w.enabledAutoMonitorCount;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.checklist_rounded, size: 17, color: Color(0xFF38BDF8)),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Dự án tự tải ZIP riêng lẻ ($enabledCount/${ZipAutoWatcherService.maxAutoMonitorRepos} tab tối đa)',
                                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (allRepoNames.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.only(top: 4),
                                      child: Text(
                                        'Kết nối GitHub để chọn từng dự án theo dõi tải file.',
                                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                                      ),
                                    )
                                  else ...[
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        TextButton(
                                          style: TextButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          ),
                                          onPressed: () => w.setAllReposAutoMonitor(allRepoNames, true),
                                          child: Text(
                                            allRepoNames.length > ZipAutoWatcherService.maxAutoMonitorRepos
                                                ? 'Chọn ${ZipAutoWatcherService.maxAutoMonitorRepos} đầu'
                                                : 'Chọn tất cả',
                                            style: const TextStyle(fontSize: 11.5),
                                          ),
                                        ),
                                        TextButton(
                                          style: TextButton.styleFrom(
                                            visualDensity: VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          ),
                                          onPressed: () => w.setAllReposAutoMonitor(allRepoNames, false),
                                          child: const Text('Bỏ chọn tất cả', style: TextStyle(fontSize: 11.5)),
                                        ),
                                      ],
                                    ),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        for (final fullName in allRepoNames)
                                          FilterChip(
                                            label: Text(
                                              widget.monitor.displayNameFor(fullName),
                                              style: const TextStyle(fontSize: 11.5),
                                            ),
                                            selected: w.isRepoAutoMonitorEnabled(fullName),
                                            onSelected: (sel) async {
                                              final ok = await w.setRepoAutoMonitor(
                                                fullName,
                                                sel,
                                                knownRepos: allRepoNames,
                                              );
                                              if (!ok && context.mounted) {
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  const SnackBar(
                                                    duration: Duration(seconds: 2),
                                                    content: Text(
                                                      'Chỉ bật tối đa ${ZipAutoWatcherService.maxAutoMonitorRepos} dự án tự tải ZIP cùng lúc — hãy tắt bớt 1 dự án trước.',
                                                    ),
                                                  ),
                                                );
                                              }
                                            },
                                            visualDensity: VisualDensity.compact,
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Tự canh thư mục khi tải ZIP mới'),
                      subtitle: Text(
                        w.hasPermission
                            ? 'Giới hạn ZIP tối đa: $maxLabel • Nhận diện sâu dự án'
                            : 'Cần cấp quyền "Quản lý tất cả tệp" để quét thư mục Download',
                      ),
                      value: w.enabled,
                      onChanged: (v) async {
                        final ok = await w.setEnabled(v);
                        if (!ok && mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Hãy bật quyền truy cập tệp trong Cài đặt rồi gạt lại công tắc.'),
                            ),
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Chế độ xử lý khi phát hiện bản ZIP mới:',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment<String>(
                          value: 'ask',
                          icon: Icon(Icons.touch_app_outlined, size: 18),
                          label: Text('Hỏi trước'),
                        ),
                        ButtonSegment<String>(
                          value: 'auto',
                          icon: Icon(Icons.bolt, size: 18),
                          label: Text('Tự đẩy ngay'),
                        ),
                      ],
                      selected: <String>{w.mode},
                      onSelectionChanged: (set) {
                        if (set.isNotEmpty) w.setMode(set.first);
                      },
                    ),
                    const Divider(height: 22),

                    // Configurable background scan interval
                    Text(
                      'Chu kỳ quét ngầm thư mục ZIP: mỗi ${w.scanIntervalSeconds} giây',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Chạy ngầm liên tục không cần mở lại app (kết hợp bắt sự kiện tức thì khi tải xong).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final sec in const [2, 3, 5, 10, 30, 60])
                          ChoiceChip(
                            label: Text('${sec}s', style: const TextStyle(fontSize: 12)),
                            selected: w.scanIntervalSeconds == sec,
                            onSelected: (_) => w.setScanIntervalSeconds(sec),
                          ),
                      ],
                    ),
                    const Divider(height: 22),

                    // Configurable max ZIP size
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Dung lượng file ZIP tối đa: $maxLabel',
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _showCustomMaxZipSizeDialog,
                          icon: const Icon(Icons.tune, size: 17),
                          label: const Text('Tự nhập'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _maxZipChip(w, 50, '50 MB'),
                        _maxZipChip(w, 100, '100 MB'),
                        _maxZipChip(w, 200, '200 MB'),
                        _maxZipChip(w, 500, '500 MB'),
                        _maxZipChip(w, 0, 'Không giới hạn'),
                      ],
                    ),
                    const Divider(height: 22),

                    // Per-project ZIP filename rules
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Canh theo tên file ZIP từng dự án:',
                            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _showAddZipRuleDialog,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Thêm quy tắc'),
                        ),
                      ],
                    ),
                    if (w.repoRules.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Text(
                          'Chưa có quy tắc riêng (đang tự động nhận diện theo mã nguồn bên trong ZIP).',
                          style: TextStyle(fontSize: 12, color: Colors.grey),
                        ),
                      )
                    else ...[
                      const Padding(
                        padding: EdgeInsets.only(bottom: 4),
                        child: Text(
                          'Tự gán theo file ZIP đầu tiên đẩy lên • Ấn giữ quy tắc để sửa',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                      ),
                      for (final entry in w.repoRules.entries)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.label_important_outline, size: 18),
                          title: Text('"${entry.key}"', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                          subtitle: Text('-> ${entry.value}', style: const TextStyle(fontSize: 12)),
                          onLongPress: () => _showAddZipRuleDialog(
                            initialKeyword: entry.key,
                            initialRepoFullName: entry.value,
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => w.removeRepoRule(entry.key),
                          ),
                        ),
                    ],
                    if (w.repoRules.isNotEmpty)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Chỉ quét file khớp quy tắc trên (siêu nhẹ máy)'),
                        subtitle: const Text('Bỏ qua ngay mọi file ZIP linh tinh không cần mở ra'),
                        value: w.strictRuleOnly,
                        onChanged: (v) => w.setStrictRuleOnly(v),
                      ),

                    const Divider(height: 22),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Xóa file ZIP sau khi giải nén & đẩy xong'),
                      subtitle: const Text('Tự xóa file ZIP vừa đẩy lên GitHub thành công'),
                      value: w.deleteZipAfterPush,
                      onChanged: (v) => w.setDeleteZipAfterPush(v),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Chỉ giữ bản cập nhật mới nhất, xóa bản cũ hơn'),
                      subtitle: const Text('Tự động giữ lại 1 bản ZIP mới nhất của mỗi dự án'),
                      value: w.keepLatestZipOnly,
                      onChanged: (v) => w.setKeepLatestZipOnly(v),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Thư mục canh: ${w.watchFolder}',
                            style: const TextStyle(fontSize: 12),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: _pickWatchFolder,
                          child: const Text('Đổi'),
                        ),
                      ],
                    ),
                    if (w.lastScanStatus != null) ...[
                      Text(w.lastScanStatus!, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                      const SizedBox(height: 6),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: w.isScanning ? null : () => w.scanNow(manual: true),
                          icon: const Icon(Icons.search, size: 18),
                          label: Text(w.isScanning ? 'Đang quét...' : 'Quét ZIP mới'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _runManualOldZipCleanup,
                          icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                          label: const Text('Dọn bản ZIP cũ ngay'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 12),

        // System Permissions Card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.verified_user_outlined, color: Color(0xFF2563EB)),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Quyền hệ thống cần thiết',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _permissionRow(
                  icon: Icons.notifications_active_outlined,
                  title: 'Thông báo đẩy',
                  subtitle: 'Báo ngay khi dự án đang build, hoàn thành hoặc lỗi',
                  granted: _permNotif,
                  onRequest: () async {
                    final ok = await widget.nativeBridge.requestNotificationPermission();
                    if (!ok) {
                      await widget.nativeBridge.openNotificationSettings();
                    }
                  },
                ),
                _permissionRow(
                  icon: Icons.folder_open_outlined,
                  title: 'Quản lý tệp & Thư mục Download',
                  subtitle: 'Tự quét file ZIP mới tải về và dọn bản ZIP cũ',
                  granted: _permStorage,
                  onRequest: () async {
                    await widget.nativeBridge.requestStoragePermission();
                  },
                ),
                _permissionRow(
                  icon: Icons.install_mobile_outlined,
                  title: 'Cài đặt bản cập nhật ứng dụng',
                  subtitle: 'Cho phép cài trực tiếp bản mới của GitHub Push - DNT',
                  granted: _permInstall,
                  onRequest: () async {
                    await widget.nativeBridge.requestInstallPermission();
                  },
                ),
                _permissionRow(
                  icon: Icons.battery_saver_outlined,
                  title: 'Chạy nền không hạn chế pin',
                  subtitle: 'Giữ thông báo đẩy ổn định khi tắt màn hình',
                  granted: _permBattery,
                  onRequest: () async {
                    await widget.nativeBridge.requestIgnoreBatteryOptimizations();
                  },
                ),
                _permissionRow(
                  icon: Icons.layers_outlined,
                  title: 'Hiển thị trên ứng dụng khác (Giữ tab Gemini sống nền)',
                  subtitle: 'Giữ WebView tự tải ZIP không bị đóng băng khi ẩn app trên HyperOS/Android',
                  granted: _permOverlay,
                  onRequest: () async {
                    await widget.nativeBridge.requestOverlayPermission();
                  },
                ),
                const Divider(height: 16),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.phone_android_rounded, color: Color(0xFF0284C7), size: 22),
                  title: const Text(
                    'Tự khởi chạy & Chạy nền theo hãng máy',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                  ),
                  subtitle: Text(
                    'Thiết bị: $_deviceLabel (Xiaomi/Redmi, Samsung, Oppo, Vivo, Honor...)',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: () => widget.nativeBridge.openOemAutostartSettings(),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Mở cài đặt', style: TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => widget.nativeBridge.openOemOtherPermissions(),
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('Quyền khác HyperOS/MIUI (Bật cửa sổ nền & màn khóa)'),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => widget.nativeBridge.openAppInfoSettings(),
                    icon: const Icon(Icons.settings_applications_outlined, size: 18),
                    label: const Text('Mở Thông tin ứng dụng (Khóa nền / Thông báo màn khóa)'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => widget.nativeBridge.openNotificationSettings(),
                        icon: const Icon(Icons.notifications_active_outlined, size: 17),
                        label: const Text('Bật thông báo nổi', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: () async {
                          await widget.nativeBridge.showAlertNotification(
                            id: 99991,
                            title: 'GitHub-Push-DNT',
                            body: 'v${AppVersion.version} • Thông báo đẩy hoạt động tốt!',
                            status: 'success',
                            isError: false,
                            openTab: 'projects',
                          );
                        },
                        icon: const Icon(Icons.send_rounded, size: 17),
                        label: const Text('Gửi thử thông báo', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Mẹo Redmi K70 / HyperOS: bấm "Bật thông báo nổi" -> bật "Thông báo nổi" & "Màn hình khóa" để thông báo đẩy luôn bật nổi ra ngoài (không bị gom vào More notifications).',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Gemini WebView (Gửi lỗi tự động)',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Đăng nhập sẵn tài khoản Google trên Gemini WebView. Khi build lỗi, app sẽ tự mở đúng link chat của dự án, tự điền + gửi log lỗi và tải trực tiếp file ZIP sửa lỗi vào Download/. Nếu Google chặn đăng nhập trong WebView, bấm nút Chrome ở góc trên để mở nhanh (lỗi đã copy sẵn).',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                AnimatedBuilder(
                  animation: widget.monitor,
                  builder: (context, _) => SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tự gửi lỗi & tải ZIP mới', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    subtitle: const Text('Tự động gửi báo cáo lỗi vào khung chat Gemini của dự án và tải file ZIP trả về (tối đa 2 lần liên tiếp).', style: TextStyle(fontSize: 11.5)),
                    value: widget.monitor.autoFixWithGemini,
                    onChanged: (v) => widget.monitor.setAutoFixWithGemini(v),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.wifi_tethering_rounded, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Chế độ mạng hoạt động',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15.5),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _currentNetType == 'wifi'
                            ? 'Wi-Fi'
                            : (_currentNetType == 'cellular' ? '4G/5G' : 'Ngoại tuyến'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Theme.of(context).colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Áp dụng cho tự động đẩy ZIP, theo dõi build nền và tự tải bản cập nhật APK.',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final opt in const [
                      ('any', 'Cả Wi-Fi & 4G/5G'),
                      ('wifi', 'Chỉ Wi-Fi'),
                      ('cellular', 'Chỉ 4G/5G'),
                    ])
                      ChoiceChip(
                        label: Text(opt.$2, style: const TextStyle(fontSize: 12.5)),
                        selected: _networkPolicy == opt.$1,
                        onSelected: (sel) async {
                          if (!sel) return;
                          await widget.monitor.storage.setNetworkPolicy(opt.$1);
                          if (!mounted) return;
                          setState(() => _networkPolicy = opt.$1);
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Build Notification & Polling Settings
        AnimatedBuilder(
          animation: widget.monitor,
          builder: (context, _) {
            return Card(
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
                    const Row(
                      children: [
                        Icon(Icons.notifications_outlined),
                        SizedBox(width: 8),
                        Text(
                          'Theo dõi Release & Thông báo',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const Expanded(child: Text('Tần suất kiểm tra trạng thái build')),
                        DropdownButton<int>(
                          value: widget.monitor.pollSeconds,
                          items: const [
                            DropdownMenuItem(value: 10, child: Text('10 giây')),
                            DropdownMenuItem(value: 15, child: Text('15 giây')),
                            DropdownMenuItem(value: 30, child: Text('30 giây')),
                            DropdownMenuItem(value: 60, child: Text('60 giây')),
                          ],
                          onChanged: (v) {
                            if (v != null) widget.monitor.setPollSeconds(v);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await widget.nativeBridge.requestNotificationPermission();
                        await widget.nativeBridge.showAlertNotification(
                          id: 77777,
                          title: 'Kiểm tra thông báo GitHub Push - DNT',
                          body: 'Hệ thống thông báo Release & Lỗi Build đang hoạt động tốt.',
                          isError: false,
                        );
                      },
                      icon: const Icon(Icons.notification_add_outlined),
                      label: const Text('Gửi thông báo thử nghiệm'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Tự động theo dõi tất cả ${widget.monitor.watchedRepos.length} dự án trên tài khoản GitHub và gửi thông báo khi có bản cập nhật hoàn thành hoặc lỗi (chạm thông báo mở thẳng tab Dự án).',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 12),

        // In-App Auto Update Card (Self-update only, zero raw URLs shown)
        AnimatedBuilder(
          animation: widget.updater,
          builder: (context, _) {
            return Card(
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
                        const Icon(Icons.system_update_outlined),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Cập nhật ứng dụng',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                        ),
                        Text(
                          'v${AppVersion.version}',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Tự động tải phiên bản mới'),
                      subtitle: const Text(
                        'Tự tải sẵn bản cập nhật ở nền và nhắc bạn ấn nút Cập nhật để cài đặt',
                      ),
                      value: widget.updater.autoDownloadEnabled,
                      onChanged: (v) => widget.updater.setAutoDownload(v),
                    ),
                    ValueListenableBuilder<AppUpdateDownloadState>(
                      valueListenable: widget.updater.downloadState,
                      builder: (context, st, _) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (st.isDownloading) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(99),
                                child: LinearProgressIndicator(
                                  value: st.progress > 0 ? st.progress : null,
                                  minHeight: 6,
                                ),
                              ),
                              const SizedBox(height: 6),
                            ],
                            if (st.statusMessage != null) ...[
                              Text(
                                st.statusMessage!,
                                style: const TextStyle(fontSize: 13),
                              ),
                              const SizedBox(height: 8),
                            ],
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: st.isChecking
                                        ? null
                                        : () async {
                                            final hasUpdate = await widget.updater.checkForUpdate(silent: false);
                                            if (!context.mounted) return;
                                            if (hasUpdate) {
                                              _showUpdateDialog(context);
                                            } else {
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                const SnackBar(
                                                  content: Text(
                                                    'Bạn đang dùng phiên bản mới nhất (v${AppVersion.version}).',
                                                  ),
                                                ),
                                              );
                                            }
                                          },
                                    icon: st.isChecking
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(strokeWidth: 2),
                                          )
                                        : const Icon(Icons.system_update_rounded, size: 18),
                                    label: Text(
                                      st.isChecking ? 'Đang kiểm tra...' : 'Kiểm tra phiên bản mới',
                                    ),
                                  ),
                                ),
                                if (st.isReadyToInstall) ...[
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: () => widget.updater.installDownloadedUpdate(),
                                      icon: const Icon(Icons.install_mobile, size: 18),
                                      label: const Text('Cài đặt ngay'),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Future<void> _showUpdateDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (dlgCtx) => ValueListenableBuilder<AppUpdateDownloadState>(
        valueListenable: widget.updater.downloadState,
        builder: (ctx, st, _) {
          final rel = st.release;
          final tag = rel?.tagName ?? 'mới';
          final sizeStr = AppUpdaterService.formatMb(rel?.apkAsset?.size ?? st.totalBytes);
          final changelog = AppUpdaterService.cleanChangelog(rel?.body ?? '');
          final pct = (st.progress * 100).round();

          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.system_update_rounded, color: Color(0xFF22C55E)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Phiên bản mới $tag',
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                if (sizeStr.isNotEmpty)
                  Text(
                    sizeStr,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Nội dung cập nhật:',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(ctx).colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      changelog,
                      style: const TextStyle(fontSize: 13, height: 1.4),
                    ),
                  ),
                  if (st.isDownloading) ...[
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: st.progress > 0 ? st.progress : null,
                        minHeight: 7,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      st.statusMessage ?? 'Đang tải $pct%...',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ] else if (st.isReadyToInstall) ...[
                    const SizedBox(height: 12),
                    const Row(
                      children: [
                        Icon(Icons.verified_rounded, color: Color(0xFF22C55E), size: 18),
                        SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Đã tải xong & xác thực toàn vẹn APK. Sẵn sàng cài đặt!',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF22C55E),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (st.errorMessage != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Lỗi tải: ${st.errorMessage}',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFFEF4444)),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dlgCtx).pop(),
                child: const Text('Thu gọn'),
              ),
              if (st.isReadyToInstall)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(dlgCtx).pop();
                    widget.updater.installDownloadedUpdate();
                  },
                  icon: const Icon(Icons.install_mobile, size: 18),
                  label: const Text('Cài đặt ngay'),
                )
              else if (!st.isDownloading)
                FilledButton.icon(
                  onPressed: () => widget.updater.downloadLatestApk(silent: false),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Tải & Cập nhật'),
                ),
            ],
          );
        },
      ),
    );
  }
}
