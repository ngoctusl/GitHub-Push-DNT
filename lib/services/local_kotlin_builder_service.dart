import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'native_bridge_service.dart';
import 'storage_service.dart';

class LocalBuilderEnvStatus {
  final bool termuxInstalled;
  final bool runCommandGranted;
  final bool envReady;
  final String detail;

  const LocalBuilderEnvStatus({
    required this.termuxInstalled,
    required this.runCommandGranted,
    required this.envReady,
    required this.detail,
  });

  bool get isFullyReady => termuxInstalled && runCommandGranted && envReady;
}

class LocalBuildResult {
  final bool success;
  final bool isEnvError;
  final String? apkPath;
  final int durationSec;
  final String errorSummary;
  final String logPath;

  const LocalBuildResult({
    required this.success,
    this.isEnvError = false,
    required this.apkPath,
    required this.durationSec,
    required this.errorSummary,
    required this.logPath,
  });
}

class LocalKotlinBuilderService extends ChangeNotifier {
  static const String builderDirPath = '/storage/emulated/0/Download/DNT_Builder';
  static const String setupScriptPath = '$builderDirPath/setup.sh';
  static const String buildScriptPath = '$builderDirPath/dnt_build.sh';
  static const String readyMarkerPath = '$builderDirPath/ready.json';
  static const String jobsDirPath = '$builderDirPath/jobs';
  static const String queueDirPath = '$builderDirPath/queue';
  static const String daemonScriptPath = '$builderDirPath/dnt_daemon.sh';
  static const String apksDirPath = '$builderDirPath/apks';

  static const String oneLineTermuxSetupCommand =
      'termux-setup-storage && sleep 2 && bash /sdcard/Download/DNT_Builder/setup.sh';

  final StorageService storage;
  final NativeBridgeService nativeBridge;

  bool enabled = false;
  bool autoInstallApk = true;
  bool isBuilding = false;
  String activeBuildRepo = '';
  String activeBuildStage = '';
  LocalBuilderEnvStatus envStatus = const LocalBuilderEnvStatus(
    termuxInstalled: false,
    runCommandGranted: false,
    envReady: false,
    detail: 'Chưa kiểm tra',
  );

  LocalKotlinBuilderService({
    required this.storage,
    required this.nativeBridge,
  });

  /// Detects pure native Android Kotlin/Java Gradle projects (excluding Flutter & Chrome extensions).
  static bool isPureKotlinProjectPaths(Iterable<String> repoPaths) {
    bool hasAppGradle = false;
    bool hasSettingsGradle = false;
    for (final raw in repoPaths) {
      final p = raw.replaceAll('\\', '/').toLowerCase().trim();
      if (p == 'pubspec.yaml' || p.endsWith('/pubspec.yaml')) {
        return false; // Flutter / Dart project
      }
      if (p == 'manifest.json') {
        return false; // Chrome extension
      }
      if (p == 'app/build.gradle.kts' || p == 'app/build.gradle') {
        hasAppGradle = true;
      }
      if (p == 'settings.gradle.kts' || p == 'settings.gradle') {
        hasSettingsGradle = true;
      }
    }
    return hasAppGradle && hasSettingsGradle;
  }

  Future<void> init() async {
    enabled = await storage.getLocalKotlinBuildEnabled();
    autoInstallApk = await storage.getLocalBuildAutoInstall();
    await refreshEnvStatus();
  }

  Future<void> setEnabled(bool value) async {
    enabled = value;
    await storage.setLocalKotlinBuildEnabled(value);
    if (value) {
      await ensureBuilderScriptsOnDisk();
      await refreshEnvStatus();
    }
    notifyListeners();
  }

  Future<void> setAutoInstallApk(bool value) async {
    autoInstallApk = value;
    await storage.setLocalBuildAutoInstall(value);
    notifyListeners();
  }

