import 'package:flutter/material.dart';
import '../core/app_version.dart';
import '../core/models.dart';
import '../services/app_updater_service.dart';
import '../services/build_monitor_manager.dart';
import '../services/github_api_service.dart';
import '../services/native_bridge_service.dart';
import '../services/local_kotlin_builder_service.dart';
import '../services/storage_service.dart';
import '../services/zip_auto_watcher_service.dart';
import 'builds_screen.dart';
import 'push_screen.dart';
import 'gemini_screen.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final StorageService _storage = StorageService();
  final NativeBridgeService _nativeBridge = NativeBridgeService();
  late final GitHubApiService _api;
  late final BuildMonitorManager _monitor;
  late final AppUpdaterService _updater;
  late final LocalKotlinBuilderService _localBuilder;
  late final ZipAutoWatcherService _zipWatcher;

  int _tabIndex = 0;
  bool _initialized = false;
  bool _loadingRepos = false;
  String _token = '';
  GitHubUser? _currentUser;
  List<GitHubRepo> _repos = <GitHubRepo>[];
  GitHubRepo? _selectedRepo;
  List<String> _branches = <String>['main'];
  String _selectedBranch = 'main';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _api = GitHubApiService('');
    _monitor = BuildMonitorManager(
      api: _api,
      storage: _storage,
      nativeBridge: _nativeBridge,
    );
    _updater = AppUpdaterService(
      api: _api,
      storage: _storage,
      nativeBridge: _nativeBridge,
    );
    _localBuilder = LocalKotlinBuilderService(
      storage: _storage,
      nativeBridge: _nativeBridge,
    );
    _zipWatcher = ZipAutoWatcherService(
      api: _api,
      storage: _storage,
      nativeBridge: _nativeBridge,
      monitor: _monitor,
      localBuilder: _localBuilder,
    );
    _monitor.isBackgroundWatcherActive = () => _zipWatcher.enabled && _zipWatcher.hasPermission;
    _monitor.onRestoreIdleWatcherNotification = () => _zipWatcher.ensureForegroundWatcherRunning();
    _monitor.onRepoBuildSuccess = (repoFullName) {
      if (repoFullName.toLowerCase() == _updater.updateRepo.toLowerCase()) {
        _updater.schedulePostBuildCheck();
      }
    };
    _nativeBridge.onOpenTab = (tab) {
      if (!mounted) return;
      if (tab == 'projects') {
        setState(() => _tabIndex = 0);
      } else if (tab == 'gemini') {
        setState(() => _tabIndex = 2);
      }
    };
    _nativeBridge.onNativeBackgroundTick = (reason) {
      if (!_api.hasToken) return;
      if (_zipWatcher.enabled) {
        _zipWatcher.scanNow(manual: false);
      }
      if (reason == 'heartbeat') {
        if (_monitor.activeRunningCount > 0) {
          _monitor.refreshAll();
        }
        _updater.checkForUpdateIfStale(const Duration(minutes: 10));
      }
    };
    _bootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _api.hasToken) {
      if (_zipWatcher.enabled) {
        _zipWatcher.scanNow(manual: false);
      }
      if (_monitor.activeRunningCount > 0) {
        _monitor.refreshAll();
      }
      _updater.checkForUpdateIfStale(const Duration(minutes: 2));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _localBuilder.dispose();
    _zipWatcher.dispose();
    _monitor.dispose();
    _updater.dispose();
    _api.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    // Only read fast local preferences before showing the main UI (< 50ms cold start)
    final savedToken = await _storage.getToken();
    final pendingTab = await _nativeBridge.consumePendingOpenTab();

    if (savedToken != null && savedToken.isNotEmpty) {
      _token = savedToken;
      _api.updateToken(savedToken);
      if (pendingTab == 'projects') {
        _tabIndex = 0;
      } else if (pendingTab == 'gemini') {
        _tabIndex = 2;
      }
    } else {
      _tabIndex = 3;
    }

    if (mounted) {
      setState(() => _initialized = true);
    }

    // Run permissions, GitHub sync, ZIP watcher, and updater asynchronously in background
    _nativeBridge.requestNotificationPermission();
    _updater.init();
    _localBuilder.init();
    if (_api.hasToken) {
      _monitor.init().then((_) => _zipWatcher.init());
      _loadUserAndRepos();
    } else {
      _zipWatcher.init();
    }
  }

  Future<void> _loadUserAndRepos() async {
    if (!_api.hasToken) return;
    setState(() => _loadingRepos = true);
    try {
      final results = await Future.wait<dynamic>([
        _api.getCurrentUser(),
        _api.listRepos(),
      ]);
      final user = results[0] as GitHubUser;
      final repos = results[1] as List<GitHubRepo>;
      final savedRepoName = await _storage.getSelectedRepo();

      GitHubRepo? picked;
      if (savedRepoName != null) {
        for (final r in repos) {
          if (r.fullName == savedRepoName) {
            picked = r;
            break;
          }
        }
      }
      picked ??= repos.isNotEmpty ? repos.first : null;

      _zipWatcher.updateRepos(repos);
      // Automatically monitor ALL GitHub projects
      _monitor.syncAllRepos(repos.map((r) => r.fullName).toList());

      if (!mounted) return;
      setState(() {
        _currentUser = user;
        _repos = repos;
        _selectedRepo = picked;
        _loadingRepos = false;
      });
      if (picked != null) {
        await _loadBranchesFor(picked);
      }
    } catch (_) {
      if (mounted) setState(() => _loadingRepos = false);
    }
  }

  Future<void> _loadBranchesFor(GitHubRepo repo) async {
    try {
      final list = await _api.listBranches(repo.owner, repo.name);
      if (!mounted) return;
      final branches = list.isEmpty ? <String>[repo.defaultBranch] : list;
      final activeBranch = branches.contains(repo.defaultBranch)
          ? repo.defaultBranch
          : branches.first;
      setState(() {
        _branches = branches;
        _selectedBranch = activeBranch;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _branches = <String>[repo.defaultBranch];
        _selectedBranch = repo.defaultBranch;
      });
    }
  }

  Future<void> _handleSaveToken(String token) async {
    _api.updateToken(token);
    final user = await _api.getCurrentUser();
    await _storage.saveToken(token);
    setState(() {
      _token = token;
      _currentUser = user;
      _tabIndex = 0;
    });
    await _loadUserAndRepos();
    await _monitor.init();
    await _zipWatcher.init();
  }

  Future<void> _handleLogout() async {
    await _storage.clearToken();
    _api.updateToken('');
    await _zipWatcher.setEnabled(false);
    await _nativeBridge.stopMonitorService();
    setState(() {
      _token = '';
      _currentUser = null;
      _repos = <GitHubRepo>[];
      _selectedRepo = null;
      _tabIndex = 3;
    });
  }

  Future<void> _handleSelectRepo(GitHubRepo repo) async {
    setState(() {
      _selectedRepo = repo;
      _selectedBranch = repo.defaultBranch;
    });
    await _storage.saveSelectedRepo(repo.fullName);
    await _loadBranchesFor(repo);
  }

  Future<void> _handleRepoDeleted(String repoFullName) async {
    final lower = repoFullName.toLowerCase();
    final updatedRepos = _repos.where((r) => r.fullName.toLowerCase() != lower).toList();
    final wasSelected = (_selectedRepo?.fullName.toLowerCase() ?? '') == lower;
    final nextSelected = wasSelected
        ? (updatedRepos.isNotEmpty ? updatedRepos.first : null)
        : _selectedRepo;
    _zipWatcher.updateRepos(updatedRepos);
    if (!mounted) return;
    setState(() {
      _repos = updatedRepos;
      _selectedRepo = nextSelected;
      if (nextSelected == null) {
        _branches = <String>['main'];
        _selectedBranch = 'main';
      }
    });
    if (wasSelected) {
      if (nextSelected != null) {
        await _storage.saveSelectedRepo(nextSelected.fullName);
        await _loadBranchesFor(nextSelected);
      } else {
        await _storage.saveSelectedRepo('');
      }
    }
  }

  Future<void> _handleCreateRepoAndPush(PendingZipUpdate item) async {
    final nameCtrl = TextEditingController(text: item.suggestedRepoName);
    bool isPrivate = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Tạo dự án mới & Đẩy ZIP lên'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Gói "${item.zipName}" (${item.changedCount} tệp) chưa khớp với Repo nào hiện có.',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Tên Repository mới',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Kho riêng tư (Private)'),
                value: isPrivate,
                onChanged: (v) => setDlgState(() => isPrivate = v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Tạo & Đẩy ngay'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || nameCtrl.text.trim().isEmpty) return;

    try {
      final newRepo = await _api.createRepo(
        name: nameCtrl.text.trim(),
        isPrivate: isPrivate,
        autoInit: true,
      );
      await _loadUserAndRepos();
      await _zipWatcher.pushPendingUpdate(item, overrideRepo: newRepo);
      if (!mounted) return;
      setState(() {
        _selectedRepo = newRepo;
        _tabIndex = 0;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đã tạo ${newRepo.fullName} và đẩy code thành công!'),
          backgroundColor: const Color(0xFF15803D),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không thể tạo repo & đẩy: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    }
  }

  Future<void> _handleConfirmPushPending(PendingZipUpdate item) async {
    final matched = item.matchedRepo;
    if (matched != null) {
      final running = _monitor.runsForRepo(matched.fullName).where((r) => r.isRunning).toList();
      if (running.isNotEmpty) {
        final activeRun = running.first;
        final est = _monitor.estimateBuildProgress(matched.fullName, activeRun);
        final cancelNote = est.percent < 20
            ? 'Bản cũ đang dưới 20% nên sẽ tự hủy để chạy bản mới.'
            : 'GitHub sẽ tạo bản build mới từ đầu (bản cũ vẫn chạy song song).';
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Dự án đang có build chạy'),
            content: Text(
              '${matched.name} đang chạy build #${activeRun.runNumber} (${est.percent}% • ${est.remainingLabel}).\n\n$cancelNote\n\nBạn vẫn muốn đẩy bản mới lên ngay?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Đợi build xong')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Vẫn đẩy lên')),
            ],
          ),
        );
        if (ok != true) return;
      }
    }
    try {
      await _zipWatcher.pushPendingUpdate(item);
      if (!mounted) return;
      setState(() => _tabIndex = 0);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đã đẩy ${item.matchedRepo?.name ?? ""} lên GitHub! Đang theo dõi Release...'),
          backgroundColor: const Color(0xFF15803D),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Đẩy thất bại: $e'),
          backgroundColor: const Color(0xFFB91C1C),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_initialized) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 14),
              Text('Đang khởi động GitHub Push - DNT...'),
            ],
          ),
        ),
      );
    }

    final pages = <Widget>[
      BuildsScreen(
        api: _api,
        monitor: _monitor,
        nativeBridge: _nativeBridge,
        zipWatcher: _zipWatcher,
        selectedRepo: _selectedRepo,
        onSwitchToGemini: () => setState(() => _tabIndex = 2),
        onRepoDeleted: _handleRepoDeleted,
      ),
      PushScreen(
        api: _api,
        storage: _storage,
        monitor: _monitor,
        zipWatcher: _zipWatcher,
        repos: _repos,
        selectedRepo: _selectedRepo,
        selectedBranch: _selectedBranch,
        branches: _branches,
        loadingRepos: _loadingRepos,
        onRepoSelected: _handleSelectRepo,
        onBranchSelected: (b) => setState(() => _selectedBranch = b),
        onRefreshRepos: _loadUserAndRepos,
        onSwitchToBuilds: () => setState(() => _tabIndex = 0),
      ),
      GeminiScreen(
        monitor: _monitor,
        nativeBridge: _nativeBridge,
        zipWatcher: _zipWatcher,
      ),
      SettingsScreen(
        currentUser: _currentUser,
        currentToken: _token,
        repos: _repos,
        monitor: _monitor,
        updater: _updater,
        zipWatcher: _zipWatcher,
        localBuilder: _localBuilder,
        nativeBridge: _nativeBridge,
        onSaveToken: _handleSaveToken,
        onLogout: _handleLogout,
      ),
    ];

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hairline = Theme.of(context).dividerColor;

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 60,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: hairline.withValues(alpha: 0.7)),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/icon.png',
                  width: 34,
                  height: 34,
                  fit: BoxFit.cover,
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    AppVersion.displayName,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                      height: 1.15,
                    ),
                  ),
                  if (_currentUser != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF22C55E),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '@${_currentUser!.login}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.35),
                ),
              ),
              child: Text(
                'v${AppVersion.version}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          // Clean rounded app update banner (shared ValueNotifier state for ready & background download)
          ValueListenableBuilder<AppUpdateDownloadState>(
            valueListenable: _updater.downloadState,
            builder: (context, st, _) {
              if (st.isDownloading) {
                return Container(
                  margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0284C7).withValues(alpha: isDark ? 0.16 : 0.10),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF38BDF8)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              st.statusMessage ?? 'Đang tải bản cập nhật ${st.release?.tagName ?? ''}...',
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: st.progress > 0 ? st.progress : null,
                          minHeight: 4.5,
                        ),
                      ),
                    ],
                  ),
                );
              }
              if (!st.isReadyToInstall) return const SizedBox.shrink();
              return Container(
                margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF16A34A).withValues(alpha: isDark ? 0.16 : 0.10),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFF22C55E).withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: const Color(0xFF22C55E).withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.system_update_rounded, color: Color(0xFF22C55E), size: 19),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Đã tải bản ${st.release?.tagName ?? 'mới'} — sẵn sàng cài đặt!',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () async {
                        if (_monitor.activeRunningCount > 0) {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Đang có tiến độ build chạy'),
                              content: Text(
                                'Hiện đang có ${_monitor.activeRunningCount} dự án đang build. Cài bản cập nhật ứng dụng sẽ tạm khởi động lại app (GitHub Actions vẫn chạy bình thường trên máy chủ).\n\nBạn muốn cài ngay hay đợi?',
                              ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Để sau')),
                                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Cài ngay')),
                              ],
                            ),
                          );
                          if (ok != true) return;
                        }
                        _updater.installDownloadedUpdate();
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF16A34A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Cập nhật', style: TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              );
            },
          ),

          // Detected new ZIP banner showing match reason & confidence
          AnimatedBuilder(
            animation: _zipWatcher,
            builder: (context, _) {
              if (_zipWatcher.pendingUpdates.isEmpty) return const SizedBox.shrink();
              final item = _zipWatcher.pendingUpdates.first;
              final verLabel = item.detectedVersion != null ? ' v${item.detectedVersion}' : '';
              final bannerColor = item.isNewProject
                  ? const Color(0xFF3B82F6)
                  : (item.isHighConfidence ? const Color(0xFF22C55E) : const Color(0xFFF59E0B));

              return Container(
                margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: bannerColor.withValues(alpha: isDark ? 0.14 : 0.09),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: bannerColor.withValues(alpha: 0.45)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: bannerColor.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: Icon(
                            item.isNewProject
                                ? Icons.create_new_folder_rounded
                                : (item.isHighConfidence
                                    ? Icons.verified_rounded
                                    : Icons.warning_amber_rounded),
                            color: bannerColor,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.isNewProject
                                    ? 'Dự án mới: ${item.suggestedRepoName}$verLabel (${item.changedCount} tệp)'
                                    : 'Bản mới: ${item.matchedRepo!.name}$verLabel (${item.changedCount} tệp)',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                item.matchReason,
                                style: TextStyle(fontSize: 11, color: bannerColor, fontWeight: FontWeight.w500),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: item.isPushing
                                ? null
                                : () => item.isNewProject
                                    ? _handleCreateRepoAndPush(item)
                                    : _handleConfirmPushPending(item),
                            style: FilledButton.styleFrom(
                              backgroundColor: bannerColor,
                              foregroundColor: item.isNewProject || item.isHighConfidence
                                  ? Colors.white
                                  : const Color(0xFF0F172A),
                              padding: const EdgeInsets.symmetric(vertical: 9),
                            ),
                            child: Text(
                              item.isPushing
                                  ? 'Đang đẩy...'
                                  : (item.isNewProject ? 'Tạo Repo & Đẩy lên' : 'Đẩy lên ngay'),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: item.isPushing
                              ? null
                              : () => _zipWatcher.dismissPendingUpdate(item),
                          child: const Text('Bỏ qua'),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),

          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: pages,
            ),
          ),
        ],
      ),
      bottomNavigationBar: AnimatedBuilder(
        animation: _monitor,
        builder: (context, _) {
          final running = _monitor.activeRunningCount;
          return Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: hairline.withValues(alpha: 0.75), width: 1)),
            ),
            child: NavigationBar(
              selectedIndex: _tabIndex,
              onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
              destinations: [
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: running > 0,
                    backgroundColor: const Color(0xFF0284C7),
                    textColor: Colors.white,
                    label: Text('$running'),
                    child: const Icon(Icons.rocket_launch_outlined),
                  ),
                  selectedIcon: Badge(
                    isLabelVisible: running > 0,
                    backgroundColor: const Color(0xFF0284C7),
                    textColor: Colors.white,
                    label: Text('$running'),
                    child: const Icon(Icons.rocket_launch_rounded),
                  ),
                  label: 'Dự án',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.cloud_upload_outlined),
                  selectedIcon: Icon(Icons.cloud_upload_rounded),
                  label: 'Đẩy lên',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.auto_awesome_outlined),
                  selectedIcon: Icon(Icons.auto_awesome_rounded),
                  label: 'Gemini',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings_rounded),
                  label: 'Cài đặt',
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
