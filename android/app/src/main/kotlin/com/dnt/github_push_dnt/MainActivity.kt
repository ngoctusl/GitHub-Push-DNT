package com.dnt.github_push_dnt

import android.Manifest
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.FileObserver
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private val activeAlertSummaries = LinkedHashMap<Int, Triple<String, String, String>>()
        @Volatile
        var isAppInForeground: Boolean = false
        @Volatile
        private var activeInstance: MainActivity? = null

        fun notifyGeminiZipSaved() {
            val act = activeInstance ?: return
            act.watcherHandler.postDelayed({
                try {
                    act.methodChannel?.invokeMethod("nativeBackgroundTick", "gemini_zip_saved")
                } catch (_: Exception) {}
            }, 350L)
        }
    }

    private var bgOverlayKeepAliveView: android.view.View? = null

    private fun attachBgOverlayKeepAlive() {
        if (bgOverlayKeepAliveView != null) return
        if (!GeminiPlatformView.continuousZipWatchEnabled) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) return
        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as android.view.WindowManager
            val v = android.view.View(applicationContext)
            val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            } else {
                @Suppress("DEPRECATION")
                android.view.WindowManager.LayoutParams.TYPE_PHONE
            }
            val lp = android.view.WindowManager.LayoutParams(
                1,
                1,
                type,
                android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                android.graphics.PixelFormat.TRANSLUCENT
            ).apply {
                gravity = android.view.Gravity.TOP or android.view.Gravity.START
                x = 0
                y = 0
            }
            wm.addView(v, lp)
            bgOverlayKeepAliveView = v
            GeminiPlatformView.activeInstance?.keepAllWebViewsResumed()
        } catch (_: Exception) {}
    }

    private fun detachBgOverlayKeepAlive() {
        val v = bgOverlayKeepAliveView ?: return
        bgOverlayKeepAliveView = null
        try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as android.view.WindowManager
            wm.removeViewImmediate(v)
        } catch (_: Exception) {}
    }

    override fun onResume() {
        super.onResume()
        detachBgOverlayKeepAlive()
        try { GeminiPlatformView.activeInstance?.kickContinuousZipWatch() } catch (_: Exception) {}
        activeInstance = this
        isAppInForeground = true
        try { BuildMonitorService.ensureChannels(this) } catch (_: Exception) {}
        try {
            val pending = GeminiBackgroundWorker.consumePendingFallback()
            if (pending != null) {
                watcherHandler.postDelayed({
                    val inst = GeminiPlatformView.activeInstance
                    if (inst != null) {
                        inst.sendErrorPrompt(pending.first, pending.second, true)
                    } else {
                        GeminiBackgroundWorker.savePendingFallback(pending.first, pending.second)
                    }
                }, 700L)
            } else if (GeminiBackgroundWorker.hasPendingErrorOutbox(applicationContext)) {
                watcherHandler.postDelayed({
                    GeminiBackgroundWorker.processOutbox(applicationContext)
                }, 1200L)
            }
        } catch (_: Exception) {}
    }

    override fun onPause() {
        isAppInForeground = false
        super.onPause()
        attachBgOverlayKeepAlive()
    }

    override fun onDestroy() {
        detachBgOverlayKeepAlive()
        super.onDestroy()
    }

    private val channelName = "com.dnt.github_push_dnt/native"
    private val notifReqCode = 20261
    private var methodChannel: MethodChannel? = null
    private var pendingOpenTab: String? = null
    private val watcherHandler = Handler(Looper.getMainLooper())
    private var downloadObserver: FileObserver? = null
    private var lastZipEventMs: Long = 0L
    private var watcherRunning: Boolean = false

    private val watcherHeartbeat = object : Runnable {
        override fun run() {
            if (!watcherRunning) return
            try {
                methodChannel?.invokeMethod("nativeBackgroundTick", "heartbeat")
            } catch (_: Exception) {}
            watcherHandler.postDelayed(this, 15_000L)
        }
    }

    private fun startSilentInProcessWatcher() {
        if (watcherRunning) return
        watcherRunning = true
        watcherHandler.removeCallbacks(watcherHeartbeat)
        watcherHandler.postDelayed(watcherHeartbeat, 15_000L)
        try {
            downloadObserver?.stopWatching()
            val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (dlDir != null && dlDir.exists()) {
                val mask = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO or FileObserver.CREATE
                @Suppress("DEPRECATION")
                val obs = object : FileObserver(dlDir.absolutePath, mask) {
                    override fun onEvent(event: Int, path: String?) {
                        if (path == null || !path.lowercase().endsWith(".zip")) return
                        val now = System.currentTimeMillis()
                        if (now - lastZipEventMs < 600L) return
                        lastZipEventMs = now
                        watcherHandler.postDelayed({
                            try {
                                methodChannel?.invokeMethod("nativeBackgroundTick", "file_event")
                            } catch (_: Exception) {}
                        }, 450L)
                    }
                }
                obs.startWatching()
                downloadObserver = obs
            }
        } catch (_: Exception) {}
    }

    private fun stopSilentInProcessWatcher() {
        watcherRunning = false
        watcherHandler.removeCallbacks(watcherHeartbeat)
        try {
            downloadObserver?.stopWatching()
        } catch (_: Exception) {}
        downloadObserver = null
    }

    private fun captureOpenTab(intent: Intent?) {
        val apkPath = intent?.getStringExtra("install_apk_path")
        if (!apkPath.isNullOrEmpty()) {
            intent.removeExtra("install_apk_path")
            installApkFile(apkPath)
        }
        val tab = intent?.getStringExtra("open_tab")
        if (!tab.isNullOrEmpty()) {
            pendingOpenTab = tab
            methodChannel?.invokeMethod("openTab", tab)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        BuildMonitorService.ensureChannels(this)
        captureOpenTab(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureOpenTab(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.dnt.github_push_dnt/gemini_webview",
            GeminiPlatformViewFactory(this)
        )
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = ch
        BuildMonitorService.onNativeBackgroundTick = { reason ->
            runOnUiThread {
                try {
                    methodChannel?.invokeMethod("nativeBackgroundTick", reason)
                } catch (_: Exception) {}
            }
        }
        GeminiPlatformView.onUrlChanged = { url ->
            runOnUiThread {
                try {
                    methodChannel?.invokeMethod("geminiUrlChanged", url)
                } catch (_: Exception) {}
            }
        }
        GeminiPlatformView.onWatchStatus = { status ->
            runOnUiThread {
                try {
                    methodChannel?.invokeMethod("geminiWatchStatus", status)
                } catch (_: Exception) {}
            }
        }
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumePendingOpenTab" -> {
                    val tab = pendingOpenTab
                    pendingOpenTab = null
                    result.success(tab)
                }
                "requestNotificationPermission" -> {
                    val granted = requestNotifPermissionIfNeeded()
                    result.success(granted)
                }
                "showAlertNotification" -> {
                    val id = call.argument<Int>("id") ?: (System.currentTimeMillis() % 100000).toInt()
                    val title = call.argument<String>("title") ?: "GitHub Push - DNT"
                    val body = call.argument<String>("body") ?: ""
                    val isError = call.argument<Boolean>("isError") ?: false
                    val status = call.argument<String>("status") ?: if (isError) "error" else "success"
                    val openTab = call.argument<String>("openTab") ?: "projects"
                    val progress = call.argument<Int>("progress") ?: -1
                    val silentUpdate = call.argument<Boolean>("silentUpdate") ?: false
                    showAlertNotification(id, title, body, status, openTab, progress, silentUpdate)
                    result.success(true)
                }
                "showUpdateProgressNotification" -> {
                    val title = call.argument<String>("title") ?: "Đang tải bản cập nhật"
                    val body = call.argument<String>("body") ?: ""
                    val progress = call.argument<Int>("progress") ?: -1
                    BuildMonitorService.postUpdateProgressNotification(this, title, body, progress)
                    result.success(true)
                }
                "showUpdateReadyNotification" -> {
                    val title = call.argument<String>("title") ?: "Đã tải xong bản cập nhật mới"
                    val body = call.argument<String>("body") ?: "Chạm để cài đặt ngay"
                    val apkPath = call.argument<String>("apkPath") ?: ""
                    BuildMonitorService.postUpdateReadyNotificationStatic(this, title, body, apkPath)
                    result.success(true)
                }
                "getAppFilesDir" -> {
                    result.success(filesDir.absolutePath)
                }
                "verifyApkIntegrity" -> {
                    val filePath = call.argument<String>("path") ?: ""
                    val expectedSize = (call.argument<Number>("expectedSize"))?.toLong() ?: 0L
                    val expectedSha256 = call.argument<String>("expectedSha256") ?: ""
                    Thread {
                        val ok = BuildMonitorService.verifyApkIntegrityStatic(
                            applicationContext,
                            filePath,
                            expectedSize,
                            expectedSha256
                        )
                        runOnUiThread {
                            try { result.success(ok) } catch (_: Exception) {}
                        }
                    }.start()
                }
                "getNetworkType" -> {
                    result.success(getCurrentNetworkType())
                }
                "startMonitorService" -> {
                    // Zero permanent watcher notification: stop any legacy foreground service & run silent in-process observer
                    try {
                        stopService(Intent(this, BuildMonitorService::class.java))
                        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        mgr.cancel(BuildMonitorService.NOTIF_ID_SERVICE)
                    } catch (_: Exception) {}
                    startSilentInProcessWatcher()
                    result.success(true)
                }
                "syncActiveBuilds" -> {
                    val token = call.argument<String>("token") ?: ""
                    val runsJson = call.argument<String>("runsJson") ?: "[]"
                    BuildMonitorService.saveActiveBuilds(this, token, runsJson)
                    val hasActive = try {
                        org.json.JSONArray(runsJson).length() > 0
                    } catch (_: Exception) { false }
                    if (hasActive && token.isNotEmpty()) {
                        val svcIntent = Intent(this, BuildMonitorService::class.java).apply {
                            action = BuildMonitorService.ACTION_SYNC_ACTIVE_BUILDS
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                ContextCompat.startForegroundService(this, svcIntent)
                            } else {
                                startService(svcIntent)
                            }
                        } catch (_: Exception) {}
                    } else if (!GeminiBackgroundWorker.isRunning) {
                        try {
                            stopService(Intent(this, BuildMonitorService::class.java))
                        } catch (_: Exception) {}
                    }
                    result.success(true)
                }
                "stopMonitorService" -> {
                    stopSilentInProcessWatcher()
                    try {
                        stopService(Intent(this, BuildMonitorService::class.java))
                        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                        mgr.cancel(BuildMonitorService.NOTIF_ID_SERVICE)
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "installApk" -> {
                    val filePath = call.argument<String>("path")
                    if (filePath.isNullOrEmpty()) {
                        result.error("INVALID_PATH", "Đường dẫn APK trống", null)
                    } else {
                        val ok = installApkFile(filePath)
                        result.success(ok)
                    }
                }
                "geminiLoadUrl" -> {
                    val url = call.argument<String>("url") ?: "https://gemini.google.com/app"
                    GeminiPlatformView.activeInstance?.loadUrl(url)
                    result.success(true)
                }
                "geminiReload" -> {
                    GeminiPlatformView.activeInstance?.reload()
                    result.success(true)
                }
                "geminiGetCurrentUrl" -> {
                    result.success(GeminiPlatformView.activeInstance?.currentUrl() ?: "https://gemini.google.com/app")
                }
                "geminiSetContinuousZipWatch" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val restrict = call.argument<Boolean>("restrictToAllowedUrls") ?: false
                    val rawUrls = call.argument<List<*>>("allowedUrls") ?: emptyList<Any>()
                    val urls = rawUrls.mapNotNull { it?.toString()?.trim() }.filter { it.isNotEmpty() }
                    val rawVers = call.argument<Map<*, *>>("projectVersions") ?: emptyMap<Any, Any>()
                    val normVers = HashMap<String, String>()
                    for ((k, v) in rawVers) {
                        val ku = GeminiPlatformView.normalizeChatUrl(k?.toString())
                        val vs = v?.toString()?.trim() ?: ""
                        if (ku.isNotEmpty() && vs.isNotEmpty()) {
                            normVers[ku] = vs
                        }
                    }
                    GeminiPlatformView.continuousZipWatchEnabled = enabled
                    GeminiPlatformView.continuousRestrictUrls = restrict
                    GeminiPlatformView.continuousAllowedUrls = urls
                    GeminiPlatformView.projectVersionsByUrl = normVers
                    GeminiPlatformView.activeInstance?.syncProjectTabs(enabled, urls)
                    result.success(true)
                }
                "geminiClearPendingError" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isNotBlank()) {
                        GeminiBackgroundWorker.clearPendingErrorForUrl(applicationContext, url)
                        GeminiPlatformView.activeInstance?.cancelPendingErrorForUrl(url)
                    }
                    result.success(true)
                }
                "geminiSendError" -> {
                    val url = call.argument<String>("url") ?: "https://gemini.google.com/app"
                    val prompt = call.argument<String>("prompt") ?: ""
                    val autoDownloadZip = call.argument<Boolean>("autoDownloadZip") ?: false
                    val inst = GeminiPlatformView.activeInstance
                    if (isAppInForeground && inst != null) {
                        inst.sendErrorPrompt(url, prompt, autoDownloadZip)
                        result.success(true)
                    } else {
                        val svcIntent = Intent(this, BuildMonitorService::class.java).apply {
                            action = BuildMonitorService.ACTION_KEEP_ALIVE_GEMINI_BG
                        }
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                ContextCompat.startForegroundService(this, svcIntent)
                            } else {
                                startService(svcIntent)
                            }
                        } catch (_: Exception) {}
                        GeminiBackgroundWorker.sendPromptHeadless(
                            context = applicationContext,
                            chatUrl = url,
                            prompt = prompt,
                            autoDownloadZip = autoDownloadZip,
                            onFinished = {
                                try {
                                    val runsLeft = BuildMonitorService.loadActiveRunsJson(applicationContext)
                                    val arr = org.json.JSONArray(runsLeft)
                                    if (arr.length() == 0 && !GeminiBackgroundWorker.isRunning) {
                                        stopService(Intent(applicationContext, BuildMonitorService::class.java))
                                    }
                                } catch (_: Exception) {}
                            }
                        )
                        result.success(true)
                    }
                }
                "openGeminiWebView" -> {
                    val url = call.argument<String>("url") ?: "https://gemini.google.com/app"
                    val prompt = call.argument<String>("prompt") ?: ""
                    val autoSend = call.argument<Boolean>("autoSend") ?: false
                    try {
                        val intent = Intent(this, GeminiWebActivity::class.java).apply {
                            putExtra(GeminiWebActivity.EXTRA_URL, url)
                            putExtra(GeminiWebActivity.EXTRA_PROMPT, prompt)
                            putExtra(GeminiWebActivity.EXTRA_AUTO_SEND, autoSend)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "isTermuxInstalled" -> {
                    val installed = try {
                        packageManager.getPackageInfo("com.termux", 0)
                        true
                    } catch (_: Exception) {
                        false
                    }
                    result.success(installed)
                }
                "openTermuxApp" -> {
                    try {
                        val launch = packageManager.getLaunchIntentForPackage("com.termux")
                        if (launch != null) {
                            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(launch)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "hasTermuxRunCommandPermission" -> {
                    val ok = ContextCompat.checkSelfPermission(
                        this,
                        "com.termux.permission.RUN_COMMAND"
                    ) == PackageManager.PERMISSION_GRANTED
                    result.success(ok)
                }
                "requestTermuxRunCommandPermission" -> {
                    try {
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf("com.termux.permission.RUN_COMMAND"),
                            20262
                        )
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "runTermuxCommand" -> {
                    val cmdPath = call.argument<String>("commandPath") ?: ""
                    val rawArgs = call.argument<List<*>>("arguments") ?: emptyList<Any>()
                    val argsArr = rawArgs.mapNotNull { it?.toString() }.toTypedArray()
                    val background = call.argument<Boolean>("background") ?: true
                    val workdir = call.argument<String>("workdir") ?: "/data/data/com.termux/files/home"
                    if (cmdPath.isBlank()) {
                        result.success(mapOf("ok" to false, "error" to "Thiếu commandPath"))
                    } else {
                        try {
                            val intent = Intent().apply {
                                setClassName("com.termux", "com.termux.app.RunCommandService")
                                action = "com.termux.RUN_COMMAND"
                                putExtra("com.termux.RUN_COMMAND_PATH", cmdPath)
                                putExtra("com.termux.RUN_COMMAND_ARGUMENTS", argsArr)
                                putExtra("com.termux.RUN_COMMAND_WORKDIR", workdir)
                                putExtra("com.termux.RUN_COMMAND_BACKGROUND", background)
                                putExtra("com.termux.RUN_COMMAND_SESSION_ACTION", "0")
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                ContextCompat.startForegroundService(this, intent)
                            } else {
                                startService(intent)
                            }
                            result.success(mapOf("ok" to true))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: e.toString())))
                        }
                    }
                }
                "openExternalUrl" -> {
                    val url = call.argument<String>("url")
                    if (url.isNullOrEmpty()) {
                        result.success(false)
                    } else {
                        try {
                            val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(browserIntent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                }
                "hasStoragePermission" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        Environment.isExternalStorageManager()
                    } else {
                        ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.READ_EXTERNAL_STORAGE
                        ) == PackageManager.PERMISSION_GRANTED
                    }
                    result.success(ok)
                }
                "requestStoragePermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        if (!Environment.isExternalStorageManager()) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                            } catch (_: Exception) {
                                val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(fallback)
                            }
                            result.success(false)
                        } else {
                            result.success(true)
                        }
                    } else {
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE),
                            20262
                        )
                        result.success(false)
                    }
                }
                "getDefaultDownloadDir" -> {
                    val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                    result.success(dir?.absolutePath ?: "/storage/emulated/0/Download")
                }
                "hasNotificationPermission" -> {
                    val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS
                        ) == PackageManager.PERMISSION_GRANTED
                    } else {
                        true
                    }
                    result.success(granted)
                }
                "openNotificationSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "hasInstallPermission" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(ok)
                }
                "requestInstallPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        } catch (_: Exception) {}
                        result.success(false)
                    } else {
                        result.success(true)
                    }
                }
                "hasBatteryOptimizationIgnored" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        pm.isIgnoringBatteryOptimizations(packageName)
                    } else {
                        true
                    }
                    result.success(ok)
                }
                "requestIgnoreBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                            try {
                                val intent = Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                            } catch (_: Exception) {
                                try {
                                    val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    startActivity(fallback)
                                } catch (_: Exception) {}
                            }
                            result.success(false)
                        } else {
                            result.success(true)
                        }
                    } else {
                        result.success(true)
                    }
                }
                "hasOverlayPermission" -> {
                    val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        Settings.canDrawOverlays(this)
                    } else {
                        true
                    }
                    result.success(ok)
                }
                "requestOverlayPermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(this)) {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                        } catch (_: Exception) {}
                        result.success(false)
                    } else {
                        result.success(true)
                    }
                }
                "openOemOtherPermissions" -> {
                    var opened = false
                    try {
                        val miui = Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                            setClassName(
                                "com.miui.securitycenter",
                                "com.miui.permcenter.permissions.PermissionsEditorActivity"
                            )
                            putExtra("extra_pkgname", packageName)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(miui)
                        opened = true
                    } catch (_: Exception) {
                        try {
                            val fallback = Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                            opened = true
                        } catch (_: Exception) {}
                    }
                    result.success(opened)
                }
                "openOemAutostartSettings" -> {
                    val opened = openOemAutostart()
                    result.success(opened)
                }
                "openAppInfoSettings" -> {
                    try {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "getDeviceBrandLabel" -> {
                    val m = (Build.MANUFACTURER ?: "").trim()
                    val model = (Build.MODEL ?: "").trim()
                    val label = if (model.lowercase().startsWith(m.lowercase())) model else "$m $model".trim()
                    result.success(if (label.isEmpty()) "Android" else label)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun openOemAutostart(): Boolean {
        val candidates = listOf(
            // Xiaomi / Redmi / Poco (HyperOS & MIUI China/Global ROM)
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            ComponentName("com.miui.securitycenter", "com.miui.powercenter.PowerSettings"),
            // Oppo / Realme / OnePlus (ColorOS / OxygenOS)
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity"),
            ComponentName("com.oplus.battery", "com.oplus.powermanager.fuelgaue.PowerUsageModelActivity"),
            ComponentName("com.oneplus.security", "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"),
            // Vivo / iQOO (OriginOS / FuntouchOS)
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"),
            // Huawei / Honor (HarmonyOS / MagicOS / EMUI)
            ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            // Samsung (OneUI)
            ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
            ComponentName("com.samsung.android.sm_cn", "com.samsung.android.sm.ui.battery.BatteryActivity")
        )
        for (comp in candidates) {
            try {
                val intent = Intent().apply {
                    component = comp
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                val resolved = packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
                if (resolved != null) {
                    startActivity(intent)
                    return true
                }
            } catch (_: Exception) {}
        }
        // Universal Android fallback: open App Info settings directly
        return try {
            val fallback = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(fallback)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun requestNotifPermissionIfNeeded(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val status = ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
            if (status != PackageManager.PERMISSION_GRANTED) {
                ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), notifReqCode)
                return false
            }
        }
        return true
    }

    private fun showAlertNotification(
        id: Int,
        title: String,
        body: String,
        status: String,
        openTab: String = "projects",
        progress: Int = -1,
        silentUpdate: Boolean = false
    ) {
        BuildMonitorService.ensureChannels(this)
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra("open_tab", openTab)
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val childPendingIntent = PendingIntent.getActivity(this, id, openIntent, pendingFlags)
        val summaryPendingIntent = PendingIntent.getActivity(
            this,
            BuildMonitorService.NOTIF_ID_GROUP_SUMMARY,
            openIntent,
            pendingFlags
        )

        // Keep stable timestamp per notification ID during silent progress updates so HyperOS never jumps/re-sorts
        val now = System.currentTimeMillis()
        val stableWhen = if (silentUpdate) {
            synchronized(BuildMonitorService.notifStartTimes) {
                BuildMonitorService.notifStartTimes[id] ?: now.also { BuildMonitorService.notifStartTimes[id] = it }
            }
        } else {
            synchronized(BuildMonitorService.notifStartTimes) {
                BuildMonitorService.notifStartTimes[id] = now
            }
            now
        }

        val coloredTitle = BuildMonitorService.formatColoredStatusTitle(status, title)
        val channelId = if (silentUpdate) BuildMonitorService.CHANNEL_PROGRESS else BuildMonitorService.CHANNEL_ALERT
        val extrasBundle = Bundle().apply {
            putString(BuildMonitorService.EXTRA_BUILD_STATUS, status)
        }

        val childBuilder = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(BuildMonitorService.statusSmallIcon(status))
            .setColor(BuildMonitorService.statusColor(status))
            .setContentTitle(coloredTitle)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .addExtras(extrasBundle)
            .setGroup(BuildMonitorService.GROUP_KEY_BUILDS)
            .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setWhen(stableWhen)
            .setShowWhen(true)
            .setOngoing(false)
            .setAutoCancel(true)
            .setContentIntent(childPendingIntent)

        if ((status == "building" || status == "uploading") && progress in 0..100) {
            childBuilder.setProgress(100, progress, false)
        }

        if (silentUpdate) {
            childBuilder
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setOnlyAlertOnce(true)
                .setSilent(true)
        } else {
            childBuilder
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setDefaults(NotificationCompat.DEFAULT_ALL)
                .setOnlyAlertOnce(false)
        }

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(BuildMonitorService.NOTIF_ID_HEADSUP)
        if (!silentUpdate) {
            // If foreground service is holding this notifId on silent CHANNEL_PROGRESS, release it first
            // and cancel the prior silent card so Android 14 / HyperOS fires a real floating heads-up banner!
            if (BuildMonitorService.currentForegroundNotifId == id && (status == "success" || status == "error")) {
                try { stopService(Intent(this, BuildMonitorService::class.java)) } catch (_: Exception) {}
            }
            try { manager.cancel(id) } catch (_: Exception) {}
        }
        manager.notify(id, childBuilder.build())

        // Inspect active child notifications in GROUP_KEY_BUILDS
        val summaryLines = mutableListOf<String>()
        var buildingCount = 0
        var successCount = 0
        var errorCount = 0

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val activeChildren = manager.activeNotifications
                .filter { sbn ->
                    sbn.id != BuildMonitorService.NOTIF_ID_GROUP_SUMMARY &&
                        sbn.id != BuildMonitorService.NOTIF_ID_SERVICE &&
                        sbn.id != BuildMonitorService.NOTIF_ID_UPDATE_READY &&
                        sbn.notification.group == BuildMonitorService.GROUP_KEY_BUILDS
                }
                .sortedByDescending { it.postTime }

            for (sbn in activeChildren) {
                val extras = sbn.notification.extras
                val st = extras.getString(BuildMonitorService.EXTRA_BUILD_STATUS) ?: "success"
                when (st) {
                    "uploading", "building" -> buildingCount++
                    "error" -> errorCount++
                    "cancelled" -> {}
                    else -> successCount++
                }
                val t = extras.getCharSequence(android.app.Notification.EXTRA_TITLE)?.toString() ?: ""
                val b = extras.getCharSequence(android.app.Notification.EXTRA_TEXT)?.toString() ?: ""
                if (t.isNotEmpty()) {
                    summaryLines.add(if (b.isNotEmpty()) "$t: $b" else t)
                }
            }
        }

        // Only show Group Summary when >= 2 notifications exist; cancel when only 1 exists
        if (summaryLines.size < 2) {
            manager.cancel(BuildMonitorService.NOTIF_ID_GROUP_SUMMARY)
            BuildMonitorService.lastSummarySignature = ""
            return
        }

        val summarySig = "${summaryLines.size}|$buildingCount|$successCount|$errorCount"
        // Skip re-posting summary on silent progress ticks if counts didn't change (prevents flicker/jumping)
        if (silentUpdate && summarySig == BuildMonitorService.lastSummarySignature) {
            return
        }
        BuildMonitorService.lastSummarySignature = summarySig

        val summaryNotif = BuildMonitorService.buildGroupSummaryNotification(
            this,
            summaryPendingIntent,
            summaryLines,
            buildingCount,
            successCount,
            errorCount,
            status
        )
        manager.notify(BuildMonitorService.NOTIF_ID_GROUP_SUMMARY, summaryNotif)
    }

    private fun showUpdateReadyNotification(
        title: String,
        body: String,
        apkPath: String
    ) {
        BuildMonitorService.ensureChannels(this)
        val installTapIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
            putExtra("install_apk_path", apkPath)
            putExtra("open_tab", "settings")
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            BuildMonitorService.NOTIF_ID_UPDATE_READY,
            installTapIntent,
            pendingFlags
        )

        val appIconBitmap = BitmapFactory.decodeResource(resources, R.drawable.ic_notif_app_icon)
        val customViews = BuildMonitorService.buildCustomRemoteViews(this, title, body, "success", -1)
        val notif = NotificationCompat.Builder(this, BuildMonitorService.CHANNEL_ALERT)
            .setSmallIcon(BuildMonitorService.statusSmallIcon("success"))
            .setLargeIcon(appIconBitmap)
            .setColor(BuildMonitorService.statusColor("success"))
            .setContentTitle(title)
            .setContentText(body)
            .setCustomContentView(customViews)
            .setCustomBigContentView(customViews)
            .setCustomHeadsUpContentView(customViews)
            .setGroup(BuildMonitorService.GROUP_KEY_UPDATE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setWhen(System.currentTimeMillis())
            .setShowWhen(true)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .addAction(0, "Cài đặt ngay", pendingIntent)
            .build()

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(BuildMonitorService.NOTIF_ID_UPDATE_READY)
        manager.notify(BuildMonitorService.NOTIF_ID_UPDATE_READY, notif)
    }

    private fun getCurrentNetworkType(): String {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val active = cm.activeNetwork ?: return "none"
                val caps = cm.getNetworkCapabilities(active) ?: return "none"
                when {
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                    else -> "none"
                }
            } else {
                @Suppress("DEPRECATION")
                val info = cm.activeNetworkInfo ?: return "none"
                @Suppress("DEPRECATION")
                if (!info.isConnected) return "none"
                @Suppress("DEPRECATION")
                when (info.type) {
                    ConnectivityManager.TYPE_WIFI, ConnectivityManager.TYPE_ETHERNET -> "wifi"
                    ConnectivityManager.TYPE_MOBILE -> "cellular"
                    else -> "none"
                }
            }
        } catch (_: Exception) {
            "any"
        }
    }

    private fun installApkFile(filePath: String): Boolean {
        val file = File(filePath)
        if (!file.exists()) return false

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (!packageManager.canRequestPackageInstalls()) {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(settingsIntent)
                return false
            }
        }

        val apkUri: Uri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            file
        )
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(apkUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(installIntent)
        return true
    }
}