  Future<LocalBuilderEnvStatus> refreshEnvStatus() async {
    final installed = await nativeBridge.isTermuxInstalled();
    final perm = installed ? await nativeBridge.hasTermuxRunCommandPermission() : false;
    bool ready = false;
    String detail = '';
    try {
      final f = File(readyMarkerPath);
      if (f.existsSync()) {
        final raw = f.readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic> && decoded['ready'] == true) {
          ready = true;
          final jdk = (decoded['jdk'] ?? 'JDK 17').toString();
          final sdk = (decoded['sdk'] ?? 'API 35').toString();
          detail = 'Sẵn sàng ($jdk • $sdk)';
        }
      }
    } catch (_) {}

    if (!installed) {
      detail = 'Chưa cài Termux (cài từ F-Droid)';
    } else if (!perm) {
      detail = 'Chưa cấp quyền chạy lệnh Termux';
    } else if (!ready) {
      detail = 'Chưa chạy lệnh cài JDK 17 + Android SDK trong Termux';
    }

    envStatus = LocalBuilderEnvStatus(
      termuxInstalled: installed,
      runCommandGranted: perm,
      envReady: ready,
      detail: detail,
    );
    notifyListeners();
    return envStatus;
  }

  Future<void> ensureBuilderScriptsOnDisk() async {
    try {
      Directory(builderDirPath).createSync(recursive: true);
      Directory(jobsDirPath).createSync(recursive: true);
      Directory(queueDirPath).createSync(recursive: true);
      Directory(apksDirPath).createSync(recursive: true);
      File(setupScriptPath).writeAsStringSync(_setupScriptContent);
      File(buildScriptPath).writeAsStringSync(_buildScriptContent);
      File(daemonScriptPath).writeAsStringSync(_daemonScriptContent);
    } catch (_) {}
  }

  Future<LocalBuildResult> buildKotlinZipLocally({
    required String zipPath,
    required String repoFullName,
    required String repoName,
    required String versionName,
    void Function(String stage, int percent)? onStage,
  }) async {
    await ensureBuilderScriptsOnDisk();
    final jobId = '${DateTime.now().millisecondsSinceEpoch}_${repoName.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')}';
    final jobEnvPath = '$jobsDirPath/$jobId.env';
    final statusPath = '$jobsDirPath/$jobId.status';
    final logPath = '$jobsDirPath/$jobId.log';
    final errSummaryPath = '$jobsDirPath/$jobId.err';
    final cleanVer = versionName.trim().isEmpty
        ? 'local'
        : versionName.trim().replaceFirst(RegExp(r'^[vV]'), '');

    String shQuote(String v) {
      final sq = String.fromCharCode(39);
      final dq = String.fromCharCode(34);
      final esc = '$sq$dq$sq$dq$sq';
      return '$sq${v.replaceAll(sq, esc)}$sq';
    }

    final envContent = [
      'ZIP_PATH=${shQuote(zipPath)}',
      'REPO_FULL_NAME=${shQuote(repoFullName)}',
      'REPO_NAME=${shQuote(repoName)}',
      'VERSION_NAME=${shQuote(cleanVer)}',
      'STATUS_FILE=${shQuote(statusPath)}',
      'LOG_FILE=${shQuote(logPath)}',
      'ERR_FILE=${shQuote(errSummaryPath)}',
      'OUT_APK_DIR=${shQuote(apksDirPath)}',
    ].join('\n');

    File(jobEnvPath).writeAsStringSync('$envContent\n');
    File(statusPath).writeAsStringSync('status=queued\nstage=Đang gửi lệnh sang Termux...\npercent=5\n');
    // Also place an atomic queue copy so dnt_daemon.sh picks it up even if HyperOS blocks RUN_COMMAND
    final qTmp = File('$queueDirPath/$jobId.tmp');
    qTmp.writeAsStringSync('$envContent\n');
    qTmp.renameSync('$queueDirPath/$jobId.env');

    isBuilding = true;
    activeBuildRepo = repoFullName;
    activeBuildStage = 'Đang khởi chạy động cơ Termux...';
    notifyListeners();
    onStage?.call(activeBuildStage, 5);

    final startedAt = DateTime.now();
    try {
      final launch = await nativeBridge.runTermuxCommand(
        commandPath: '/data/data/com.termux/files/usr/bin/bash',
        arguments: <String>[
          '/data/data/com.termux/files/home/dnt_build.sh',
          jobEnvPath,
        ],
        background: true,
      );
      if (launch['ok'] != true) {
        final err = (launch['error'] ?? 'Không thể gọi Termux RUN_COMMAND').toString();
        // Still wait briefly in case Termux background daemon picks up the queued job
        bool pickedByDaemon = false;
        for (int w = 0; w < 6; w++) {
          await Future.delayed(const Duration(milliseconds: 1000));
          final st = (_parseKeyValueFile(statusPath)['status'] ?? 'queued').trim();
          if (st != 'queued') {
            pickedByDaemon = true;
            break;
          }
        }
        if (!pickedByDaemon) {
          try {
            File('$queueDirPath/$jobId.env').deleteSync();
          } catch (_) {}
          return LocalBuildResult(
            success: false,
            isEnvError: true,
            apkPath: null,
            durationSec: DateTime.now().difference(startedAt).inSeconds,
            errorSummary:
                'HyperOS chặn gọi nền Termux ($err). Hãy bật Tự khởi chạy + Hiển thị trên ứng dụng khác cho Termux.',
            logPath: logPath,
          );
        }
      }

      // Poll status file until success/failed or timeout (10 min max)
      final deadline = DateTime.now().add(const Duration(minutes: 10));
      int stuckQueuedSec = 0;
      while (DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 1200));
        final map = _parseKeyValueFile(statusPath);
        final st = (map['status'] ?? 'queued').trim();
        final stage = (map['stage'] ?? '').trim();
        final pct = int.tryParse((map['percent'] ?? '').trim()) ?? 20;

        if (stage.isNotEmpty && stage != activeBuildStage) {
          activeBuildStage = stage;
          notifyListeners();
        }
        onStage?.call(
          stage.isNotEmpty ? stage : 'Đang biên dịch Kotlin trên máy...',
          pct.clamp(5, 98),
        );

        if (st == 'queued') {
          stuckQueuedSec++;
          if (stuckQueuedSec >= 10) {
            try {
              File('$queueDirPath/$jobId.env').deleteSync();
            } catch (_) {}
            return LocalBuildResult(
              success: false,
              isEnvError: true,
              apkPath: null,
              durationSec: DateTime.now().difference(startedAt).inSeconds,
              errorSummary:
                  'Termux không phản hồi sau 12 giây (HyperOS thường chặn dịch vụ nền nếu chưa bật Tự khởi chạy & Hiển thị trên ứng dụng khác cho Termux).',
              logPath: logPath,
            );
          }
          continue;
        }

        if (st == 'success') {
          final apkPath = (map['apk_path'] ?? '').trim();
          final dur = int.tryParse((map['duration_sec'] ?? '').trim()) ??
              DateTime.now().difference(startedAt).inSeconds;
          return LocalBuildResult(
            success: apkPath.isNotEmpty && File(apkPath).existsSync(),
            apkPath: apkPath.isNotEmpty ? apkPath : null,
            durationSec: dur,
            errorSummary: '',
            logPath: logPath,
          );
        }

        if (st == 'failed') {
          final dur = int.tryParse((map['duration_sec'] ?? '').trim()) ??
              DateTime.now().difference(startedAt).inSeconds;
          String errText = '';
          try {
            final ef = File(errSummaryPath);
            if (ef.existsSync()) {
              errText = ef.readAsStringSync().trim();
            }
          } catch (_) {}
          if (errText.isEmpty) {
            errText = (map['error'] ?? 'Build thất bại — xem log tại $logPath').trim();
          }
          return LocalBuildResult(
            success: false,
            apkPath: null,
            durationSec: dur,
            errorSummary: errText,
            logPath: logPath,
          );
        }
      }

      return LocalBuildResult(
        success: false,
        apkPath: null,
        durationSec: DateTime.now().difference(startedAt).inSeconds,
        errorSummary: 'Quá thời gian chờ build trên điện thoại (10 phút).',
        logPath: logPath,
      );
    } finally {
      isBuilding = false;
      activeBuildRepo = '';
      activeBuildStage = '';
      notifyListeners();
    }
  }

  /// Keeps only the [keepCount] newest locally-built APKs for [repoName] in DNT_Builder/apks/
  /// (mirroring GitHub Release retention) and deletes older APKs.
  Future<({int deletedCount, int freedBytes})> pruneLocalApksForRepo(
    String repoName, {
    required int keepCount,
  }) async {
    if (keepCount < 1 || repoName.trim().isEmpty) {
      return (deletedCount: 0, freedBytes: 0);
    }
    int deleted = 0;
    int freed = 0;
    try {
      final dir = Directory(apksDirPath);
      if (!dir.existsSync()) return (deletedCount: 0, freedBytes: 0);
      final prefix = '${repoName.trim().toLowerCase()}-';
      final matches = <MapEntry<File, FileStat>>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last.toLowerCase()
            : entity.path.split('/').last.toLowerCase();
        if (name.startsWith(prefix) && name.endsWith('.apk')) {
          try {
            matches.add(MapEntry(entity, entity.statSync()));
          } catch (_) {}
        }
      }
      if (matches.length <= keepCount) return (deletedCount: 0, freedBytes: 0);
      matches.sort((a, b) => b.value.modified.compareTo(a.value.modified));
      for (final old in matches.sublist(keepCount)) {
        try {
          final sz = old.value.size;
          old.key.deleteSync();
          deleted++;
          freed += sz;
        } catch (_) {}
      }
    } catch (_) {}
    return (deletedCount: deleted, freedBytes: freed);
  }

  /// Keeps only the [keepNewestJobs] most recent build job log sets in DNT_Builder/jobs/.
  Future<({int deletedFiles, int freedBytes})> pruneOldJobLogs({
    int keepNewestJobs = 5,
  }) async {
    int deleted = 0;
    int freed = 0;
    try {
      final dir = Directory(jobsDirPath);
      if (!dir.existsSync()) return (deletedFiles: 0, freedBytes: 0);
      final groups = <String, List<MapEntry<File, FileStat>>>{};
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.split('/').last;
        final dot = name.lastIndexOf('.');
        final base = dot > 0 ? name.substring(0, dot) : name;
        try {
          groups.putIfAbsent(base, () => <MapEntry<File, FileStat>>[]).add(
                MapEntry(entity, entity.statSync()),
              );
        } catch (_) {}
      }
      if (groups.length <= keepNewestJobs) return (deletedFiles: 0, freedBytes: 0);
      final entries = groups.entries.toList()
        ..sort((a, b) {
          DateTime maxA = DateTime.fromMillisecondsSinceEpoch(0);
          for (final item in a.value) {
            if (item.value.modified.isAfter(maxA)) maxA = item.value.modified;
          }
          DateTime maxB = DateTime.fromMillisecondsSinceEpoch(0);
          for (final item in b.value) {
            if (item.value.modified.isAfter(maxB)) maxB = item.value.modified;
          }
          return maxB.compareTo(maxA);
        });
      for (final oldGroup in entries.sublist(keepNewestJobs)) {
        for (final item in oldGroup.value) {
          try {
            final sz = item.value.size;
            item.key.deleteSync();
            deleted++;
            freed += sz;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return (deletedFiles: deleted, freedBytes: freed);
  }

  /// Cleans old locally-built APKs across all projects (using each project's Release keep count)
  /// plus old build job logs.
  Future<({int deletedApks, int deletedLogs, int freedBytes})> pruneAllLocalArtifacts(
    int Function(String repoName) keepCountForRepoName,
  ) async {
    int totalApks = 0;
    int totalBytes = 0;
    try {
      final dir = Directory(apksDirPath);
      if (dir.existsSync()) {
        final byRepo = <String, List<MapEntry<File, FileStat>>>{};
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.path.split('/').last;
          if (!name.toLowerCase().endsWith('.apk')) continue;
          final m = RegExp(r'^(.+?)-v?\d', caseSensitive: false).firstMatch(name);
          final repoKey = (m?.group(1) ?? name.replaceAll(RegExp(r'\.apk$', caseSensitive: false), '')).trim();
          if (repoKey.isEmpty) continue;
          try {
            byRepo.putIfAbsent(repoKey.toLowerCase(), () => <MapEntry<File, FileStat>>[]).add(
                  MapEntry(entity, entity.statSync()),
                );
          } catch (_) {}
        }
        for (final entry in byRepo.entries) {
          final keep = keepCountForRepoName(entry.key);
          if (keep < 1 || entry.value.length <= keep) continue;
          entry.value.sort((a, b) => b.value.modified.compareTo(a.value.modified));
          for (final old in entry.value.sublist(keep)) {
            try {
              final sz = old.value.size;
              old.key.deleteSync();
              totalApks++;
              totalBytes += sz;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    final logRes = await pruneOldJobLogs(keepNewestJobs: 5);
    return (
      deletedApks: totalApks,
      deletedLogs: logRes.deletedFiles,
      freedBytes: totalBytes + logRes.freedBytes,
    );
  }

  Map<String, String> _parseKeyValueFile(String path) {
    final out = <String, String>{};
    try {
      final f = File(path);
      if (!f.existsSync()) return out;
      for (final line in f.readAsLinesSync()) {
        final idx = line.indexOf('=');
        if (idx <= 0) continue;
        final k = line.substring(0, idx).trim();
        final v = line.substring(idx + 1).trim();
        out[k] = v;
      }
    } catch (_) {}
    return out;
  }

  static const String _setupScriptContent = r'''#!/data/data/com.termux/files/usr/bin/bash
set -e
echo "=========================================="
echo "  DNT Local Kotlin Builder - Termux Setup "
echo "=========================================="

mkdir -p "$HOME/.termux" "$HOME/dnt-builds" "$HOME/android-sdk/cmdline-tools"

# 1. Enable allow-external-apps=true so GitHub Push - DNT can run background builds
if [ -f "$HOME/.termux/termux.properties" ]; then
  if grep -q "allow-external-apps" "$HOME/.termux/termux.properties"; then
    sed -i 's/.*allow-external-apps.*/allow-external-apps = true/' "$HOME/.termux/termux.properties"
  else
    echo "allow-external-apps = true" >> "$HOME/.termux/termux.properties"
  fi
else
  echo "allow-external-apps = true" > "$HOME/.termux/termux.properties"
fi
termux-reload-settings || true

# 2. Install OpenJDK 17 + ARM64 aapt2 + tools
echo "[1/4] Cai dat OpenJDK 17, aapt2 ARM64, unzip, rsync..."
pkg update -y
pkg install -y openjdk-17 aapt2 unzip zip curl wget rsync

# 3. Install Android SDK command-line tools + API 35 & 34
export JAVA_HOME="${PREFIX}/lib/jvm/java-17-openjdk"
if [ ! -d "$JAVA_HOME" ]; then
  JAVA_HOME="${PREFIX}/opt/openjdk"
fi
export ANDROID_HOME="$HOME/android-sdk"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"

if [ ! -x "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" ]; then
  echo "[2/4] Tai Android SDK cmdline-tools..."
  TMP_ZIP="$HOME/cmdline-tools.zip"
  curl -L -o "$TMP_ZIP" "https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"
  rm -rf "$HOME/tmp_cmdline"
  mkdir -p "$HOME/tmp_cmdline"
  unzip -q "$TMP_ZIP" -d "$HOME/tmp_cmdline"
  rm -rf "$ANDROID_HOME/cmdline-tools/latest"
  mv "$HOME/tmp_cmdline/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf "$HOME/tmp_cmdline" "$TMP_ZIP"
fi

echo "[3/4] Cai Android SDK platforms (API 35 & 34) + build-tools..."
yes | "$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_HOME" --licenses >/dev/null 2>&1 || true
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" --sdk_root="$ANDROID_HOME" \
  "platforms;android-35" \
  "platforms;android-34" \
  "build-tools;35.0.0"

# 4. Install dnt_build.sh into Termux home + write readiness marker
echo "[4/4] Cai script build tu dong..."
cp -f /sdcard/Download/DNT_Builder/dnt_build.sh "$HOME/dnt_build.sh"
chmod +x "$HOME/dnt_build.sh"

AAPT2_PATH="$(command -v aapt2 || echo "${PREFIX}/bin/aapt2")"
cat > /sdcard/Download/DNT_Builder/ready.json <<EOF
{"ready":true,"jdk":"OpenJDK 17","sdk":"API 34/35","aapt2":"$AAPT2_PATH","updatedAt":$(date +%s)}
EOF

echo ""
echo "=========================================="
echo "  HOAN TAT 100%! Quay lai GitHub Push - DNT"
echo "  va bam 'Kiem tra lai' la build duoc ngay!"
echo "=========================================="
''';

  static const String _buildScriptContent = r'''#!/data/data/com.termux/files/usr/bin/bash
set -o pipefail

JOB_ENV="$1"
if [ -z "$JOB_ENV" ] || [ ! -f "$JOB_ENV" ]; then
  echo "Missing job env file"
  exit 1
fi

# shellcheck disable=SC1090
source "$JOB_ENV"

# Atomic lock so RUN_COMMAND and dnt_daemon.sh never run the same job twice
LOCK_DIR="${STATUS_FILE}.lock"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  exit 0
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

START_TS=$(date +%s)
update_status() {
  local st="$1"
  local msg="$2"
  local pct="$3"
  local extra="$4"
  {
    echo "status=$st"
    echo "stage=$msg"
    echo "percent=$pct"
    if [ -n "$extra" ]; then
      echo "$extra"
    fi
  } > "$STATUS_FILE"
}

export PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
export HOME="${HOME:-/data/data/com.termux/files/home}"
export JAVA_HOME="${PREFIX}/lib/jvm/java-17-openjdk"
if [ ! -d "$JAVA_HOME" ]; then
  JAVA_HOME="${PREFIX}/opt/openjdk"
fi
export ANDROID_HOME="$HOME/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$JAVA_HOME/bin:$PREFIX/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"

AAPT2_BIN="$(command -v aapt2 || echo "${PREFIX}/bin/aapt2")"
WORK_DIR="$HOME/dnt-builds/$REPO_NAME"
TMP_UNZIP="$HOME/dnt-builds/.tmp_${REPO_NAME}_$$"

update_status "running" "Đang giải nén & đồng bộ mã nguồn..." "15" ""
mkdir -p "$WORK_DIR" "$OUT_APK_DIR"
rm -rf "$TMP_UNZIP"
mkdir -p "$TMP_UNZIP"

if ! unzip -q -o "$ZIP_PATH" -d "$TMP_UNZIP" > "$LOG_FILE" 2>&1; then
  DUR=$(( $(date +%s) - START_TS ))
  echo "Không thể giải nén file ZIP: $ZIP_PATH" > "$ERR_FILE"
  update_status "failed" "Giải nén ZIP thất bại" "100" "duration_sec=$DUR"
  rm -rf "$TMP_UNZIP"
  exit 1
fi

# Detect single root wrapper folder
SRC_ROOT="$TMP_UNZIP"
TOP_COUNT=$(find "$TMP_UNZIP" -mindepth 1 -maxdepth 1 ! -name '__MACOSX' | wc -l)
if [ "$TOP_COUNT" -eq 1 ]; then
  ONLY_ITEM=$(find "$TMP_UNZIP" -mindepth 1 -maxdepth 1 ! -name '__MACOSX' | head -n 1)
  if [ -d "$ONLY_ITEM" ] && { [ -f "$ONLY_ITEM/settings.gradle.kts" ] || [ -f "$ONLY_ITEM/settings.gradle" ]; }; then
    SRC_ROOT="$ONLY_ITEM"
  fi
fi

# Incremental sync: preserve .gradle, build, app/build for 15-40s builds!
if command -v rsync >/dev/null 2>&1; then
  rsync -a --delete \
    --exclude='.gradle/' \
    --exclude='build/' \
    --exclude='app/build/' \
    --exclude='local.properties' \
    "$SRC_ROOT/" "$WORK_DIR/" >> "$LOG_FILE" 2>&1
else
  cp -rf "$SRC_ROOT/." "$WORK_DIR/" >> "$LOG_FILE" 2>&1
fi
rm -rf "$TMP_UNZIP"

echo "sdk.dir=$ANDROID_HOME" > "$WORK_DIR/local.properties"

update_status "running" "Đang biên dịch Kotlin trên Redmi K70..." "45" ""
cd "$WORK_DIR" || exit 1

if [ -f "./gradlew" ]; then
  chmod +x ./gradlew
  GRADLE_CMD="./gradlew"
else
  GRADLE_CMD="gradle"
fi

$GRADLE_CMD assembleRelease \
  -Pandroid.aapt2FromMavenOverride="$AAPT2_BIN" \
  --daemon --parallel --build-cache --no-configuration-cache \
  >> "$LOG_FILE" 2>&1
BUILD_RC=$?

DUR=$(( $(date +%s) - START_TS ))

if [ "$BUILD_RC" -ne 0 ]; then
  grep -E "^e: |FAILURE:|Execution failed|Unresolved reference|Compilation error|What went wrong:|ERROR:|> Task .* FAILED" "$LOG_FILE" | tail -n 35 > "$ERR_FILE" || true
  if [ ! -s "$ERR_FILE" ]; then
    tail -n 30 "$LOG_FILE" > "$ERR_FILE" || true
  fi
  update_status "failed" "Biên dịch Kotlin bị lỗi (${DUR}s)" "100" "duration_sec=$DUR"
  exit 1
fi

update_status "running" "Đang đóng gói APK đã ký..." "90" ""
BUILT_APK=$(find "$WORK_DIR/app/build/outputs/apk/release" -type f -name "*.apk" 2>/dev/null | head -n 1)
if [ -z "$BUILT_APK" ] || [ ! -f "$BUILT_APK" ]; then
  echo "Build xong nhưng không tìm thấy file APK trong app/build/outputs/apk/release/" > "$ERR_FILE"
  update_status "failed" "Không tìm thấy file APK đầu ra" "100" "duration_sec=$DUR"
  exit 1
fi

OUT_APK="$OUT_APK_DIR/${REPO_NAME}-v${VERSION_NAME}.apk"
cp -f "$BUILT_APK" "$OUT_APK"
update_status "success" "Hoàn tất build trên máy (${DUR}s)" "100" "$(printf 'duration_sec=%s\napk_path=%s' "$DUR" "$OUT_APK")"
exit 0
''';

  static const String _daemonScriptContent = r'''#!/data/data/com.termux/files/usr/bin/bash
echo "=========================================="
echo "  DNT Local Kotlin Builder Daemon (0% CPU)"
echo "  Dang cho lenh build tu GitHub Push - DNT"
echo "=========================================="
termux-wake-lock 2>/dev/null || true
QUEUE_DIR="/sdcard/Download/DNT_Builder/queue"
mkdir -p "$QUEUE_DIR"
while true; do
  for f in "$QUEUE_DIR"/*.env; do
    [ -f "$f" ] || continue
    CLAIMED="${f}.running"
    mv "$f" "$CLAIMED" 2>/dev/null || continue
    echo "[$(date +%H:%M:%S)] Nhan lenh build: $(basename "$f")"
    bash /sdcard/Download/DNT_Builder/dnt_build.sh "$CLAIMED"
    rm -f "$CLAIMED"
  done
  sleep 1
done
''';
}
