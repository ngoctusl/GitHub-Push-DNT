#!/usr/bin/env python3
"""
Configures Android native platform files for GitHub Push - DNT:
- AndroidManifest.xml (permissions, FileProvider, ForegroundService)
- res/xml/file_paths.xml
- MainActivity.kt (MethodChannel bridge for notifications, foreground service, APK installer)
- BuildMonitorService.kt (Foreground service for reliable background build tracking)
- Release signing config (keys/dnt_release.jks) for both build.gradle.kts and build.gradle
- Mipmap launcher icons from assets/icon.png
"""
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ANDROID_DIR = os.path.join(ROOT, "android")
APP_DIR = os.path.join(ANDROID_DIR, "app")
MAIN_DIR = os.path.join(APP_DIR, "src", "main")
KOTLIN_PKG_DIR = os.path.join(MAIN_DIR, "kotlin", "com", "dnt", "github_push_dnt")
RES_DIR = os.path.join(MAIN_DIR, "res")

ANDROID_MANIFEST = """<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />
    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />
    <uses-permission android:name="android.permission.WAKE_LOCK" />
    <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS" />
    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW" />
    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />
    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />
    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />

    <application
        android:label="GitHub Push - DNT"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher"
        android:usesCleartextTraffic="true">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop"
            android:taskAffinity=""
            android:theme="@style/LaunchTheme"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize">
            <meta-data
                android:name="io.flutter.embedding.android.NormalTheme"
                android:resource="@style/NormalTheme" />
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>

        <activity
            android:name=".GeminiWebActivity"
            android:exported="false"
            android:theme="@android:style/Theme.DeviceDefault.NoActionBar"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize" />

        <service
            android:name=".BuildMonitorService"
            android:enabled="true"
            android:exported="false"
            android:foregroundServiceType="dataSync" />

        <provider
            android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.fileprovider"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data
                android:name="android.support.FILE_PROVIDER_PATHS"
                android:resource="@xml/file_paths" />
        </provider>

        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>

    <queries>
        <intent>
            <action android:name="android.intent.action.PROCESS_TEXT" />
            <data android:mimeType="text/plain" />
        </intent>
    </queries>
</manifest>
"""

FILE_PATHS_XML = """<?xml version="1.0" encoding="utf-8"?>
<paths xmlns:android="http://schemas.android.com/apk/res/android">
    <cache-path name="cache" path="." />
    <external-cache-path name="external_cache" path="." />
    <files-path name="files" path="." />
    <external-files-path name="external_files" path="." />
</paths>
"""

IC_STAT_UPLOAD_XML = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M19.35,10.04C18.67,6.59 15.64,4 12,4 9.11,4 6.6,5.64 5.35,8.04 2.34,8.36 0,10.91 0,14c0,3.31 2.69,6 6,6h13c2.76,0 5,-2.24 5,-5 0,-2.64 -2.05,-4.78 -4.65,-4.96zM14,13v4h-4v-4H7l5,-5 5,5h-3z" />
</vector>
"""

NOTIF_BUILD_STATUS_XML = """<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="wrap_content"
    android:gravity="center_vertical"
    android:orientation="horizontal"
    android:paddingStart="12dp"
    android:paddingTop="10dp"
    android:paddingEnd="12dp"
    android:paddingBottom="10dp">

    <FrameLayout
        android:layout_width="44dp"
        android:layout_height="44dp"
        android:layout_marginEnd="12dp">

        <ImageView
            android:id="@+id/notif_app_icon"
            android:layout_width="40dp"
            android:layout_height="40dp"
            android:layout_gravity="center_vertical|start"
            android:contentDescription="GitHub Push - DNT"
            android:scaleType="fitCenter"
            android:src="@drawable/ic_notif_app_icon" />

        <ImageView
            android:id="@+id/notif_status_icon"
            android:layout_width="18dp"
            android:layout_height="18dp"
            android:layout_gravity="bottom|end"
            android:contentDescription="Trạng thái build"
            android:scaleType="fitCenter" />
    </FrameLayout>

    <LinearLayout
        android:layout_width="0dp"
        android:layout_height="wrap_content"
        android:layout_weight="1"
        android:orientation="vertical">

        <TextView
            android:id="@+id/notif_title"
            android:layout_width="match_parent"
            android:layout_height="wrap_content"
            android:ellipsize="end"
            android:maxLines="1"
            android:textAppearance="@style/TextAppearance.Compat.Notification.Title"
            android:textSize="15sp"
            android:textStyle="bold" />

        <TextView
            android:id="@+id/notif_body"
            android:layout_width="match_parent"
            android:layout_height="wrap_content"
            android:layout_marginTop="2dp"
            android:ellipsize="end"
            android:maxLines="2"
            android:textAppearance="@style/TextAppearance.Compat.Notification.Info"
            android:textSize="13sp" />

        <ProgressBar
            android:id="@+id/notif_progress"
            style="?android:attr/progressBarStyleHorizontal"
            android:layout_width="match_parent"
            android:layout_height="4dp"
            android:layout_marginTop="6dp"
            android:max="100"
            android:progress="0"
            android:progressTint="#2563EB"
            android:progressBackgroundTint="#332563EB"
            android:visibility="gone" />
    </LinearLayout>
</LinearLayout>
"""

NOTIF_BUILD_EXPANDED_XML = """<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:layout_width="match_parent"
    android:layout_height="wrap_content"
    android:orientation="vertical"
    android:paddingStart="12dp"
    android:paddingTop="10dp"
    android:paddingEnd="12dp"
    android:paddingBottom="10dp">

    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:gravity="center_vertical"
        android:orientation="horizontal">

        <FrameLayout
            android:layout_width="44dp"
            android:layout_height="44dp"
            android:layout_marginEnd="12dp">

            <ImageView
                android:id="@+id/notif_app_icon"
                android:layout_width="40dp"
                android:layout_height="40dp"
                android:layout_gravity="center_vertical|start"
                android:contentDescription="GitHub Push - DNT"
                android:scaleType="fitCenter"
                android:src="@drawable/ic_notif_app_icon" />

            <ImageView
                android:id="@+id/notif_status_icon"
                android:layout_width="18dp"
                android:layout_height="18dp"
                android:layout_gravity="bottom|end"
                android:contentDescription="Trạng thái build"
                android:scaleType="fitCenter" />
        </FrameLayout>

        <LinearLayout
            android:layout_width="0dp"
            android:layout_height="wrap_content"
            android:layout_weight="1"
            android:orientation="vertical">

            <TextView
                android:id="@+id/notif_title"
                android:layout_width="match_parent"
                android:layout_height="wrap_content"
                android:ellipsize="end"
                android:maxLines="1"
                android:textAppearance="@style/TextAppearance.Compat.Notification.Title"
                android:textSize="15sp"
                android:textStyle="bold" />

            <TextView
                android:id="@+id/notif_body"
                android:layout_width="match_parent"
                android:layout_height="wrap_content"
                android:layout_marginTop="2dp"
                android:ellipsize="end"
                android:maxLines="1"
                android:textAppearance="@style/TextAppearance.Compat.Notification.Info"
                android:textSize="13sp" />

            <ProgressBar
                android:id="@+id/notif_progress"
                style="?android:attr/progressBarStyleHorizontal"
                android:layout_width="match_parent"
                android:layout_height="4dp"
                android:layout_marginTop="6dp"
                android:max="100"
                android:progress="0"
                android:progressTint="#2563EB"
                android:progressBackgroundTint="#332563EB"
                android:visibility="gone" />
        </LinearLayout>
    </LinearLayout>

    <TextView
        android:id="@+id/notif_expanded_lines"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="8dp"
        android:lineSpacingExtra="3dp"
        android:maxLines="8"
        android:ellipsize="end"
        android:textAppearance="@style/TextAppearance.Compat.Notification.Info"
        android:textSize="12.5sp"
        android:visibility="gone" />
</LinearLayout>
"""

IC_STAT_DONE_XML = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M9,16.17L4.83,12l-1.42,1.41L9,19 21,7l-1.41,-1.41z" />
</vector>
"""

IC_STAT_ERROR_XML = """<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="24dp"
    android:height="24dp"
    android:viewportWidth="24"
    android:viewportHeight="24">
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="M12,2C6.48,2 2,6.48 2,12s4.48,10 10,10 10,-4.48 10,-10S17.52,2 12,2zM13,17h-2v-2h2v2zM13,13h-2V7h2v6z" />
</vector>
"""

BUILD_MONITOR_SERVICE_KT = """package com.dnt.github_push_dnt

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.FileObserver
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

class BuildMonitorService : Service() {

    data class UnifiedEntry(
        val title: String,
        val body: String,
        val status: String,
        val progress: Int = -1
    )

    data class ActiveBuildEntry(
        val notifId: Int,
        val repoFullName: String,
        val displayName: String,
        val runId: Long,
        val runNumber: Int,
        val startedAtMs: Long,
        val avgSeconds: Int,
        val transition: String,
        val percent: Int,
        val elapsedLabel: String,
        val isQueued: Boolean
    )

    companion object {
        const val CHANNEL_MONITOR = "dnt_build_monitor_min_v4"
        const val CHANNEL_PROGRESS = "dnt_build_progress_silent_v1"
        const val CHANNEL_ALERT = "dnt_build_alert_v3"
        const val GROUP_KEY_BUILDS = "com.dnt.github_push_dnt.BUILDS"
        const val GROUP_KEY_WATCHER = "com.dnt.github_push_dnt.WATCHER"
        const val GROUP_KEY_UPDATE = "com.dnt.github_push_dnt.APP_UPDATE"
        const val NOTIF_ID_GROUP_SUMMARY = 9000
        const val NOTIF_ID_SERVICE = 9001
        const val NOTIF_ID_HEADSUP = 9002
        const val NOTIF_ID_UPDATE_PROGRESS = 88887
        const val NOTIF_ID_UPDATE_READY = 88888
        const val EXTRA_BUILD_STATUS = "dnt_build_status"
        const val ACTION_SYNC_ACTIVE_BUILDS = "com.dnt.github_push_dnt.SYNC_ACTIVE_BUILDS"
        const val ACTION_KEEP_ALIVE_GEMINI_BG = "com.dnt.github_push_dnt.KEEP_ALIVE_GEMINI_BG"
        const val PREFS_ACTIVE_BUILDS = "dnt_active_builds_prefs"
        private const val KEY_TOKEN = "github_token"
        private const val KEY_RUNS_JSON = "active_runs_json"

        fun saveActiveBuilds(context: Context, token: String, runsJson: String) {
            try {
                context.getSharedPreferences(PREFS_ACTIVE_BUILDS, Context.MODE_PRIVATE)
                    .edit()
                    .putString(KEY_TOKEN, token)
                    .putString(KEY_RUNS_JSON, runsJson)
                    .apply()
            } catch (_: Exception) {}
        }

        fun loadToken(context: Context): String {
            return try {
                context.getSharedPreferences(PREFS_ACTIVE_BUILDS, Context.MODE_PRIVATE)
                    .getString(KEY_TOKEN, "") ?: ""
            } catch (_: Exception) { "" }
        }

        fun loadActiveRunsJson(context: Context): String {
            return try {
                context.getSharedPreferences(PREFS_ACTIVE_BUILDS, Context.MODE_PRIVATE)
                    .getString(KEY_RUNS_JSON, "[]") ?: "[]"
            } catch (_: Exception) { "[]" }
        }

        fun formatElapsedSec(sec: Long): String {
            val s = sec.coerceAtLeast(0L)
            val m = s / 60L
            val r = s % 60L
            return if (m > 0) "${m}p${r}s" else "${r}s"
        }

        fun formatRemainingSec(remainingSec: Long): String {
            if (remainingSec <= 5L) return "Sắp xong"
            val m = remainingSec / 60L
            val r = remainingSec % 60L
            return if (m > 0L) "~${m}p${r.toString().padStart(2, '0')}s" else "~${r}s"
        }

        @Suppress("DEPRECATION")
        fun verifyApkIntegrityStatic(
            context: Context,
            filePath: String,
            expectedSize: Long,
            expectedSha256: String
        ): Boolean {
            return try {
                val file = java.io.File(filePath)
                if (!file.exists() || !file.isFile) return false
                val len = file.length()
                if (len < 5L * 1024L * 1024L) return false
                if (expectedSize > 0L && len != expectedSize) return false

                // 1. Check ZIP/APK magic bytes PK\x03\x04
                java.io.FileInputStream(file).use { fis ->
                    val magic = ByteArray(4)
                    if (fis.read(magic) < 4) return false
                    if (magic[0].toInt() != 0x50 || magic[1].toInt() != 0x4B ||
                        magic[2].toInt() != 0x03 || magic[3].toInt() != 0x04) {
                        return false
                    }
                }

                // 2. Verify SHA-256 if 64-char hex digest is provided
                val cleanSha = expectedSha256.trim().removePrefix("sha256:").lowercase()
                if (cleanSha.length == 64) {
                    val md = java.security.MessageDigest.getInstance("SHA-256")
                    val buf = ByteArray(65536)
                    java.io.FileInputStream(file).use { fis ->
                        while (true) {
                            val n = fis.read(buf)
                            if (n <= 0) break
                            md.update(buf, 0, n)
                        }
                    }
                    val actualHex = md.digest().joinToString("") { "%02x".format(it) }
                    if (actualHex != cleanSha) return false
                }

                // 3. Verify valid ZipFile containing AndroidManifest.xml
                var hasManifest = false
                java.util.zip.ZipFile(file).use { zf ->
                    hasManifest = zf.getEntry("AndroidManifest.xml") != null
                }
                if (!hasManifest) return false

                // 4. Verify Android PackageManager can parse the archive
                val pkgInfo = context.packageManager.getPackageArchiveInfo(filePath, 0)
                pkgInfo != null
            } catch (_: Exception) {
                false
            }
        }

        fun postUpdateProgressNotification(
            context: Context,
            title: String,
            body: String,
            progress: Int
        ) {
            ensureChannels(context)
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (progress < 0) {
                manager.cancel(NOTIF_ID_UPDATE_PROGRESS)
                return
            }
            val openIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("open_tab", "settings")
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(context, NOTIF_ID_UPDATE_PROGRESS, openIntent, pendingFlags)
            val pct = progress.coerceIn(0, 100)
            val notif = NotificationCompat.Builder(context, CHANNEL_PROGRESS)
                .setSmallIcon(statusSmallIcon("building"))
                .setColor(statusColor("building"))
                .setContentTitle(title)
                .setContentText(body)
                .setProgress(100, pct, pct == 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setContentIntent(pendingIntent)
                .build()
            manager.notify(NOTIF_ID_UPDATE_PROGRESS, notif)
        }

        fun postUpdateReadyNotificationStatic(
            context: Context,
            title: String,
            body: String,
            apkPath: String
        ) {
            ensureChannels(context)
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(NOTIF_ID_UPDATE_PROGRESS)
            val installTapIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
                putExtra("install_apk_path", apkPath)
                putExtra("open_tab", "settings")
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(context, NOTIF_ID_UPDATE_READY, installTapIntent, pendingFlags)
            val appIconBitmap = BitmapFactory.decodeResource(context.resources, R.drawable.ic_notif_app_icon)
            val customViews = buildCustomRemoteViews(context, title, body, "success", -1)
            val notif = NotificationCompat.Builder(context, CHANNEL_ALERT)
                .setSmallIcon(statusSmallIcon("success"))
                .setLargeIcon(appIconBitmap)
                .setColor(statusColor("success"))
                .setContentTitle(title)
                .setContentText(body)
                .setCustomContentView(customViews)
                .setCustomBigContentView(customViews)
                .setCustomHeadsUpContentView(customViews)
                .setGroup(GROUP_KEY_UPDATE)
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
            manager.cancel(NOTIF_ID_UPDATE_READY)
            manager.notify(NOTIF_ID_UPDATE_READY, notif)
        }

        private fun isSemVerNewer(remoteTag: String, localVer: String): Boolean {
            fun parse(v: String): List<Int> {
                val clean = v.trim().removePrefix("v").removePrefix("V").split("+").first().split("-").first()
                return clean.split(".").map { it.toIntOrNull() ?: 0 }
            }
            val r = parse(remoteTag)
            val l = parse(localVer)
            val maxLen = maxOf(r.size, l.size)
            for (i in 0 until maxLen) {
                val rv = if (i < r.size) r[i] else 0
                val lv = if (i < l.size) l[i] else 0
                if (rv != lv) return rv > lv
            }
            return false
        }

        @Volatile
        private var bgUpdateInProgress = false

        fun checkAndDownloadSelfUpdateBackground(context: Context, token: String) {
            if (bgUpdateInProgress) return
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val autoEnabled = prefs.getBoolean("flutter.dnt_auto_download_update", true)
            if (!autoEnabled) return
            val updateRepo = (prefs.getString("flutter.dnt_update_repo", "ngoctusl/GitHub-Push-DNT") ?: "ngoctusl/GitHub-Push-DNT").trim()
            if (!updateRepo.contains("/")) return

            bgUpdateInProgress = true
            try {
                val currentVer = try {
                    context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "1.0.0"
                } catch (_: Exception) { "1.0.0" }

                val savedEtag = prefs.getString("flutter.dnt_update_etag", null)
                val savedJson = prefs.getString("flutter.dnt_update_cache_json", null)
                var relJson: JSONObject? = null

                val apiConn = (URL("https://api.github.com/repos/$updateRepo/releases/latest").openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    connectTimeout = 15000
                    readTimeout = 15000
                    setRequestProperty("Accept", "application/vnd.github+json")
                    setRequestProperty("User-Agent", "GitHub-Push-DNT/$currentVer")
                    if (token.isNotEmpty()) setRequestProperty("Authorization", "Bearer $token")
                    if (!savedEtag.isNullOrEmpty()) setRequestProperty("If-None-Match", savedEtag)
                }
                val code = try { apiConn.responseCode } catch (_: Exception) { -1 }
                if (code == 304 && !savedJson.isNullOrEmpty()) {
                    relJson = try { JSONObject(savedJson) } catch (_: Exception) { null }
                } else if (code == 200) {
                    val bodyStr = apiConn.inputStream.bufferedReader().use { it.readText() }
                    val newEtag = apiConn.getHeaderField("ETag")
                    prefs.edit().apply {
                        if (!newEtag.isNullOrEmpty()) putString("flutter.dnt_update_etag", newEtag)
                        putString("flutter.dnt_update_cache_json", bodyStr)
                    }.apply()
                    relJson = try { JSONObject(bodyStr) } catch (_: Exception) { null }
                }
                try { apiConn.disconnect() } catch (_: Exception) {}

                var tag = ""
                var apkName = ""
                var apkUrl = ""
                var expectedSize = 0L
                var expectedSha = ""

                if (relJson != null) {
                    tag = relJson.optString("tag_name", "").trim()
                    val assets = relJson.optJSONArray("assets")
                    if (assets != null) {
                        var fallbackAsset: JSONObject? = null
                        var preferredAsset: JSONObject? = null
                        for (i in 0 until assets.length()) {
                            val a = assets.optJSONObject(i) ?: continue
                            val n = a.optString("name", "")
                            if (!n.lowercase().endsWith(".apk")) continue
                            if (fallbackAsset == null) fallbackAsset = a
                            val nl = n.lowercase()
                            if (nl.contains("arm64") || nl.contains("universal")) {
                                preferredAsset = a
                                break
                            }
                        }
                        val chosen = preferredAsset ?: fallbackAsset
                        if (chosen != null) {
                            apkName = chosen.optString("name", "")
                            apkUrl = chosen.optString("browser_download_url", "")
                            expectedSize = chosen.optLong("size", 0L)
                            val rawDigest = chosen.optString("digest", "").trim()
                            val m = Regex("(?:sha256:)?([0-9a-fA-F]{64})").find(rawDigest)
                            expectedSha = m?.groupValues?.getOrNull(1)?.lowercase() ?: ""
                        }
                    }
                } else if (code == 403 || code == 429) {
                    // Rate-limit fallback via github.com redirect
                    val webConn = (URL("https://github.com/$updateRepo/releases/latest").openConnection() as HttpURLConnection).apply {
                        instanceFollowRedirects = false
                        connectTimeout = 15000
                        readTimeout = 15000
                        setRequestProperty("User-Agent", "GitHub-Push-DNT/$currentVer")
                    }
                    val loc = webConn.getHeaderField("Location") ?: ""
                    try { webConn.disconnect() } catch (_: Exception) {}
                    val tm = Regex("/releases/tag/([^/?#]+)").find(loc)
                    if (tm != null) {
                        tag = java.net.URLDecoder.decode(tm.groupValues[1], "UTF-8").trim()
                        val repoShort = updateRepo.substringAfter("/")
                        for (cand in listOf("$repoShort-$tag.apk", "GitHub-Push-DNT-$tag.apk", "app-release.apk")) {
                            val candUrl = "https://github.com/$updateRepo/releases/download/$tag/$cand"
                            val hConn = (URL(candUrl).openConnection() as HttpURLConnection).apply {
                                requestMethod = "HEAD"
                                instanceFollowRedirects = true
                                connectTimeout = 12000
                                readTimeout = 12000
                                setRequestProperty("User-Agent", "GitHub-Push-DNT/$currentVer")
                            }
                            val hc = try { hConn.responseCode } catch (_: Exception) { -1 }
                            val hLen = hConn.contentLengthLong
                            try { hConn.disconnect() } catch (_: Exception) {}
                            if (hc in 200..299) {
                                apkName = cand
                                apkUrl = candUrl
                                expectedSize = if (hLen > 0L) hLen else 0L
                                break
                            }
                        }
                    }
                }

                if (tag.isEmpty() || apkUrl.isEmpty() || !isSemVerNewer(tag, currentVer)) return

                val updateDir = java.io.File(context.filesDir, "app_updates")
                if (!updateDir.exists()) updateDir.mkdirs()
                val cleanTag = tag.replace(Regex("[^A-Za-z0-9._-]"), "_")
                val cleanAsset = apkName.replace(Regex("[^A-Za-z0-9._-]"), "_")
                val safeName = if (cleanAsset.lowercase().contains(cleanTag.lowercase())) cleanAsset else "${cleanTag}_$cleanAsset"
                val finalFile = java.io.File(updateDir, safeName)
                val partFile = java.io.File(updateDir, "$safeName.part")

                // Avoid colliding with active foreground download writing .part
                if (partFile.exists() && (System.currentTimeMillis() - partFile.lastModified()) < 60_000L) {
                    return
                }
                if (finalFile.exists()) {
                    if (verifyApkIntegrityStatic(context, finalFile.absolutePath, expectedSize, expectedSha)) {
                        return
                    }
                    try { finalFile.delete() } catch (_: Exception) {}
                }

                val backoffs = longArrayOf(1500L, 2500L, 3000L)
                for (attempt in 0 until 3) {
                    var dlConn: HttpURLConnection? = null
                    try {
                        var existingLen = if (partFile.exists()) partFile.length() else 0L
                        if (expectedSize > 0L && existingLen >= expectedSize) {
                            partFile.delete()
                            existingLen = 0L
                        }
                        if (existingLen > 0L) {
                            var magicOk = false
                            java.io.FileInputStream(partFile).use { fis ->
                                val m = ByteArray(4)
                                if (fis.read(m) == 4 &&
                                    m[0].toInt() == 0x50 && m[1].toInt() == 0x4B &&
                                    m[2].toInt() == 0x03 && m[3].toInt() == 0x04) {
                                    magicOk = true
                                }
                            }
                            if (!magicOk) {
                                partFile.delete()
                                existingLen = 0L
                            }
                        }

                        dlConn = (URL(apkUrl).openConnection() as HttpURLConnection).apply {
                            requestMethod = "GET"
                            instanceFollowRedirects = true
                            connectTimeout = 20000
                            readTimeout = 30000
                            setRequestProperty("User-Agent", "GitHub-Push-DNT/$currentVer")
                            if (existingLen > 0L) setRequestProperty("Range", "bytes=$existingLen-")
                        }
                        val rc = dlConn.responseCode
                        if (rc == 416) {
                            partFile.delete()
                            throw Exception("HTTP 416")
                        }
                        if (rc != 200 && rc != 206) {
                            partFile.delete()
                            throw Exception("HTTP $rc")
                        }
                        val ct = (dlConn.contentType ?: "").lowercase()
                        if (ct.startsWith("text/") || ct.contains("application/json")) {
                            partFile.delete()
                            throw Exception("Invalid Content-Type: $ct")
                        }
                        if (rc == 200 && existingLen > 0L) {
                            partFile.delete()
                            existingLen = 0L
                        }
                        val cLen = dlConn.contentLengthLong
                        if (expectedSize > 0L && cLen > 0L && (existingLen + cLen) != expectedSize) {
                            partFile.delete()
                            throw Exception("Size mismatch")
                        }

                        val md = java.security.MessageDigest.getInstance("SHA-256")
                        val buf = ByteArray(32768)
                        if (existingLen > 0L) {
                            java.io.FileInputStream(partFile).use { fis ->
                                while (true) {
                                    val n = fis.read(buf)
                                    if (n <= 0) break
                                    md.update(buf, 0, n)
                                }
                            }
                        }

                        var received = existingLen
                        var checkedMagic = existingLen > 0L
                        java.io.FileOutputStream(partFile, existingLen > 0L).use { fos ->
                            dlConn.inputStream.use { ins ->
                                while (true) {
                                    val n = ins.read(buf)
                                    if (n <= 0) break
                                    if (!checkedMagic) {
                                        if (n < 4 || buf[0].toInt() != 0x50 || buf[1].toInt() != 0x4B ||
                                            buf[2].toInt() != 0x03 || buf[3].toInt() != 0x04) {
                                            throw Exception("Bad APK magic")
                                        }
                                        checkedMagic = true
                                    }
                                    received += n
                                    if (expectedSize > 0L && received > expectedSize) {
                                        throw Exception("Overflow")
                                    }
                                    md.update(buf, 0, n)
                                    fos.write(buf, 0, n)
                                }
                            }
                        }

                        val actualSha = md.digest().joinToString("") { "%02x".format(it) }
                        if (expectedSha.length == 64 && actualSha != expectedSha) {
                            throw Exception("SHA-256 mismatch")
                        }
                        if (!verifyApkIntegrityStatic(context, partFile.absolutePath, expectedSize, expectedSha)) {
                            throw Exception("Integrity verify failed")
                        }

                        if (finalFile.exists()) finalFile.delete()
                        if (!partFile.renameTo(finalFile)) {
                            throw Exception("Atomic rename failed")
                        }
                        // Clean old APKs
                        updateDir.listFiles()?.forEach { f ->
                            if (f.name != safeName && (f.name.endsWith(".apk") || f.name.endsWith(".apk.part"))) {
                                try { f.delete() } catch (_: Exception) {}
                            }
                        }
                        postUpdateReadyNotificationStatic(
                            context = context,
                            title = "Đã tải xong bản cập nhật $tag",
                            body = "Chạm để cài đặt ngay",
                            apkPath = finalFile.absolutePath
                        )
                        return
                    } catch (_: Exception) {
                        try { partFile.delete() } catch (_: Exception) {}
                        if (attempt < 2) {
                            try { Thread.sleep(backoffs[attempt]) } catch (_: Exception) {}
                        }
                    } finally {
                        try { dlConn?.disconnect() } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {
            } finally {
                bgUpdateInProgress = false
            }
        }

        fun postBuildAlertNotification(
            context: Context,
            id: Int,
            title: String,
            body: String,
            status: String,
            openTab: String = "projects",
            progress: Int = -1,
            silentUpdate: Boolean = false
        ): Notification {
            ensureChannels(context)
            val openIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("open_tab", openTab)
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val childPendingIntent = PendingIntent.getActivity(context, id, openIntent, pendingFlags)
            val now = System.currentTimeMillis()
            val stableWhen = if (silentUpdate) {
                synchronized(notifStartTimes) {
                    notifStartTimes[id] ?: now.also { notifStartTimes[id] = it }
                }
            } else {
                synchronized(notifStartTimes) {
                    notifStartTimes[id] = now
                }
                now
            }

            val coloredTitle = formatColoredStatusTitle(status, title)
            val channelId = if (silentUpdate) CHANNEL_PROGRESS else CHANNEL_ALERT
            val extrasBundle = Bundle().apply {
                putString(EXTRA_BUILD_STATUS, status)
            }

            val childBuilder = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(statusSmallIcon(status))
                .setColor(statusColor(status))
                .setContentTitle(coloredTitle)
                .setContentText(body)
                .setStyle(NotificationCompat.BigTextStyle().bigText(body))
                .addExtras(extrasBundle)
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
                    .setGroup(GROUP_KEY_BUILDS)
                    .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
                    .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                    .setPriority(NotificationCompat.PRIORITY_LOW)
                    .setOnlyAlertOnce(true)
                    .setSilent(true)
            } else {
                childBuilder
                    .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                    .setTicker("$title — $body")
                    .setPriority(NotificationCompat.PRIORITY_HIGH)
                    .setDefaults(NotificationCompat.DEFAULT_ALL)
                    .setOnlyAlertOnce(false)
            }

            val built = childBuilder.build()
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(NOTIF_ID_HEADSUP)
            if (!silentUpdate) {
                // Cancel prior silent progress card + previous heads-up card for this repo, then post on a fresh ID
                // so Android 14/15 & HyperOS ALWAYS pop a floating heads-up banner immediately (never coalesced/throttled).
                try { manager.cancel(id) } catch (_: Exception) {}
                val freshId = synchronized(lastHeadsUpIdByBase) {
                    lastHeadsUpIdByBase[id]?.let { oldId ->
                        try { manager.cancel(oldId) } catch (_: Exception) {}
                    }
                    val nextId = if (alertIdCounter >= 39000) 25001 else alertIdCounter + 1
                    alertIdCounter = nextId
                    lastHeadsUpIdByBase[id] = nextId
                    nextId
                }
                manager.notify(freshId, built)
            } else {
                manager.notify(id, built)
            }
            return built
        }

        @Volatile
        var currentForegroundNotifId: Int = -1
        val notifStartTimes = HashMap<Int, Long>()
        val lastHeadsUpIdByBase = HashMap<Int, Int>()
        @Volatile
        var alertIdCounter: Int = 25000
        private val prunerExecutor = Executors.newSingleThreadExecutor()
        @Volatile
        var lastSummarySignature: String = ""
        val unifiedAlerts = LinkedHashMap<Int, UnifiedEntry>()
        @Volatile
        var watcherTitle: String = "Đang canh thư mục ZIP mới"
        @Volatile
        var watcherBody: String = "Tự đẩy ngay khi tải ZIP."
        const val EXTRA_TITLE = "title"
        const val EXTRA_BODY = "body"

        @Volatile
        var onNativeBackgroundTick: ((String) -> Unit)? = null

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

                try {
                    val activeIds = setOf(CHANNEL_MONITOR, CHANNEL_PROGRESS, CHANNEL_ALERT)
                    for (existing in manager.notificationChannels) {
                        if (existing.id !in activeIds) {
                            try { manager.deleteNotificationChannel(existing.id) } catch (_: Exception) {}
                        }
                    }
                } catch (_: Exception) {}

                val monitorChannel = NotificationChannel(
                    CHANNEL_MONITOR,
                    "Dịch vụ canh nền (Ẩn)",
                    NotificationManager.IMPORTANCE_MIN
                ).apply {
                    description = "Giữ dịch vụ canh thư mục ZIP ở mức thấp nhất (ẩn trong More notifications)"
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                manager.createNotificationChannel(monitorChannel)

                val progressChannel = NotificationChannel(
                    CHANNEL_PROGRESS,
                    "Tiến trình đang Build (Im lặng)",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Cập nhật phần trăm build nhẹ nhàng, không rung hay bật nổi"
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                manager.createNotificationChannel(progressChannel)

                val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                val audioAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                val alertChannel = NotificationChannel(
                    CHANNEL_ALERT,
                    "Thông báo đẩy Build & Release",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "Thông báo đẩy nổi khi bắt đầu build, hoàn thành Release hoặc gặp lỗi"
                    enableVibration(true)
                    vibrationPattern = longArrayOf(0, 200, 100, 200)
                    enableLights(true)
                    setShowBadge(true)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                    setSound(soundUri, audioAttrs)
                }
                manager.createNotificationChannel(alertChannel)
            }
        }

        fun statusColor(status: String): Int = when (status) {
            "uploading" -> 0xFFA855F7.toInt()
            "building" -> 0xFF2563EB.toInt()
            "error" -> 0xFFDC2626.toInt()
            "cancelled" -> 0xFFF59E0B.toInt()
            else -> 0xFF16A34A.toInt()
        }

        fun statusSmallIcon(status: String): Int = when (status) {
            "uploading", "building" -> R.drawable.ic_stat_upload
            "error" -> R.drawable.ic_stat_error
            else -> R.drawable.ic_stat_done
        }

        fun createStatusBadgeBitmap(status: String): Bitmap {
            val size = 128
            val bmp = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)

            // Crisp dark circular backing so the corner status badge pops cleanly over the app icon
            val haloFillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = 0xFF0F172A.toInt()
                style = Paint.Style.FILL
            }
            val haloBorderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = 0xFF475569.toInt()
                style = Paint.Style.STROKE
                strokeWidth = 5f
            }
            canvas.drawCircle(64f, 64f, 60f, haloFillPaint)
            canvas.drawCircle(64f, 64f, 58f, haloBorderPaint)

            val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = statusColor(status)
                style = Paint.Style.FILL
            }
            val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = Color.WHITE
                style = Paint.Style.STROKE
                strokeWidth = 10.5f
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
            }

            when (status) {
                "building" -> {
                    // Vibrant blue Cloud silhouette (no circular frame) with crisp white upward Upload arrow
                    canvas.drawCircle(64f, 54f, 30f, bgPaint)
                    canvas.drawCircle(36f, 70f, 24f, bgPaint)
                    canvas.drawCircle(92f, 72f, 22f, bgPaint)
                    canvas.drawRoundRect(RectF(26f, 66f, 102f, 96f), 16f, 16f, bgPaint)

                    val arrow = Path().apply {
                        moveTo(64f, 84f)
                        lineTo(64f, 48f)
                        moveTo(48f, 63f)
                        lineTo(64f, 46f)
                        lineTo(80f, 63f)
                    }
                    canvas.drawPath(arrow, strokePaint)
                }
                "error" -> {
                    // Clean borderless bold red X (no circular background)
                    val redPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        color = 0xFFEF4444.toInt()
                        style = Paint.Style.STROKE
                        strokeWidth = 17f
                        strokeCap = Paint.Cap.ROUND
                        strokeJoin = Paint.Join.ROUND
                    }
                    val cross = Path().apply {
                        moveTo(30f, 30f)
                        lineTo(98f, 98f)
                        moveTo(98f, 30f)
                        lineTo(30f, 98f)
                    }
                    canvas.drawPath(cross, redPaint)
                }
                else -> {
                    // Clean borderless bold green Checkmark V (no circular background)
                    val greenPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        color = 0xFF22C55E.toInt()
                        style = Paint.Style.STROKE
                        strokeWidth = 17f
                        strokeCap = Paint.Cap.ROUND
                        strokeJoin = Paint.Join.ROUND
                    }
                    val check = Path().apply {
                        moveTo(22f, 68f)
                        lineTo(52f, 98f)
                        lineTo(106f, 34f)
                    }
                    canvas.drawPath(check, greenPaint)
                }
            }
            return bmp
        }

        fun buildCustomRemoteViews(
            context: Context,
            title: String,
            body: String,
            status: String,
            progress: Int = -1
        ): RemoteViews {
            return RemoteViews(context.packageName, R.layout.notif_build_status).apply {
                setImageViewResource(R.id.notif_app_icon, R.drawable.ic_notif_app_icon)
                if (status == "idle") {
                    setViewVisibility(R.id.notif_status_icon, View.GONE)
                } else {
                    setViewVisibility(R.id.notif_status_icon, View.VISIBLE)
                    setImageViewBitmap(R.id.notif_status_icon, createStatusBadgeBitmap(status))
                }
                setTextViewText(R.id.notif_title, title)
                setTextViewText(R.id.notif_body, body)
                if ((status == "building" || status == "uploading") && progress in 0..100) {
                    setViewVisibility(R.id.notif_progress, View.VISIBLE)
                    setProgressBar(R.id.notif_progress, 100, progress, false)
                } else {
                    setViewVisibility(R.id.notif_progress, View.GONE)
                }
            }
        }

        fun createBadgedAppIconBitmap(context: Context, status: String): Bitmap {
            val size = 192
            val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val baseIcon = BitmapFactory.decodeResource(context.resources, R.drawable.ic_notif_app_icon)
            if (baseIcon != null) {
                val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
                canvas.drawBitmap(baseIcon, null, Rect(0, 0, size, size), paint)
            }
            if (status != "idle") {
                val badge = createStatusBadgeBitmap(status)
                val badgePaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
                canvas.drawBitmap(badge, null, Rect(112, 112, size, size), badgePaint)
            }
            return out
        }

        fun buildWatcherNotification(
            context: Context,
            pendingIntent: PendingIntent,
            title: String,
            body: String
        ): Notification {
            return NotificationCompat.Builder(context, CHANNEL_MONITOR)
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(R.drawable.ic_stat_upload)
                .setColor(0xFF2563EB.toInt())
                .setGroup(GROUP_KEY_WATCHER)
                .setPriority(NotificationCompat.PRIORITY_MIN)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setContentIntent(pendingIntent)
                .build()
        }

        fun formatColoredStatusTitle(status: String, title: String): CharSequence {
            val (symbol, color) = when (status) {
                "uploading" -> "↑ " to 0xFFA855F7.toInt()
                "building" -> "↻ " to 0xFF3B82F6.toInt()
                "error" -> "✕ " to 0xFFEF4444.toInt()
                "cancelled" -> "⊘ " to 0xFFF59E0B.toInt()
                else -> "✓ " to 0xFF22C55E.toInt()
            }
            val ssb = SpannableStringBuilder()
            ssb.append(symbol)
            ssb.setSpan(ForegroundColorSpan(color), 0, symbol.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            ssb.append(title)
            return ssb
        }

        fun formatColoredStatusSummary(
            buildingCount: Int,
            successCount: Int,
            errorCount: Int,
            fallbackTotal: Int
        ): CharSequence {
            val ssb = SpannableStringBuilder()
            fun appendPart(text: String, color: Int) {
                if (ssb.isNotEmpty()) ssb.append(" • ")
                val start = ssb.length
                ssb.append(text)
                ssb.setSpan(ForegroundColorSpan(color), start, ssb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            if (buildingCount > 0) appendPart("↻ $buildingCount đang build", 0xFF3B82F6.toInt())
            if (successCount > 0) appendPart("✓ $successCount xong", 0xFF22C55E.toInt())
            if (errorCount > 0) appendPart("✕ $errorCount lỗi", 0xFFEF4444.toInt())
            if (ssb.isEmpty()) {
                ssb.append("${fallbackTotal.coerceAtLeast(1)} thông báo")
            }
            return ssb
        }

        fun buildGroupSummaryNotification(
            context: Context,
            pendingIntent: PendingIntent,
            lines: List<String>,
            buildingCount: Int,
            successCount: Int,
            errorCount: Int,
            latestStatus: String
        ): Notification {
            val coloredSummary = formatColoredStatusSummary(
                buildingCount,
                successCount,
                errorCount,
                lines.size
            )
            val inbox = NotificationCompat.InboxStyle()
                .setBigContentTitle("GitHub Push - DNT")
                .setSummaryText(coloredSummary)
            for (line in lines.take(6)) {
                inbox.addLine(line)
            }
            val summaryIconStatus = when {
                errorCount > 0 -> "error"
                buildingCount > 0 -> "building"
                else -> latestStatus
            }
            return NotificationCompat.Builder(context, CHANNEL_PROGRESS)
                .setSmallIcon(statusSmallIcon(summaryIconStatus))
                .setColor(statusColor(summaryIconStatus))
                .setContentTitle("GitHub Push - DNT")
                .setContentText(coloredSummary)
                .setStyle(inbox)
                .setGroup(GROUP_KEY_BUILDS)
                .setGroupSummary(true)
                .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()
        }
    }

    private val heartbeatHandler = Handler(Looper.getMainLooper())
    private var downloadObserver: FileObserver? = null
    private var lastObserverEmitMs: Long = 0L

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            try {
                onNativeBackgroundTick?.invoke("heartbeat")
            } catch (_: Exception) {}
            try {
                if (GeminiPlatformView.continuousZipWatchEnabled && !MainActivity.isAppInForeground) {
                    GeminiPlatformView.activeInstance?.keepAllWebViewsResumed()
                    GeminiPlatformView.activeInstance?.ensureContinuousZipWatchAlive()
                }
            } catch (_: Exception) {}
            heartbeatHandler.postDelayed(this, 15_000L)
        }
    }

    private fun startDownloadFileObserver() {
        stopDownloadFileObserver()
        try {
            val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            if (dlDir != null && dlDir.exists()) {
                val mask = FileObserver.CLOSE_WRITE or FileObserver.MOVED_TO or FileObserver.CREATE
                @Suppress("DEPRECATION")
                val observer = object : FileObserver(dlDir.absolutePath, mask) {
                    override fun onEvent(event: Int, path: String?) {
                        handleObservedFile(path)
                    }
                }
                observer.startWatching()
                downloadObserver = observer
            }
        } catch (_: Exception) {}
    }

    private fun handleObservedFile(path: String?) {
        if (path == null) return
        if (!path.lowercase().endsWith(".zip")) return
        val now = System.currentTimeMillis()
        if (now - lastObserverEmitMs < 600L) return
        lastObserverEmitMs = now
        heartbeatHandler.postDelayed({
            try {
                onNativeBackgroundTick?.invoke("file_event")
            } catch (_: Exception) {}
        }, 450L)
    }

    private fun stopDownloadFileObserver() {
        try {
            downloadObserver?.stopWatching()
        } catch (_: Exception) {}
        downloadObserver = null
    }

    private var pollerExecutor: ScheduledExecutorService? = null

    private fun parseActiveRuns(jsonStr: String): MutableList<JSONObject> {
        val list = mutableListOf<JSONObject>()
        try {
            val arr = JSONArray(jsonStr)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i)
                if (obj != null && obj.optLong("runId", 0L) > 0L) {
                    list.add(obj)
                }
            }
        } catch (_: Exception) {}
        return list
    }

    private fun stopForegroundCleanly(removeNotif: Boolean = false) {
        currentForegroundNotifId = -1
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(if (removeNotif) Service.STOP_FOREGROUND_REMOVE else Service.STOP_FOREGROUND_DETACH)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(removeNotif)
            }
        } catch (_: Exception) {}
        try { stopSelf() } catch (_: Exception) {}
    }

    private fun startNativePollerLoop() {
        if (pollerExecutor != null && pollerExecutor?.isShutdown == false) return
        val exec = Executors.newSingleThreadScheduledExecutor()
        pollerExecutor = exec
        exec.scheduleWithFixedDelay({
            try {
                pollActiveBuildsOnce()
            } catch (_: Exception) {}
        }, 5L, 8L, TimeUnit.SECONDS)
    }

    private fun stopNativePollerLoop() {
        try { pollerExecutor?.shutdownNow() } catch (_: Exception) {}
        pollerExecutor = null
    }

    private fun githubGetJson(urlStr: String, token: String): Pair<Int, JSONObject?> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 10_000
                readTimeout = 10_000
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("Authorization", "Bearer $token")
                setRequestProperty("User-Agent", "GitHub-Push-DNT-Android")
            }
            val code = conn.responseCode
            if (code in 200..299) {
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                Pair(code, JSONObject(body))
            } else {
                Pair(code, null)
            }
        } catch (_: Exception) {
            Pair(-1, null)
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun githubGetJsonArray(urlStr: String, token: String): Pair<Int, JSONArray?> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 10_000
                readTimeout = 10_000
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("Authorization", "Bearer $token")
                setRequestProperty("User-Agent", "GitHub-Push-DNT-Android")
            }
            val code = conn.responseCode
            if (code in 200..299) {
                val body = conn.inputStream.bufferedReader().use { it.readText() }
                Pair(code, JSONArray(body))
            } else {
                Pair(code, null)
            }
        } catch (_: Exception) {
            Pair(-1, null)
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun githubDelete(urlStr: String, token: String): Int {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "DELETE"
                connectTimeout = 10_000
                readTimeout = 10_000
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("Authorization", "Bearer $token")
                setRequestProperty("User-Agent", "GitHub-Push-DNT-Android")
            }
            conn.responseCode
        } catch (_: Exception) {
            -1
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun pruneOldReleasesBackground(repoFullName: String, token: String, keepCount: Int) {
        if (keepCount < 1) return
        try {
            val (code, arr) = githubGetJsonArray("https://api.github.com/repos/$repoFullName/releases?per_page=100", token)
            if (code !in 200..299 || arr == null) return
            val list = mutableListOf<JSONObject>()
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                if (item.optBoolean("draft", false)) continue
                if (item.optLong("id", 0L) > 0L) list.add(item)
            }
            list.sortByDescending { it.optString("published_at", "").ifEmpty { it.optString("created_at", "") } }
            if (list.size <= keepCount) return
            for (rel in list.subList(keepCount, list.size)) {
                val rid = rel.optLong("id", 0L)
                val tag = rel.optString("tag_name", "").trim()
                val delCode = githubDelete("https://api.github.com/repos/$repoFullName/releases/$rid", token)
                if (delCode in 200..299 && tag.isNotEmpty()) {
                    val encTag = java.net.URLEncoder.encode(tag, "UTF-8").replace("+", "%20")
                    githubDelete("https://api.github.com/repos/$repoFullName/git/refs/tags/$encTag", token)
                }
            }
        } catch (_: Exception) {}
    }

    private fun pruneActionsArtifactsBackground(repoFullName: String, token: String) {
        try {
            val failedRunIds = mutableSetOf<Long>()
            val (rc, runsJson) = githubGetJson("https://api.github.com/repos/$repoFullName/actions/runs?per_page=30", token)
            if (rc in 200..299 && runsJson != null) {
                val wfRuns = runsJson.optJSONArray("workflow_runs")
                if (wfRuns != null) {
                    for (i in 0 until wfRuns.length()) {
                        val r = wfRuns.optJSONObject(i) ?: continue
                        val conc = r.optString("conclusion", "")
                        if (conc == "failure" || conc == "timed_out" || conc == "action_required") {
                            val id = r.optLong("id", 0L)
                            if (id > 0L) failedRunIds.add(id)
                        }
                    }
                }
            }
            val (ac, artJson) = githubGetJson("https://api.github.com/repos/$repoFullName/actions/artifacts?per_page=100", token)
            if (ac !in 200..299 || artJson == null) return
            val arts = artJson.optJSONArray("artifacts") ?: return
            for (i in 0 until arts.length()) {
                val a = arts.optJSONObject(i) ?: continue
                if (a.optBoolean("expired", false)) continue
                val id = a.optLong("id", 0L)
                if (id <= 0L) continue
                val lower = a.optString("name", "").lowercase()
                if (lower.contains("error") || lower.contains("log") || lower.contains("crash") ||
                    lower.contains("fail") || lower.contains("report") || lower.contains("debug") ||
                    lower.contains("loi")) {
                    continue
                }
                val wfRun = a.optJSONObject("workflow_run")
                val runId = wfRun?.optLong("id", 0L) ?: 0L
                if (runId > 0L && failedRunIds.contains(runId)) continue
                githubDelete("https://api.github.com/repos/$repoFullName/actions/artifacts/$id", token)
            }
        } catch (_: Exception) {}
    }

    private fun pollActiveBuildsOnce() {
        val token = loadToken(this)
        val runs = parseActiveRuns(loadActiveRunsJson(this))
        if (token.isEmpty() || runs.isEmpty()) {
            stopNativePollerLoop()
            stopForegroundCleanly()
            return
        }

        val remaining = JSONArray()
        val completedAlerts = mutableListOf<Triple<Int, Triple<String, String, String>, Boolean>>()
        val failedAutoFixJobs = mutableListOf<JSONObject>()
        val nowMs = System.currentTimeMillis()

        for (obj in runs) {
            val notifId = obj.optInt("notifId", 9100)
            val repoFullName = obj.optString("repoFullName", "")
            val displayName = obj.optString("displayName", repoFullName)
            val runId = obj.optLong("runId", 0L)
            val startedAtMs = obj.optLong("startedAtMs", nowMs)
            val avgSec = obj.optInt("avgSeconds", 165).coerceIn(45, 900)
            val transition = obj.optString("transition", "#${obj.optInt("runNumber", 0)}")
            var lastQueued = obj.optBoolean("isQueued", false)

            if (repoFullName.isEmpty() || runId <= 0L) continue

            val (code, json) = githubGetJson("https://api.github.com/repos/$repoFullName/actions/runs/$runId", token)
            if (code !in 200..299 || json == null) {
                remaining.put(obj)
                continue
            }

            var ghStatus = json.optString("status", "")
            var conclusion = json.optString("conclusion", "")

            // Skip waiting on post-job Gradle/Pub cache saving once the new Release is already published!
            if (ghStatus != "completed") {
                val elapsedCheck = ((nowMs - startedAtMs) / 1000L).coerceAtLeast(0L)
                if (elapsedCheck >= 45L) {
                    val (relCodeEarly, relJsonEarly) = githubGetJson("https://api.github.com/repos/$repoFullName/releases/latest", token)
                    if (relCodeEarly in 200..299 && relJsonEarly != null) {
                        val pubIso = relJsonEarly.optString("published_at", "")
                        val pubMs = try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && pubIso.isNotEmpty()) {
                                java.time.Instant.parse(pubIso).toEpochMilli()
                            } else 0L
                        } catch (_: Exception) { 0L }
                        val tagEarly = relJsonEarly.optString("tag_name", "").trim()
                        val targetPart = transition.split("→").lastOrNull()?.trim() ?: ""
                        val tagMatches = tagEarly.isNotEmpty() && targetPart.isNotEmpty() &&
                            tagEarly.removePrefix("v").equals(targetPart.removePrefix("v"), ignoreCase = true)
                        if ((pubMs > startedAtMs) || tagMatches) {
                            ghStatus = "completed"
                            conclusion = "success"
                        }
                    }
                }
            }

            if (ghStatus == "completed") {
                if (conclusion == "success") {
                    GeminiBackgroundWorker.resetAttempts(this, repoFullName)
                    var finalTransition = transition
                    val (relCode, relJson) = githubGetJson("https://api.github.com/repos/$repoFullName/releases/latest", token)
                    if (relCode in 200..299 && relJson != null) {
                        val tag = relJson.optString("tag_name", "")
                        if (tag.isNotEmpty() && !transition.endsWith(tag)) {
                            val parts = transition.split("→")
                            finalTransition = if (parts.size == 2) "${parts[0].trim()} → $tag" else tag
                        }
                    }
                    completedAlerts.add(Triple(notifId, Triple(displayName, "Hoàn thành • $finalTransition", "success"), false))
                    if (repoFullName.equals("ngoctusl/GitHub-Push-DNT", ignoreCase = true)) {
                        prunerExecutor.execute {
                            try {
                                Thread.sleep(5000L)
                                checkAndDownloadSelfUpdateBackground(applicationContext, token)
                            } catch (_: Exception) {}
                        }
                    }
                    val keepReleases = obj.optInt("keepReleases", 3)
                    val shouldPruneArtifacts = obj.optBoolean("pruneArtifacts", false)
                    if (keepReleases >= 1 || shouldPruneArtifacts) {
                        prunerExecutor.execute {
                            try {
                                if (keepReleases >= 1) {
                                    pruneOldReleasesBackground(repoFullName, token, keepReleases)
                                }
                                if (shouldPruneArtifacts) {
                                    pruneActionsArtifactsBackground(repoFullName, token)
                                }
                            } catch (_: Exception) {}
                        }
                    }
                } else if (conclusion == "cancelled") {
                    completedAlerts.add(Triple(notifId, Triple(displayName, "$transition • Đã hủy build", "cancelled"), true))
                } else {
                    val reason = if (conclusion.isNotEmpty()) conclusion else "failure"
                    completedAlerts.add(Triple(notifId, Triple(displayName, "$transition • Build bị lỗi ($reason)", "error"), false))
                    val autoFix = obj.optBoolean("autoFixWithGemini", false)
                    val chatUrl = obj.optString("geminiChatUrl", "").trim()
                    if (autoFix && chatUrl.isNotEmpty() && (!MainActivity.isAppInForeground || GeminiPlatformView.activeInstance == null)) {
                        failedAutoFixJobs.add(obj)
                    }
                }
            } else {
                lastQueued = (ghStatus == "queued")
                val elapsed = ((nowMs - startedAtMs) / 1000L).coerceIn(0L, 3600L)
                val pct = if (lastQueued) {
                    (3 + (elapsed / 5L).toInt()).coerceIn(3, 8)
                } else if (elapsed < avgSec * 0.92) {
                    ((elapsed.toDouble() / avgSec.toDouble()) * 100.0).roundToInt().coerceIn(6, 92)
                } else if (elapsed < avgSec * 1.4) {
                    val overRatio = (elapsed - avgSec * 0.92) / (avgSec * 0.48)
                    (92 + (overRatio * 5.0).roundToInt()).coerceIn(92, 97)
                } else {
                    98
                }
                val elapsedLabel = formatElapsedSec(elapsed)
                val remainingLabel = formatRemainingSec(avgSec.toLong() - elapsed)
                obj.put("percent", pct)
                obj.put("elapsedLabel", elapsedLabel)
                obj.put("remainingLabel", remainingLabel)
                obj.put("isQueued", lastQueued)
                remaining.put(obj)

                postBuildAlertNotification(
                    context = this,
                    id = notifId,
                    title = displayName,
                    body = "$pct% ($remainingLabel) • $transition",
                    status = "building",
                    openTab = "projects",
                    progress = pct,
                    silentUpdate = true
                )
            }
        }

        saveActiveBuilds(this, token, remaining.toString())

        // Launch background Gemini auto-fix if app was swiped away and failed build has a linked chat URL
        var startedBackgroundAutoFix = false
        for (failObj in failedAutoFixJobs) {
            val started = GeminiBackgroundWorker.triggerAutoFixFromService(
                context = applicationContext,
                token = token,
                runObj = failObj,
                onAllDone = {
                    val stillRemaining = parseActiveRuns(loadActiveRunsJson(applicationContext))
                    if (stillRemaining.isEmpty() && !GeminiBackgroundWorker.isRunning && !GeminiBackgroundWorker.hasPendingErrorOutbox(applicationContext)) {
                        stopForegroundCleanly(removeNotif = true)
                    }
                }
            )
            if (started) startedBackgroundAutoFix = true
        }

        // Detach/rebind foreground service BEFORE posting completion heads-up alerts so HyperOS pops the banner!
        if (remaining.length() == 0) {
            stopNativePollerLoop()
            if (!startedBackgroundAutoFix && !GeminiBackgroundWorker.isRunning && !GeminiBackgroundWorker.hasPendingErrorOutbox(applicationContext)) {
                stopForegroundCleanly(removeNotif = true)
            } else {
                // Keep foreground service alive with a silent Gemini auto-fix card until ZIP download finishes
                val bgNotif = postBuildAlertNotification(
                    context = this,
                    id = NOTIF_ID_SERVICE,
                    title = "Gemini đang tự sửa lỗi nền",
                    body = "Đã gửi báo cáo lỗi vào khung chat • Đang chờ tải tệp ZIP mới...",
                    status = "building",
                    openTab = "gemini",
                    progress = -1,
                    silentUpdate = true
                )
                currentForegroundNotifId = NOTIF_ID_SERVICE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(NOTIF_ID_SERVICE, bgNotif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                } else {
                    startForeground(NOTIF_ID_SERVICE, bgNotif)
                }
            }
        } else if (completedAlerts.any { it.first == currentForegroundNotifId }) {
            val next = remaining.optJSONObject(0)
            if (next != null) {
                val nextId = next.optInt("notifId", NOTIF_ID_SERVICE)
                val nextTime = next.optString("remainingLabel", "").ifEmpty { next.optString("elapsedLabel", "~2p") }
                val nextNotif = postBuildAlertNotification(
                    context = this,
                    id = nextId,
                    title = next.optString("displayName", "GitHub Push - DNT"),
                    body = "${next.optInt("percent", 5)}% ($nextTime) • ${next.optString("transition", "")}",
                    status = "building",
                    openTab = "projects",
                    progress = next.optInt("percent", 5),
                    silentUpdate = true
                )
                currentForegroundNotifId = nextId
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(nextId, nextNotif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                } else {
                    startForeground(nextId, nextNotif)
                }
            }
        }

        for ((alertId, info, silent) in completedAlerts) {
            postBuildAlertNotification(
                context = this,
                id = alertId,
                title = info.first,
                body = info.second,
                status = info.third,
                openTab = "projects",
                progress = -1,
                silentUpdate = silent
            )
        }
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannels(this)
        startDownloadFileObserver()
        heartbeatHandler.removeCallbacks(heartbeatRunnable)
        heartbeatHandler.postDelayed(heartbeatRunnable, 15_000L)
    }

    override fun onDestroy() {
        stopNativePollerLoop()
        heartbeatHandler.removeCallbacks(heartbeatRunnable)
        stopDownloadFileObserver()
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannels(this)
        val runs = parseActiveRuns(loadActiveRunsJson(this))
        if (runs.isEmpty()) {
            stopNativePollerLoop()
            val hasOutbox = GeminiBackgroundWorker.hasPendingErrorOutbox(this)
            if (intent?.action == ACTION_KEEP_ALIVE_GEMINI_BG || GeminiBackgroundWorker.isRunning || hasOutbox) {
                val bgTitle = if (hasOutbox && !GeminiBackgroundWorker.isRunning) {
                    "Chờ gửi lỗi sang Gemini"
                } else {
                    "Gemini đang tự sửa lỗi nền"
                }
                val bgBody = if (hasOutbox && !GeminiBackgroundWorker.isRunning) {
                    "Đang kiểm tra mạng để tự động gửi tin nhắn lỗi..."
                } else {
                    "1/3 Đang mở khung chat Gemini..."
                }
                val bgNotif = postBuildAlertNotification(
                    context = this,
                    id = NOTIF_ID_SERVICE,
                    title = bgTitle,
                    body = bgBody,
                    status = "building",
                    openTab = "gemini",
                    progress = -1,
                    silentUpdate = true
                )
                currentForegroundNotifId = NOTIF_ID_SERVICE
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(NOTIF_ID_SERVICE, bgNotif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                } else {
                    startForeground(NOTIF_ID_SERVICE, bgNotif)
                }
                if (hasOutbox && !GeminiBackgroundWorker.isRunning) {
                    GeminiBackgroundWorker.processOutbox(applicationContext)
                }
                return START_STICKY
            }
            stopForegroundCleanly()
            return START_NOT_STICKY
        }

        // Reuse the first active build card's notifId so HyperOS shows ZERO extra watcher notification!
        val first = runs.first()
        val fgId = first.optInt("notifId", NOTIF_ID_SERVICE)
        val fgTitle = first.optString("displayName", "GitHub Push - DNT")
        val fgPct = first.optInt("percent", 5)
        val fgTime = first.optString("remainingLabel", "").ifEmpty { first.optString("elapsedLabel", "~2p") }
        val fgTransition = first.optString("transition", "#${first.optInt("runNumber", 0)}")
        val notification = postBuildAlertNotification(
            context = this,
            id = fgId,
            title = fgTitle,
            body = "$fgPct% ($fgTime) • $fgTransition",
            status = "building",
            openTab = "projects",
            progress = fgPct,
            silentUpdate = true
        )

        currentForegroundNotifId = fgId
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(fgId, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(fgId, notification)
        }

        startNativePollerLoop()
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
"""

MAIN_ACTIVITY_KT = """package com.dnt.github_push_dnt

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
"""


def write_text(path: str, content: str):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)
    print(f"Wrote: {os.path.relpath(path, ROOT)}")


def setup_icons():
    icon_src = os.path.join(ROOT, "assets", "icon.png")
    if not os.path.exists(icon_src):
        print("Warning: assets/icon.png not found, skipping mipmap generation")
        return

    # Remove Android 8+ adaptive icon XML overrides generated by `flutter create .`
    # so HyperOS / Android launchers ALWAYS use our custom assets/icon.png!
    for anydpi in ("mipmap-anydpi-v26", "mipmap-anydpi-v33"):
        anydpi_dir = os.path.join(RES_DIR, anydpi)
        if os.path.isdir(anydpi_dir):
            shutil.rmtree(anydpi_dir, ignore_errors=True)
            print(f"Removed default adaptive icon override: {anydpi}")

    sizes = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    try:
        from PIL import Image, ImageDraw
        base = Image.open(icon_src).convert("RGBA")
        for folder, px in sizes.items():
            out_dir = os.path.join(RES_DIR, folder)
            os.makedirs(out_dir, exist_ok=True)
            resized = base.resize((px, px), Image.LANCZOS)
            resized.save(os.path.join(out_dir, "ic_launcher.png"), "PNG")
            resized.save(os.path.join(out_dir, "ic_launcher_round.png"), "PNG")

        # Rounded-square app icon drawable for notifications (matches HyperOS squircle look)
        notif_dir = os.path.join(RES_DIR, "drawable-xxhdpi")
        os.makedirs(notif_dir, exist_ok=True)
        notif_px = 144
        notif_img = base.resize((notif_px, notif_px), Image.LANCZOS)
        mask = Image.new("L", (notif_px, notif_px), 0)
        draw = ImageDraw.Draw(mask)
        draw.rounded_rectangle([0, 0, notif_px - 1, notif_px - 1], radius=int(notif_px * 0.24), fill=255)
        notif_rounded = Image.new("RGBA", (notif_px, notif_px), (0, 0, 0, 0))
        notif_rounded.paste(notif_img, (0, 0), mask)
        notif_rounded.save(os.path.join(notif_dir, "ic_notif_app_icon.png"), "PNG")
        print("Generated resized mipmap launcher icons + rounded ic_notif_app_icon.png")
    except ImportError:
        for folder in sizes:
            out_dir = os.path.join(RES_DIR, folder)
            os.makedirs(out_dir, exist_ok=True)
            shutil.copyfile(icon_src, os.path.join(out_dir, "ic_launcher.png"))
            shutil.copyfile(icon_src, os.path.join(out_dir, "ic_launcher_round.png"))
        notif_dir = os.path.join(RES_DIR, "drawable-xxhdpi")
        os.makedirs(notif_dir, exist_ok=True)
        shutil.copyfile(icon_src, os.path.join(notif_dir, "ic_notif_app_icon.png"))
        print("Copied assets/icon.png into mipmaps & drawable-xxhdpi/ic_notif_app_icon.png (Pillow fallback)")



def patch_pub_cache_plugins():
    """Patch legacy pub-cache Android plugins for Flutter 3.50+ / AGP 9+ (compileSdk >= 36 & proguard)."""
    pub_cache = os.environ.get("PUB_CACHE") or os.path.join(os.path.expanduser("~"), ".pub-cache")
    hosted = os.path.join(pub_cache, "hosted", "pub.dev")
    if not os.path.isdir(hosted):
        return

    def _bump_sdk(m):
        prefix, val = m.group(1), int(m.group(2))
        return f"{prefix}36" if val < 36 else m.group(0)

    patched = 0
    for dirpath, _, filenames in os.walk(hosted):
        for fn in filenames:
            if fn not in ("build.gradle", "build.gradle.kts"):
                continue
            full = os.path.join(dirpath, fn)
            try:
                with open(full, "r", encoding="utf-8", errors="ignore") as f:
                    text = f.read()
            except Exception:
                continue
            new_text = text.replace("proguard-android.txt", "proguard-android-optimize.txt")
            new_text = re.sub(r"\b(compileSdk(?:Version)?\s*(?:=\s*)?)(\d+)\b", _bump_sdk, new_text)
            if new_text != text:
                with open(full, "w", encoding="utf-8") as f:
                    f.write(new_text)
                patched += 1
                print(f"[OK] Patched pub-cache plugin gradle: {full}")
    print(f"Patched {patched} pub-cache plugin gradle file(s) for compileSdk >= 36 / AGP 9+.")


def patch_root_gradle_mirror():
    """Add Google GCS Maven Central mirror cleanly inside android/build.gradle.kts if present."""
    root_kts = os.path.join(ANDROID_DIR, "build.gradle.kts")
    if not os.path.exists(root_kts):
        return
    with open(root_kts, "r", encoding="utf-8") as f:
        rg = f.read()
    if "maven-central.storage-download.googleapis.com" not in rg and "mavenCentral()" in rg:
        rg = rg.replace(
            "mavenCentral()",
            'maven { url = uri("https://maven-central.storage-download.googleapis.com/maven2/") }\n        mavenCentral()',
        )
        write_text(root_kts, rg)
        print("Added Google Maven Central mirror to android/build.gradle.kts")


def setup_signing():
    jks_src = os.path.join(ROOT, "keys", "dnt_release.jks")
    jks_dst = os.path.join(APP_DIR, "dnt_release.jks")
    if os.path.exists(jks_src):
        shutil.copy2(jks_src, jks_dst)
        print("Copied permanent release keystore to android/app/dnt_release.jks")

    key_props = (
        "storePassword=DntGitHubPush2026!\n"
        "keyPassword=DntGitHubPush2026!\n"
        "keyAlias=dnt_github_push\n"
        "storeFile=dnt_release.jks\n"
    )
    write_text(os.path.join(ANDROID_DIR, "key.properties"), key_props)

    kts_path = os.path.join(APP_DIR, "build.gradle.kts")
    groovy_path = os.path.join(APP_DIR, "build.gradle")

    if os.path.exists(kts_path):
        patch_gradle_kts(kts_path)
    elif os.path.exists(groovy_path):
        patch_gradle_groovy(groovy_path)
    else:
        print("Warning: neither build.gradle.kts nor build.gradle found!")


def patch_gradle_kts(path: str):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    if "java.util.Properties" not in src:
        imports_header = (
            "import java.util.Properties\n"
            "import java.io.FileInputStream\n\n"
            "val keystoreProperties = Properties()\n"
            "val keystorePropertiesFile = rootProject.file(\"key.properties\")\n"
            "if (keystorePropertiesFile.exists()) {\n"
            "    keystoreProperties.load(FileInputStream(keystorePropertiesFile))\n"
            "}\n\n"
        )
        # Insert after plugins { ... }
        m = re.search(r"plugins\s*\{[^}]*\}", src, flags=re.S)
        if m:
            src = src[: m.end()] + "\n\n" + imports_header + src[m.end() :]
        else:
            src = imports_header + src

    src = re.sub(r"minSdk\s*=\s*[^\n]+", "minSdk = 24", src)
    src = src.replace("proguard-android.txt", "proguard-android-optimize.txt")
    src = re.sub(r"targetSdk\s*=\s*[^\n]+", "targetSdk = 34", src)

    if 'create("release")' not in src:
        signing_block = """
    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = file(keystoreProperties.getProperty("storeFile", "dnt_release.jks"))
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }
"""
        src = src.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)

    src = src.replace(
        'signingConfig = signingConfigs.getByName("debug")',
        'signingConfig = signingConfigs.getByName("release")',
    )

    write_text(path, src)


def patch_gradle_groovy(path: str):
    with open(path, "r", encoding="utf-8") as f:
        src = f.read()

    if "keystoreProperties" not in src:
        header = (
            "def keystoreProperties = new Properties()\n"
            "def keystorePropertiesFile = rootProject.file('key.properties')\n"
            "if (keystorePropertiesFile.exists()) {\n"
            "    keystoreProperties.load(new FileInputStream(keystorePropertiesFile))\n"
            "}\n\n"
        )
        src = header + src

    src = re.sub(r"minSdk\s+[^\n]+", "minSdk 24", src)
    src = re.sub(r"minSdkVersion\s+[^\n]+", "minSdkVersion 24", src)
    src = re.sub(r"targetSdk\s+[^\n]+", "targetSdk 34", src)
    src = re.sub(r"targetSdkVersion\s+[^\n]+", "targetSdkVersion 34", src)

    if "signingConfigs {" not in src:
        signing_block = """
    signingConfigs {
        release {
            keyAlias keystoreProperties['keyAlias']
            keyPassword keystoreProperties['keyPassword']
            storeFile file(keystoreProperties['storeFile'] ?: 'dnt_release.jks')
            storePassword keystoreProperties['storePassword']
        }
    }
"""
        src = src.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)

    src = src.replace("signingConfig = signingConfigs.debug", "signingConfig = signingConfigs.release")
    src = src.replace("signingConfig signingConfigs.debug", "signingConfig signingConfigs.release")

    write_text(path, src)


GEMINI_WEB_ACTIVITY_KT = r"""package com.dnt.github_push_dnt

import android.annotation.SuppressLint
import android.app.Activity
import android.app.DownloadManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.URLUtil
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject

class GeminiWebActivity : Activity() {

    companion object {
        const val EXTRA_URL = "gemini_url"
        const val EXTRA_PROMPT = "gemini_prompt"
        const val EXTRA_AUTO_SEND = "gemini_auto_send"
        private const val CHROME_MOBILE_UA =
            "Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    }

    private lateinit var webView: WebView
    private lateinit var progressBar: ProgressBar
    private var pendingPrompt: String = ""
    private var autoSendEnabled: Boolean = false
    private var alreadyAutoSent: Boolean = false

    private fun dp(v: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val targetUrl = (intent.getStringExtra(EXTRA_URL) ?: "https://gemini.google.com/app").trim()
            .ifEmpty { "https://gemini.google.com/app" }
        pendingPrompt = intent.getStringExtra(EXTRA_PROMPT) ?: ""
        autoSendEnabled = intent.getBooleanExtra(EXTRA_AUTO_SEND, false)

        if (pendingPrompt.isNotEmpty()) {
            try {
                val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("GitHub Push Error", pendingPrompt))
            } catch (_: Exception) {}
        }

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0F172A"))
            fitsSystemWindows = true
        }

        // Compact top toolbar
        val toolbar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#1E293B"))
            setPadding(dp(8), dp(8), dp(8), dp(8))
        }

        val btnClose = makeBarButton("Đóng", "#334155") { finish() }
        toolbar.addView(btnClose)

        val titleView = TextView(this).apply {
            text = "Gemini WebView"
            setTextColor(Color.parseColor("#E2E8F0"))
            textSize = 14.5f
            setPadding(dp(10), 0, dp(8), 0)
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
            maxLines = 1
        }
        toolbar.addView(titleView)

        if (pendingPrompt.isNotEmpty()) {
            val btnSendNow = makeBarButton("Gửi lỗi", "#2563EB") {
                injectAndSendPrompt(pendingPrompt)
            }
            toolbar.addView(btnSendNow)
        }

        val btnChrome = makeBarButton("Chrome", "#0EA5E9") {
            openCurrentInChrome(targetUrl)
        }
        toolbar.addView(btnChrome)

        root.addView(
            toolbar,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        )

        progressBar = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            progress = 15
            visibility = View.VISIBLE
        }
        root.addView(
            progressBar,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(3))
        )

        webView = WebView(this)
        val settings = webView.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.databaseEnabled = true
        settings.allowFileAccess = true
        settings.loadWithOverviewMode = true
        settings.useWideViewPort = true
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
        settings.userAgentString = GeminiBackgroundWorker.resolveNativeChromeUa(this)

        val cookieMgr = CookieManager.getInstance()
        cookieMgr.setAcceptCookie(true)
        cookieMgr.setAcceptThirdPartyCookies(webView, true)

        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView?, newProgress: Int) {
                progressBar.progress = newProgress
                progressBar.visibility = if (newProgress >= 100) View.GONE else View.VISIBLE
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                return false
            }

            override fun onPageFinished(view: WebView?, url: String?) {
                super.onPageFinished(view, url)
                try { CookieManager.getInstance().flush() } catch (_: Exception) {}
                val u = (url ?: "").lowercase()
                if (autoSendEnabled && pendingPrompt.isNotEmpty() && !alreadyAutoSent && u.contains("gemini.google.com")) {
                    alreadyAutoSent = true
                    injectAndSendPrompt(pendingPrompt)
                }
            }
        }

        // Download ZIPs directly into /sdcard/Download/ with per-hop WebView cookies (bypassing broken DownloadManager)
        webView.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
            try {
                webView.evaluateJavascript("window.__dntZipDownloadStarted = true;", null)
            } catch (_: Exception) {}
            try {
                GeminiBackgroundWorker.handleBlobOrHttpDownload(
                    context = applicationContext,
                    webView = webView,
                    url = url,
                    userAgent = userAgent,
                    contentDisposition = contentDisposition,
                    mimeType = mimeType
                )
            } catch (_: Exception) {
                openCurrentInChrome(url)
            }
        }

        root.addView(
            webView,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f)
        )

        setContentView(root)
        webView.loadUrl(targetUrl)
    }

    private fun makeBarButton(label: String, bgHex: String, onClick: () -> Unit): Button {
        return Button(this).apply {
            text = label
            isAllCaps = false
            setTextColor(Color.WHITE)
            textSize = 12f
            setBackgroundColor(Color.parseColor(bgHex))
            setPadding(dp(10), dp(4), dp(10), dp(4))
            minHeight = dp(34)
            minimumHeight = dp(34)
            minWidth = 0
            minimumWidth = 0
            val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(34))
            lp.marginStart = dp(6)
            layoutParams = lp
            setOnClickListener { onClick() }
        }
    }

    private fun injectAndSendPrompt(prompt: String) {
        val quoted = JSONObject.quote(prompt)
        val js = listOf(
            "(function(){",
            "const promptText = " + quoted + ";",
            "let attempts = 0;",
            "function findInput(){",
            "  return document.querySelector('rich-textarea .ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('.ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('div[role=\"textbox\"][contenteditable=\"true\"]')",
            "    || document.querySelector('textarea');",
            "}",
            "function isBtnEnabled(b){",
            "  if (!b) return false;",
            "  if (b.disabled) return false;",
            "  if ((b.getAttribute('aria-disabled') || '').toLowerCase() === 'true') return false;",
            "  if (b.classList && (b.classList.contains('disabled') || b.classList.contains('stop'))) return false;",
            "  const lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
            "  if (lbl.indexOf('stop') >= 0 || lbl.indexOf('dừng') >= 0 || lbl.indexOf('microphone') >= 0 || lbl.indexOf('micrô') >= 0) return false;",
            "  return true;",
            "}",
            "function findSendBtn(){",
            "  const sels = ['button.send-button', 'button[data-test-id=\"send-button\"]', 'button[aria-label*=\"Send\"]', 'button[aria-label*=\"Gửi\"]', 'button[mattooltip*=\"Send\"]', 'button[mattooltip*=\"Gửi\"]'];",
            "  for (let s = 0; s < sels.length; s++) {",
            "    const list = (typeof queryAllDeep === 'function') ? queryAllDeep(document, sels[s]) : document.querySelectorAll(sels[s]);",
            "    for (let i = 0; i < list.length; i++) {",
            "      if (isBtnEnabled(list[i])) return list[i];",
            "    }",
            "  }",
            "  return null;",
            "}",
            "function getEditorText(el){",
            "  if (!el) return '';",
            "  return String(el.value !== undefined ? el.value : (el.innerText || el.textContent || '')).split(String.fromCharCode(8203)).join('').replace(/\\s+/g, ' ').trim();",
            "}",
            "function insertIntoEditor(el, txt){",
            "  if (!el) return;",
            "  try { el.focus(); } catch (e) {}",
            "  try {",
            "    document.execCommand('selectAll', false, null);",
            "    document.execCommand('insertText', false, txt);",
            "  } catch (e) {}",
            "  if (getEditorText(el).length < 10) {",
            "    try {",
            "      const dt = new DataTransfer();",
            "      dt.setData('text/plain', txt);",
            "      const pe = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true });",
            "      el.dispatchEvent(pe);",
            "    } catch (e) {}",
            "  }",
            "  if (getEditorText(el).length < 10) {",
            "    if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {",
            "      el.value = txt;",
            "    } else {",
            "      try { el.classList.remove('ql-blank'); } catch (e) {}",
            "      el.innerHTML = '';",
            "      var lines = txt.split(String.fromCharCode(10));",
            "      for (var li = 0; li < lines.length; li++) {",
            "        var p = document.createElement('p');",
            "        if (lines[li].length > 0) p.textContent = lines[li];",
            "        else p.appendChild(document.createElement('br'));",
            "        el.appendChild(p);",
            "      }",
            "    }",
            "  }",
            "  try { el.classList.remove('ql-blank'); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertFromPaste', data: txt })); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertFromPaste', data: txt })); } catch (e) { el.dispatchEvent(new Event('input', { bubbles: true })); }",
            "  try { el.dispatchEvent(new Event('change', { bubbles: true })); } catch (e) {}",
            "  try { el.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true, key: ' ' })); } catch (e) {}",
            "}",
            "const timer = setInterval(function(){",
            "  attempts++;",
            "  const el = findInput();",
            "  if (el) {",
            "    clearInterval(timer);",
            "    el.focus();",
            "    try {",
            "      document.execCommand('selectAll', false, null);",
            "      document.execCommand('insertText', false, promptText);",
            "    } catch (e) { el.textContent = promptText; }",
            "    el.dispatchEvent(new Event('input', { bubbles: true }));",
            "    setTimeout(function(){ const btn = findSendBtn(); if (btn) btn.click(); }, 500);",
            "  } else if (attempts >= 25) { clearInterval(timer); }",
            "}, 600);",
            "})();"
        ).joinToString("\n")
        webView.evaluateJavascript(js, null)
        Toast.makeText(this, "Đang tự điền & gửi báo cáo lỗi vào Gemini...", Toast.LENGTH_SHORT).show()
    }

    private fun openCurrentInChrome(fallbackUrl: String) {
        val urlToOpen = (webView.url ?: fallbackUrl).ifEmpty { fallbackUrl }
        try {
            val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse(urlToOpen)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(browserIntent)
            if (pendingPrompt.isNotEmpty()) {
                Toast.makeText(this, "Đã mở Chrome (lỗi đã copy sẵn, chỉ cần Dán & Gửi)", Toast.LENGTH_LONG).show()
            }
        } catch (_: Exception) {}
    }

    override fun onPause() {
        try { CookieManager.getInstance().flush() } catch (_: Exception) {}
        super.onPause()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (this::webView.isInitialized && webView.canGoBack()) {
            webView.goBack()
        } else {
            super.onBackPressed()
        }
    }
}
"""

GEMINI_PLATFORM_VIEW_KT = r"""package com.dnt.github_push_dnt

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.Toast
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.json.JSONObject

class GeminiPlatformViewFactory(
    private val activityContext: Context
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val url = (params?.get("url") as? String)?.trim().orEmpty()
            .ifEmpty { "https://gemini.google.com/app" }
        return GeminiPlatformView(activityContext, url)
    }
}

@SuppressLint("SetJavaScriptEnabled")
class GeminiPlatformView(
    private val context: Context,
    initialUrl: String
) : PlatformView {

    companion object {
        @Volatile
        var activeInstance: GeminiPlatformView? = null
        @Volatile
        var onUrlChanged: ((String) -> Unit)? = null
        @Volatile
        var onWatchStatus: ((String) -> Unit)? = null
        @Volatile
        var continuousZipWatchEnabled: Boolean = false
        @Volatile
        var continuousRestrictUrls: Boolean = false
        @Volatile
        var continuousAllowedUrls: List<String> = emptyList()
        @Volatile
        var projectVersionsByUrl: Map<String, String> = emptyMap()

        private const val HOME_URL = "https://gemini.google.com/app"
        private const val HOME_KEY = "home"
        private const val MAX_PROJECT_TABS = 5

        fun normalizeChatUrl(raw: String?): String {
            val s = (raw ?: "").trim().substringBefore('#').substringBefore('?').trimEnd('/')
                .lowercase(java.util.Locale.ROOT)
            return s.replace(Regex("://gemini\\.google\\.com/u/\\d+/"), "://gemini.google.com/")
        }

        private fun tabKeyFor(rawUrl: String?): String {
            val norm = normalizeChatUrl(rawUrl)
            if (norm.isEmpty() || norm == HOME_URL || norm.endsWith("gemini.google.com")) {
                return HOME_KEY
            }
            return norm
        }

        private const val CHROME_MOBILE_UA =
            "Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    }

    private class TabState(
        val key: String,
        val initialUrl: String,
        val webView: WebView,
        var pendingPrompt: String = "",
        var pendingAutoDownload: Boolean = false,
        var awaitingLoadToSend: Boolean = false,
        var activePromptUrl: String = "",
        var activePromptText: String = "",
        var activePromptConfirmed: Boolean = true,
        var lastLoadAtMs: Long = System.currentTimeMillis(),
        var sendWatchdogRunnable: Runnable? = null,
        var autoFixDeadlineMs: Long = 0L,
        var needsReconnect: Boolean = false,
        var lastReloadAtMs: Long = 0L,
        var unresponsiveTicks: Int = 0
    ) {
        fun isAutoFixBusy(now: Long): Boolean {
            return awaitingLoadToSend || !activePromptConfirmed || autoFixDeadlineMs > now
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val tabContainer: FrameLayout = FrameLayout(context).apply {
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
    }
    private val tabs = LinkedHashMap<String, TabState>()
    private var visibleTabKey: String = HOME_KEY
    private var lastReportedUrl: String = ""
    private var zipKeepAliveRunnable: Runnable? = null
    private var continuousWatchRunnable: Runnable? = null
    private var lastRoundRobinRefreshAtMs: Long = System.currentTimeMillis()

    private fun reportUrl(url: String?) {
        val u = (url ?: "").trim()
        if (u.isNotEmpty() && u != lastReportedUrl) {
            lastReportedUrl = u
            try {
                onUrlChanged?.invoke(u)
            } catch (_: Exception) {}
        }
    }

    private fun buildContWatchJs(): String = listOf(
        "(function(){",
        "  try {",
        "    if (!location.href || location.href.toLowerCase().indexOf('gemini.google.com') < 0) return 'Không phải trang Gemini';",
        "    if (window.__dntErrZipTimer) return 'Đang chờ tải ZIP từ luồng gửi lỗi';",
        "    if (typeof navigator !== 'undefined' && navigator.onLine === false) return '__DNT_TAB_BROKEN__:offline';",
        "    if (document.readyState === 'complete') {",
        "      var bodyTxt = ((document.body && document.body.innerText) || '').trim();",
        "      var lowerBody = bodyTxt.toLowerCase();",
        "      if (lowerBody.length < 2000 && (",
        "        lowerBody.indexOf('err_internet_disconnected') >= 0 ||",
        "        lowerBody.indexOf('err_network_changed') >= 0 ||",
        "        lowerBody.indexOf('err_connection_') >= 0 ||",
        "        lowerBody.indexOf('err_name_not_resolved') >= 0 ||",
        "        lowerBody.indexOf('something went wrong') >= 0 ||",
        "        lowerBody.indexOf('đã xảy ra lỗi') >= 0 ||",
        "        lowerBody.indexOf('không có kết nối') >= 0",
        "      )) {",
        "        return '__DNT_TAB_BROKEN__:error_page';",
        "      }",
        "      var hasChatUi = !!document.querySelector('user-query, model-response, message-content, rich-textarea, [contenteditable=\"true\"], textarea');",
        "      if (!hasChatUi) {",
        "        window.__dntEmptyDomTicks = (window.__dntEmptyDomTicks || 0) + 1;",
        "        if (window.__dntEmptyDomTicks >= 4) {",
        "          window.__dntEmptyDomTicks = 0;",
        "          return '__DNT_TAB_BROKEN__:empty_dom';",
        "        }",
        "      } else {",
        "        window.__dntEmptyDomTicks = 0;",
        "      }",
        "    }",
        "    if (!window.__dntDownloadHookedV2) {",
        "      window.__dntDownloadHookedV2 = true;",
        "      window.__dntDownloadHooked = true;",
        "      function dntSendBlobUrl(url, name){",
        "        try {",
        "          fetch(url).then(function(r){ return r.blob(); }).then(function(b){",
        "            var rd = new FileReader();",
        "            rd.onloadend = function(){",
        "              var res = rd.result || '';",
        "              var idx = res.indexOf(',');",
        "              var b64 = idx >= 0 ? res.substring(idx + 1) : res;",
        "              if (window.DntZipBlobBridge && b64) {",
        "                window.__dntZipDownloadStarted = true;",
        "                window.DntZipBlobBridge.saveBase64File(name || 'gemini_fix.zip', b64);",
        "              }",
        "            };",
        "            rd.readAsDataURL(b);",
        "          }).catch(function(){});",
        "        } catch(e){}",
        "      }",
        "      var dntOrigAnchorClick = HTMLAnchorElement.prototype.click;",
        "      HTMLAnchorElement.prototype.click = function(){",
        "        try {",
        "          var h = (this.getAttribute('href') || this.href || '').trim();",
        "          var dl = (this.getAttribute('download') || '').trim();",
        "          if (h.indexOf('blob:') === 0) {",
        "            window.__dntZipDownloadStarted = true;",
        "            dntSendBlobUrl(h, dl || 'gemini_fix.zip');",
        "            return;",
        "          }",
        "          var hl = h.toLowerCase();",
        "          var isFileUrl = (hl.indexOf('http://') === 0 || hl.indexOf('https://') === 0) && (!!dl || hl.indexOf('usercontent.google.com') >= 0 || hl.indexOf('googleapis.com') >= 0 || hl.indexOf('download') >= 0 || hl.indexOf('.zip') >= 0 || hl.indexOf('export') >= 0);",
        "          if (isFileUrl && window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) {",
        "            window.__dntZipDownloadStarted = true;",
        "            window.DntZipBlobBridge.saveHttpUrl(h, dl);",
        "            return;",
        "          }",
        "        } catch(e){}",
        "        return dntOrigAnchorClick.apply(this, arguments);",
        "      };",
        "      var dntOrigOpen = window.open;",
        "      window.open = function(u){",
        "        try {",
        "          var s = String(u || '').trim();",
        "          var sl = s.toLowerCase();",
        "          if (sl.indexOf('blob:') === 0) {",
        "            window.__dntZipDownloadStarted = true;",
        "            dntSendBlobUrl(s, 'gemini_fix.zip');",
        "            return null;",
        "          }",
        "          if ((sl.indexOf('http://') === 0 || sl.indexOf('https://') === 0) && sl.indexOf('gemini.google.com/app') < 0 && window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) {",
        "            window.__dntZipDownloadStarted = true;",
        "            window.DntZipBlobBridge.saveHttpUrl(s, '');",
        "            return null;",
        "          }",
        "        } catch(e){}",
        "        return dntOrigOpen.apply(this, arguments);",
        "      };",
        "    }",
        "    function qDeep(root, sel) {",
        "      var out = [];",
        "      try { var list = root.querySelectorAll(sel); for (var i=0;i<list.length;i++) out.push(list[i]); } catch(e){}",
        "      try { var all = root.querySelectorAll('*'); for (var j=0;j<all.length;j++){ if (all[j].shadowRoot){ var sub = qDeep(all[j].shadowRoot, sel); for (var k=0;k<sub.length;k++) out.push(sub[k]); } } } catch(e){}",
        "      return out;",
        "    }",
        "    function isUserPromptArea(el) {",
        "      return !!(el && el.closest && el.closest('rich-textarea, form, input-container, user-query, .user-query-container, code, pre'));",
        "    }",
        "    function cmpSemver(a, b) {",
        "      var pa = a.split('.').map(function(x){ return parseInt(x, 10) || 0; });",
        "      var pb = b.split('.').map(function(x){ return parseInt(x, 10) || 0; });",
        "      var n = Math.max(pa.length, pb.length);",
        "      for (var i=0; i<n; i++) { var d = (pa[i]||0) - (pb[i]||0); if (d !== 0) return d; }",
        "      return 0;",
        "    }",
        "    function extractMaxSemver(txt, curVer) {",
        "      var s = String(txt || '');",
        "      var curMaj = -1;",
        "      var cm = String(curVer || '').match(/(\\d+)\\.\\d+\\.\\d+/);",
        "      if (cm) curMaj = parseInt(cm[1], 10);",
        "      var prefRe = /(?:\\bv|version\\s+|bản\\s+)(\\d+\\.\\d+\\.\\d+)\\b/gi;",
        "      var bareRe = /\\b(\\d+\\.\\d+\\.\\d+)\\b/g;",
        "      function pickBest(re) {",
        "        var sameMaj = ''; var anyBest = ''; var m;",
        "        while ((m = re.exec(s)) !== null) {",
        "          var v = m[1];",
        "          var maj = parseInt(v.split('.')[0], 10);",
        "          if (curMaj >= 0 && maj === curMaj) {",
        "            if (!sameMaj || cmpSemver(v, sameMaj) > 0) sameMaj = v;",
        "          }",
        "          if (!anyBest || cmpSemver(v, anyBest) > 0) anyBest = v;",
        "        }",
        "        return sameMaj || anyBest;",
        "      }",
        "      var best = pickBest(prefRe) || pickBest(bareRe);",
        "      return best ? ('v' + best) : '';",
        "    }",
        "    function extractZipNameFromEl(el) {",
        "      if (!el) return '';",
        "      var attrs = [el.getAttribute && el.getAttribute('download'), el.getAttribute && el.getAttribute('aria-label'), el.getAttribute && el.getAttribute('title'), el.getAttribute && el.getAttribute('href'), (el.innerText || el.textContent)];",
        "      for (var i=0; i<attrs.length; i++) {",
        "        var m = String(attrs[i] || '').match(/([A-Za-z0-9._-]+\\.zip)\\b/i);",
        "        if (m && m[1]) return m[1];",
        "      }",
        "      var p = el.parentElement;",
        "      for (var k=0; k<6 && p; k++, p = p.parentElement) {",
        "        var pt = ((p.innerText || p.textContent) || '').trim();",
        "        if (pt.length > 3 && pt.length <= 360) {",
        "          var pm = pt.match(/([A-Za-z0-9._-]+\\.zip)\\b/i);",
        "          if (pm && pm[1]) return pm[1];",
        "        }",
        "      }",
        "      return '';",
        "    }",
        "    var urlKey = location.href.split('#')[0];",
        "    var curVer = '';",
        "    try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.getProjectVersionForUrl) curVer = String(window.DntZipBlobBridge.getProjectVersionForUrl(urlKey) || ''); } catch(e){}",
        "    if (!window.__dntScrolledBottomOnce && document.readyState === 'complete') {",
        "      window.__dntScrolledBottomOnce = true;",
        "      try {",
        "        var scrollers = document.querySelectorAll('infinite-scroller, .chat-history, [data-test-id=\"chat-history-container\"], main');",
        "        for (var si=0; si<scrollers.length; si++) { if (scrollers[si].scrollHeight > scrollers[si].clientHeight) scrollers[si].scrollTop = scrollers[si].scrollHeight; }",
        "        window.scrollTo(0, document.body ? document.body.scrollHeight : 999999);",
        "      } catch(e){}",
        "    }",
        "    function resolveCardIdentity(el, cardContainer) {",
        "      var zName = extractZipNameFromEl(el) || extractZipNameFromEl(cardContainer);",
        "      if (zName) return zName;",
        "      var rawTitle = '';",
        "      var srcEl = cardContainer || el;",
        "      if (srcEl) {",
        "        var lines = String(srcEl.innerText || srcEl.textContent || '').split(/\\r?\\n/).map(function(s){ return s.trim(); }).filter(function(s){",
        "          var sl = s.toLowerCase();",
        "          return s.length > 1 && sl !== 'file' && sl !== 'tệp' && sl !== 'zip' && sl !== 'download' && sl !== 'tải xuống' && sl !== 'file_download';",
        "        });",
        "        if (lines.length > 0) rawTitle = lines[0].replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 60);",
        "      }",
        "      var ver = extractMaxSemver(rawTitle, curVer);",
        "      if (!ver && srcEl) {",
        "        var resp = srcEl.closest && srcEl.closest('model-response, .response-container, message-content, [data-message-author-role=\"model\"]');",
        "        if (resp) {",
        "          ver = extractMaxSemver(resp.innerText || resp.textContent || '', curVer);",
        "        } else {",
        "          var p = srcEl.parentElement;",
        "          for (var k=0; k<8 && p; k++, p = p.parentElement) {",
        "            var pt = String(p.innerText || p.textContent || '');",
        "            if (pt.length > 30 && pt.length <= 6000) {",
        "              var pv = extractMaxSemver(pt, curVer);",
        "              if (pv) { ver = pv; break; }",
        "            }",
        "          }",
        "        }",
        "      }",
        "      var base = rawTitle || 'gemini_file';",
        "      if (ver && base.toLowerCase().indexOf(ver.toLowerCase()) < 0) base = base + '-' + ver;",
        "      return base + '.zip';",
        "    }",
        "    function findLatestFileCard() {",
        "      var candidates = []; var seen = new Set();",
        "      function pushC(btnEl, containerEl) {",
        "        if (!btnEl || seen.has(btnEl)) return;",
        "        seen.add(btnEl);",
        "        var name = resolveCardIdentity(btnEl, containerEl);",
        "        candidates.push({ el: btnEl, card: containerEl || btnEl, name: name });",
        "      }",
        "      qDeep(document, 'span, div, p, small').forEach(function(leaf){",
        "        if (leaf.children && leaf.children.length > 0) return;",
        "        if (isUserPromptArea(leaf)) return;",
        "        var lt = (leaf.textContent || '').trim();",
        "        var ltl = lt.toLowerCase();",
        "        var isFileLeaf = (ltl === 'file' || ltl === 'tệp' || ltl === 'zip' || ltl.endsWith('.zip') || /^zip(\\s|[·•\\-]|$)/i.test(ltl) || /^tệp(\\s|[·•\\-]|$)/i.test(ltl));",
        "        if (!isFileLeaf) return;",
        "        var cardBtn = null; var cardBox = null; var p = leaf.parentElement;",
        "        for (var k=0; k<6 && p; k++, p = p.parentElement) {",
        "          var pt = ((p.innerText || p.textContent) || '').trim();",
        "          if (pt.length > 3 && pt.length <= 320) {",
        "            var btns = p.querySelectorAll('button, a[href], [role=\"button\"]');",
        "            if (btns && btns.length > 0) {",
        "              cardBox = p;",
        "              for (var bi=0; bi<btns.length; bi++) {",
        "                var bl = ((btns[bi].getAttribute('aria-label') || '') + ' ' + (btns[bi].getAttribute('title') || '') + ' ' + (btns[bi].textContent || '')).toLowerCase();",
        "                if (bl.indexOf('tải') >= 0 || bl.indexOf('download') >= 0 || bl.indexOf('save') >= 0) { cardBtn = btns[bi]; break; }",
        "              }",
        "              if (!cardBtn) cardBtn = btns[btns.length - 1];",
        "              break;",
        "            }",
        "            if (p.querySelector('svg, mat-icon')) { cardBox = p; cardBtn = p; break; }",
        "          }",
        "        }",
        "        if (!cardBtn && leaf.closest) { cardBtn = leaf.closest('button, a[href], [role=\"button\"]'); cardBox = cardBtn; }",
        "        if (cardBtn) pushC(cardBtn, cardBox);",
        "      });",
        "      qDeep(document, 'a[href], button, [role=\"button\"]').forEach(function(el){",
        "        if (isUserPromptArea(el)) return;",
        "        var z = extractZipNameFromEl(el);",
        "        if (z) { pushC(el, el.parentElement || el); return; }",
        "        var a = ((el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '') + ' ' + (el.textContent || '')).toLowerCase();",
        "        var isDl = (a.indexOf('tải xuống') >= 0 || a.indexOf('tải tệp') >= 0 || a.indexOf('download') >= 0 || a.trim() === 'file_download');",
        "        if (isDl && a.indexOf('hình ảnh') < 0 && a.indexOf('image') < 0 && a.indexOf('bảng') < 0 && a.indexOf('sheet') < 0) {",
        "          var p = el.parentElement;",
        "          for (var k=0; k<4 && p; k++, p = p.parentElement) {",
        "            var pt = ((p.innerText || p.textContent) || '').trim();",
        "            if (pt.length > 3 && pt.length <= 280) { pushC(el, p); break; }",
        "          }",
        "        }",
        "      });",
        "      return candidates.length > 0 ? { item: candidates[candidates.length - 1], count: candidates.length } : { item: null, count: 0 };",
        "    }",
        "    function pickBest(el){",
        "      if (!el || !el.querySelectorAll) return el;",
        "      var btns = el.querySelectorAll('button, a[href], [role=\"button\"]');",
        "      for (var i=0; i<btns.length; i++) {",
        "        var b = btns[i];",
        "        var lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
        "        if (lbl.indexOf('download') >= 0 || lbl.indexOf('tải') >= 0 || lbl.indexOf('save') >= 0) return b;",
        "      }",
        "      return btns.length > 0 ? btns[0] : el;",
        "    }",
        "    function dispatchReal(target){",
        "      if (!target) return;",
        "      try { target.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch(e){}",
        "      var opts = { bubbles: true, cancelable: true, composed: true, view: window };",
        "      try { target.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch(e){}",
        "      try { target.dispatchEvent(new MouseEvent('mousedown', opts)); } catch(e){}",
        "      try { target.dispatchEvent(new PointerEvent('pointerup', opts)); } catch(e){}",
        "      try { target.dispatchEvent(new MouseEvent('mouseup', opts)); } catch(e){}",
        "      try { target.click(); } catch(e){ try { target.dispatchEvent(new MouseEvent('click', opts)); } catch(e2){} }",
        "    }",
        "    var found = findLatestFileCard();",
        "    var latest = found.item;",
        "    if (!latest || !latest.name) return 'Đang quét: chưa thấy thẻ file ZIP (0/' + found.count + ')';",
        "    var verTag = curVer ? (' (dự án: ' + curVer + ')') : '';",
        "    var marker = latest.name.toLowerCase();",
        "    if (window.__dntZipDownloadStarted && window.__dntZipDownloadMarker === marker) {",
        "      window.__dntZipDownloadStarted = false;",
        "      window.__dntZipDownloadMarker = '';",
        "      try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.setTabCheckpoint) window.DntZipBlobBridge.setTabCheckpoint(urlKey, marker); } catch(e){}",
        "      return 'Đã kích hoạt tải: ' + latest.name + verTag;",
        "    }",
        "    var saved = '';",
        "    try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.getTabCheckpoint) saved = String(window.DntZipBlobBridge.getTabCheckpoint(urlKey) || ''); } catch(e){}",
        "    if (saved && saved === marker) return 'Đã tới mốc: ' + latest.name + verTag;",
        "    var isGen = !!document.querySelector('button.send-button.stop, button[aria-label*=\"Stop\"], button[aria-label*=\"Dừng\"]');",
        "    window.__dntCpPending = window.__dntCpPending || {};",
        "    var ticks = (window.__dntCpPending[marker] || 0) + 1;",
        "    window.__dntCpPending[marker] = ticks;",
        "    if (isGen && ticks < 2) return 'Gemini đang trả lời... chờ tải ' + latest.name;",
        "    var shouldDl = false;",
        "    try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.shouldDownloadZipForUrl) shouldDl = !!window.DntZipBlobBridge.shouldDownloadZipForUrl(urlKey, latest.name); } catch(e){}",
        "    if (!shouldDl) {",
        "      try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.setTabCheckpoint) window.DntZipBlobBridge.setTabCheckpoint(urlKey, marker); } catch(e){}",
        "      return 'Bỏ qua (không mới hơn): ' + latest.name + verTag;",
        "    }",
        "    window.__dntCpCooldown = window.__dntCpCooldown || {};",
        "    var nowMs = Date.now();",
        "    if ((window.__dntCpCooldown[marker] || 0) > nowMs) return 'Đợi thử lại tải: ' + latest.name + verTag;",
        "    window.__dntCpTries = window.__dntCpTries || {};",
        "    var tries = (window.__dntCpTries[marker] || 0) + 1;",
        "    window.__dntCpTries[marker] = tries;",
        "    try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.setLastClickedZipName) window.DntZipBlobBridge.setLastClickedZipName(latest.name); } catch(e){}",
        "    try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onStepStatus) window.DntZipBlobBridge.onStepStatus('Tự động tải ZIP mới: ' + latest.name); } catch(e){}",
        "    var target = (tries === 2) ? latest.card : pickBest(latest.el);",
        "    var href = (target && target.getAttribute && target.getAttribute('href') || '').trim();",
        "    if (href && (href.indexOf('http://') === 0 || href.indexOf('https://') === 0) && window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) {",
        "      try { if (window.DntZipBlobBridge.setTabCheckpoint) window.DntZipBlobBridge.setTabCheckpoint(urlKey, marker); } catch(e){}",
        "      window.DntZipBlobBridge.saveHttpUrl(href, latest.name);",
        "      return 'Đang tải trực tiếp: ' + latest.name + verTag;",
        "    } else {",
        "      window.__dntZipDownloadStarted = false;",
        "      window.__dntZipDownloadMarker = marker;",
        "      dispatchReal(target);",
        "      if (window.__dntZipDownloadStarted) {",
        "        window.__dntZipDownloadStarted = false;",
        "        window.__dntZipDownloadMarker = '';",
        "        try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.setTabCheckpoint) window.DntZipBlobBridge.setTabCheckpoint(urlKey, marker); } catch(e){}",
        "        return 'Đã kích hoạt tải: ' + latest.name + verTag;",
        "      }",
        "      if (tries >= 4) {",
        "        window.__dntCpTries[marker] = 0;",
        "        window.__dntCpCooldown[marker] = nowMs + 25000;",
        "        return 'Chưa tải được (sẽ thử lại sau 25s): ' + latest.name + verTag;",
        "      }",
        "      return 'Đang bấm tải (#' + tries + '): ' + latest.name + verTag;",
        "    }",
        "  } catch(e) { return 'Lỗi quét JS: ' + (e && e.message ? e.message : e); }",
        "})();"
    ).joinToString("\n")

    private val contWatchJs: String = buildContWatchJs()

    private fun createTab(key: String, url: String, makeVisible: Boolean): TabState {
        // Evict oldest background project tab if over MAX_PROJECT_TABS
        val now = System.currentTimeMillis()
        val projectKeys = tabs.keys.filter { it != HOME_KEY }
        if (key != HOME_KEY && projectKeys.size >= MAX_PROJECT_TABS) {
            val evictKey = projectKeys.firstOrNull { k ->
                val t = tabs[k]
                k != visibleTabKey && t != null && !t.isAutoFixBusy(now)
            }
            if (evictKey != null) {
                destroyTab(evictKey)
            }
        }

        val wv = WebView(context)
        val settings = wv.settings
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.databaseEnabled = true
        settings.allowFileAccess = true
        settings.loadWithOverviewMode = true
        settings.useWideViewPort = true
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
        settings.userAgentString = GeminiBackgroundWorker.resolveNativeChromeUa(context)

        val cookieMgr = CookieManager.getInstance()
        cookieMgr.setAcceptCookie(true)
        cookieMgr.setAcceptThirdPartyCookies(wv, true)

        val tab = TabState(key = key, initialUrl = url, webView = wv)

        wv.webChromeClient = WebChromeClient()
        wv.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                return false
            }

            override fun onPageStarted(view: WebView?, pageUrl: String?, favicon: android.graphics.Bitmap?) {
                super.onPageStarted(view, pageUrl, favicon)
                if (visibleTabKey == tab.key) reportUrl(pageUrl)
            }

            override fun doUpdateVisitedHistory(view: WebView?, pageUrl: String?, isReload: Boolean) {
                super.doUpdateVisitedHistory(view, pageUrl, isReload)
                if (visibleTabKey == tab.key) reportUrl(pageUrl)
                if (continuousZipWatchEnabled && (pageUrl ?: "").lowercase().contains("gemini.google.com")) {
                    startContinuousZipWatch()
                }
            }

            override fun onPageFinished(view: WebView?, pageUrl: String?) {
                super.onPageFinished(view, pageUrl)
                tab.lastLoadAtMs = System.currentTimeMillis()
                if (visibleTabKey == tab.key) reportUrl(pageUrl)
                try { CookieManager.getInstance().flush() } catch (_: Exception) {}
                val u = (pageUrl ?: "").lowercase()
                if (u.startsWith("chrome-error://") || u == "about:blank") {
                    tab.needsReconnect = true
                } else if (u.contains("gemini.google.com")) {
                    tab.needsReconnect = false
                    tab.unresponsiveTicks = 0
                    val hintJs = listOf(
                        "(function(){",
                        "  if (window.__dntZipHintHooked) return;",
                        "  window.__dntZipHintHooked = true;",
                        "  document.addEventListener('click', function(ev){",
                        "    try {",
                        "      var n = ev.target;",
                        "      for (var k = 0; k < 7 && n; k++, n = n.parentElement) {",
                        "        var txt = ((n.innerText || n.textContent) || '').trim();",
                        "        var m = txt.match(/([A-Za-z0-9._-]+\\.zip)\\b/i);",
                        "        if (m && m[1] && window.DntZipBlobBridge && window.DntZipBlobBridge.setLastClickedZipName) {",
                        "          window.DntZipBlobBridge.setLastClickedZipName(m[1]);",
                        "          break;",
                        "        }",
                        "      }",
                        "    } catch (e) {}",
                        "  }, true);",
                        "})();"
                    ).joinToString("\n")
                    wv.evaluateJavascript(hintJs, null)
                    if (continuousZipWatchEnabled) {
                        startContinuousZipWatch()
                    }
                }
                if (tab.awaitingLoadToSend && tab.pendingPrompt.isNotEmpty() && u.contains("gemini.google.com")) {
                    tab.awaitingLoadToSend = false
                    val p = tab.pendingPrompt
                    val dl = tab.pendingAutoDownload
                    tab.pendingPrompt = ""
                    tab.pendingAutoDownload = false
                    injectPromptSend(tab, p, dl)
                }
            }

            override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                super.onReceivedError(view, request, error)
                if (request?.isForMainFrame == true) {
                    tab.needsReconnect = true
                }
                if (request?.isForMainFrame == true && !tab.activePromptConfirmed && tab.activePromptText.isNotEmpty()) {
                    tab.awaitingLoadToSend = false
                    tab.pendingPrompt = ""
                    tab.pendingAutoDownload = false
                    tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                    tab.sendWatchdogRunnable = null
                    val u = tab.activePromptUrl
                    val p = tab.activePromptText
                    tab.activePromptText = ""
                    GeminiBackgroundWorker.clearPromptDedupForRetry(u, p)
                    GeminiBackgroundWorker.scheduleOutboxRetry(context.applicationContext, "Mất mạng khi tải Gemini")
                }
            }

            override fun onRenderProcessGone(view: WebView?, detail: android.webkit.RenderProcessGoneDetail?): Boolean {
                val deadKey = tab.key
                val deadUrl = tab.initialUrl
                val wasVisible = (visibleTabKey == deadKey)
                mainHandler.post {
                    try {
                        destroyTab(deadKey)
                        if (activeInstance === this@GeminiPlatformView && !isAnyTabOnCaptcha()) {
                            val delayMs = if (wasVisible) 500L else 2500L
                            mainHandler.postDelayed({
                                if (activeInstance === this@GeminiPlatformView && !tabs.containsKey(deadKey) && !isAnyTabOnCaptcha()) {
                                    createTab(deadKey, deadUrl, makeVisible = wasVisible)
                                    startContinuousZipWatch()
                                }
                            }, delayMs)
                        }
                    } catch (_: Exception) {}
                }
                return true
            }
        }

        wv.addJavascriptInterface(
            GeminiBackgroundWorker.DntZipBlobBridge(
                context = context.applicationContext,
                onSaved = {
                    tab.autoFixDeadlineMs = 0L
                },
                onSent = {
                    tab.activePromptConfirmed = true
                    tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                    tab.sendWatchdogRunnable = null
                    val u = tab.activePromptUrl
                    val p = tab.activePromptText
                    tab.activePromptText = ""
                    if (p.isNotEmpty()) {
                        GeminiBackgroundWorker.markPendingErrorPromptSent(context.applicationContext, u, p)
                    }
                },
                onFailed = { reason ->
                    if (!tab.activePromptConfirmed && tab.activePromptText.isNotEmpty()) {
                        tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                        tab.sendWatchdogRunnable = null
                        tab.autoFixDeadlineMs = 0L
                        val u = tab.activePromptUrl
                        val p = tab.activePromptText
                        tab.activePromptText = ""
                        GeminiBackgroundWorker.clearPromptDedupForRetry(u, p)
                        GeminiBackgroundWorker.scheduleOutboxRetry(
                            context.applicationContext,
                            reason.ifBlank { "Chưa gửi được tin nhắn" }
                        )
                    }
                }
            ),
            "DntZipBlobBridge"
        )

        wv.setDownloadListener { dlUrl, userAgent, contentDisposition, mimeType, _ ->
            try {
                wv.evaluateJavascript("window.__dntZipDownloadStarted = true;", null)
                GeminiBackgroundWorker.handleBlobOrHttpDownload(
                    context = context.applicationContext,
                    webView = wv,
                    url = dlUrl,
                    userAgent = userAgent,
                    contentDisposition = contentDisposition,
                    mimeType = mimeType
                )
            } catch (_: Exception) {}
        }

        val lp = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        )
        wv.visibility = if (makeVisible) View.VISIBLE else View.INVISIBLE
        tabContainer.addView(wv, lp)
        tabs[key] = tab
        wv.loadUrl(url)
        return tab
    }

    private fun destroyTab(key: String) {
        val tab = tabs.remove(key) ?: return
        tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        tab.sendWatchdogRunnable = null
        try {
            tabContainer.removeView(tab.webView)
            tab.webView.stopLoading()
            tab.webView.destroy()
        } catch (_: Exception) {}
    }

    private fun showTab(key: String) {
        visibleTabKey = key
        for ((k, t) in tabs) {
            t.webView.visibility = if (k == key) View.VISIBLE else View.INVISIBLE
            if (k == key) {
                try {
                    t.webView.onResume()
                    t.webView.resumeTimers()
                } catch (_: Exception) {}
            }
        }
        val curTab = tabs[key]
        if (curTab != null) {
            reportUrl(curTab.webView.url ?: curTab.initialUrl)
        }
    }

    private fun getOrCreateTab(url: String, makeVisible: Boolean): TabState {
        val target = url.trim().ifEmpty { HOME_URL }
        val key = tabKeyFor(target)
        val existing = tabs[key]
        if (existing != null) {
            if (makeVisible) showTab(key)
            return existing
        }
        val created = createTab(key, target, makeVisible)
        if (makeVisible) showTab(key)
        return created
    }

    private fun stopContinuousZipWatch() {
        continuousWatchRunnable?.let { mainHandler.removeCallbacks(it) }
        continuousWatchRunnable = null
    }

    fun setContinuousZipWatch(enabled: Boolean) {
        syncProjectTabs(enabled, continuousAllowedUrls)
    }

    fun syncProjectTabs(enabled: Boolean, allowedUrls: List<String>) {
        continuousZipWatchEnabled = enabled
        continuousAllowedUrls = allowedUrls
        mainHandler.post {
            val wantedKeys = if (enabled) {
                allowedUrls.map { tabKeyFor(it) }.filter { it != HOME_KEY }.distinct().take(MAX_PROJECT_TABS).toSet()
            } else {
                emptySet()
            }
            val now = System.currentTimeMillis()
            // Remove background tabs for projects that were turned OFF
            val toRemove = tabs.keys.filter { k ->
                k != HOME_KEY && k != visibleTabKey && k !in wantedKeys && !(tabs[k]?.isAutoFixBusy(now) ?: false)
            }
            for (k in toRemove) destroyTab(k)

            if (enabled) {
                // Automatically open each selected project tab (up to MAX_PROJECT_TABS = 5) in the background
                // with gentle 8s spacing (3s, 11s, 19s, 27s, 35s) + real native UA + CAPTCHA brake so it works
                // completely hands-free without user tapping any tab and without triggering Google /sorry bursts.
                var staggerIdx = 0
                for (rawUrl in allowedUrls.take(MAX_PROJECT_TABS)) {
                    val u = rawUrl.trim()
                    val k = tabKeyFor(u)
                    if (k != HOME_KEY && !tabs.containsKey(k)) {
                        val delay = 3000L + (staggerIdx * 8000L)
                        staggerIdx++
                        mainHandler.postDelayed({
                            if (activeInstance === this@GeminiPlatformView &&
                                continuousZipWatchEnabled &&
                                !isAnyTabOnCaptcha() &&
                                !tabs.containsKey(k)
                            ) {
                                createTab(k, u, makeVisible = false)
                            }
                        }, delay)
                    }
                }
                startContinuousZipWatch()
            } else {
                stopContinuousZipWatch()
                for (t in tabs.values) {
                    try {
                        t.webView.evaluateJavascript("window.__dntContSeen = null; window.__dntContPending = null;", null)
                    } catch (_: Exception) {}
                }
            }
        }
    }

    private fun isAnyTabOnCaptcha(): Boolean {
        return tabs.values.any { t ->
            val u = (t.webView.url ?: "").lowercase(java.util.Locale.ROOT)
            u.contains("google.com/sorry") || u.contains("/sorry/index")
        }
    }

    private fun startContinuousZipWatch() {
        if (!continuousZipWatchEnabled) return
        if (continuousWatchRunnable != null) return
        val r = object : Runnable {
            override fun run() {
                if (activeInstance !== this@GeminiPlatformView || !continuousZipWatchEnabled) {
                    stopContinuousZipWatch()
                    return
                }
                if (isAnyTabOnCaptcha()) {
                    if (continuousWatchRunnable != null) {
                        mainHandler.postDelayed(this, 4000L)
                    }
                    return
                }
                val now = System.currentTimeMillis()
                val online = GeminiBackgroundWorker.isNetworkOnline(context.applicationContext)
                if (!online) {
                    if (continuousWatchRunnable != null) {
                        mainHandler.postDelayed(this, 4000L)
                    }
                    return
                }
                val allowedKeys = continuousAllowedUrls.map { tabKeyFor(it) }.toSet()
                for (tab in tabs.values.toList()) {
                    try {
                        // Never interfere with a tab currently running Auto-Fix
                        if (tab.isAutoFixBusy(now)) continue
                        val rawUrl = (tab.webView.url ?: tab.initialUrl).trim()
                        val rawLower = rawUrl.lowercase()
                        val isErrorUrl = rawLower.isBlank() ||
                            rawLower.startsWith("chrome-error://") ||
                            rawLower.startsWith("about:blank")
                        val curNorm = normalizeChatUrl(if (isErrorUrl) tab.initialUrl else rawUrl)
                        if (!curNorm.contains("gemini.google.com")) continue
                        val allowThisTab = when {
                            tab.key != HOME_KEY && tab.key in allowedKeys -> true
                            !continuousRestrictUrls -> true
                            else -> curNorm.isNotEmpty() && continuousAllowedUrls.any { normalizeChatUrl(it) == curNorm }
                        }
                        if (allowThisTab) {
                            if (isErrorUrl || tab.needsReconnect) {
                                reconnectBrokenTab(tab, if (isErrorUrl) "trang lỗi" else "mất kết nối")
                                continue
                            }
                            if ((now - tab.lastLoadAtMs) >= 20_000L && tab.unresponsiveTicks >= 4) {
                                reconnectBrokenTab(tab, "tab treo")
                                continue
                            }
                            tab.webView.onResume()
                            tab.webView.resumeTimers()
                            if ((now - tab.lastLoadAtMs) >= 20_000L) {
                                tab.unresponsiveTicks++
                            }
                            val isVis = (tab.key == visibleTabKey)
                            tab.webView.evaluateJavascript(contWatchJs) { rawRes ->
                                tab.unresponsiveTicks = 0
                                if (!rawRes.isNullOrBlank() && rawRes != "null") {
                                    try {
                                        val cleaned = org.json.JSONTokener(rawRes).nextValue()?.toString()?.trim() ?: ""
                                        if (cleaned.startsWith("__DNT_TAB_BROKEN__:")) {
                                            val reason = cleaned.substringAfter("__DNT_TAB_BROKEN__:").ifBlank { "lỗi trang" }
                                            tab.needsReconnect = true
                                            reconnectBrokenTab(tab, reason)
                                        } else if (isVis && cleaned.isNotEmpty()) {
                                            onWatchStatus?.invoke(cleaned)
                                        }
                                    } catch (_: Exception) {}
                                }
                            }
                        } else if (tab.key == visibleTabKey) {
                            onWatchStatus?.invoke("Tab này chưa bật trong danh sách Theo dõi (X/5)")
                        }
                    } catch (_: Exception) {}
                }
                maybeRoundRobinRefreshOneTab(now, allowedKeys)
                if (continuousWatchRunnable != null) {
                    mainHandler.postDelayed(this, 3000L)
                }
            }
        }
        continuousWatchRunnable = r
        mainHandler.postDelayed(r, 2500L)
    }

    private fun stopZipKeepAlive() {
        zipKeepAliveRunnable?.let { mainHandler.removeCallbacks(it) }
        zipKeepAliveRunnable = null
    }

    private fun startZipKeepAlive() {
        if (zipKeepAliveRunnable != null) return
        val r = object : Runnable {
            override fun run() {
                if (activeInstance !== this@GeminiPlatformView) {
                    stopZipKeepAlive()
                    return
                }
                val now = System.currentTimeMillis()
                var anyActive = false
                for (tab in tabs.values.toList()) {
                    if (tab.autoFixDeadlineMs > now) {
                        anyActive = true
                        try {
                            tab.webView.onResume()
                            tab.webView.resumeTimers()
                            tab.webView.evaluateJavascript(
                                "if (window.__dntPollZipOnce && !window.__dntZipDownloadStarted) window.__dntPollZipOnce();",
                                null
                            )
                        } catch (_: Exception) {}
                    }
                }
                if (anyActive && zipKeepAliveRunnable != null) {
                    mainHandler.postDelayed(this, 3000L)
                } else {
                    stopZipKeepAlive()
                }
            }
        }
        zipKeepAliveRunnable = r
        mainHandler.postDelayed(r, 3000L)
    }

    init {
        activeInstance = this
        val startUrl = initialUrl.trim().ifEmpty { HOME_URL }
        val startKey = tabKeyFor(startUrl)
        visibleTabKey = startKey
        createTab(startKey, startUrl, makeVisible = true)
        reportUrl(startUrl)
        if (continuousZipWatchEnabled) {
            syncProjectTabs(true, continuousAllowedUrls)
        }
    }

    fun loadUrl(url: String) {
        mainHandler.post {
            val target = url.trim().ifEmpty { HOME_URL }
            val key = tabKeyFor(target)
            if (tabs.containsKey(key)) {
                showTab(key)
            } else {
                getOrCreateTab(target, makeVisible = true)
            }
        }
    }

    fun keepAllWebViewsResumed() {
        mainHandler.post {
            for (t in tabs.values) {
                try {
                    t.webView.onResume()
                    t.webView.resumeTimers()
                } catch (_: Exception) {}
            }
        }
    }

    private fun reconnectBrokenTab(tab: TabState, reason: String) {
        val now = System.currentTimeMillis()
        if ((now - tab.lastReloadAtMs) < 60_000L) return
        if (tab.isAutoFixBusy(now) || isAnyTabOnCaptcha()) return
        if (!GeminiBackgroundWorker.isNetworkOnline(context.applicationContext)) return
        tab.needsReconnect = false
        tab.unresponsiveTicks = 0
        tab.lastReloadAtMs = now
        tab.lastLoadAtMs = now
        val rawUrl = (tab.webView.url ?: "").lowercase()
        val isErrorUrl = rawUrl.isBlank() ||
            rawUrl.startsWith("chrome-error://") ||
            rawUrl.startsWith("about:blank") ||
            !rawUrl.contains("gemini.google.com")
        if (tab.key == visibleTabKey) {
            onWatchStatus?.invoke("Đang kết nối lại tab lỗi ($reason)...")
        }
        if (isErrorUrl) {
            tab.webView.loadUrl(tab.initialUrl)
        } else {
            tab.webView.reload()
        }
    }

    private fun isScreenInteractive(): Boolean {
        return try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? android.os.PowerManager
            pm?.isInteractive ?: true
        } catch (_: Exception) {
            true
        }
    }

    private fun maybeRoundRobinRefreshOneTab(now: Long, allowedKeys: Set<String>) {
        if (isAnyTabOnCaptcha()) return
        val screenOn = isScreenInteractive()
        val globalIntervalMs = if (screenOn) 45_000L else 300_000L
        val minTabAgeMs = if (screenOn) 60_000L else 600_000L
        if ((now - lastRoundRobinRefreshAtMs) < globalIntervalMs) return

        val candidate = tabs.values
            .filter { tab ->
                val curNorm = normalizeChatUrl(tab.webView.url ?: tab.initialUrl)
                val isWatched = when {
                    tab.key != HOME_KEY && tab.key in allowedKeys -> true
                    !continuousRestrictUrls && curNorm.contains("gemini.google.com") -> true
                    else -> curNorm.isNotEmpty() && continuousAllowedUrls.any { normalizeChatUrl(it) == curNorm }
                }
                isWatched &&
                    !tab.isAutoFixBusy(now) &&
                    tab.webView.progress !in 1..99 &&
                    (now - tab.lastLoadAtMs) >= minTabAgeMs &&
                    (now - tab.lastReloadAtMs) >= minTabAgeMs
            }
            .minByOrNull { it.lastLoadAtMs }
            ?: return

        lastRoundRobinRefreshAtMs = now
        candidate.needsReconnect = false
        candidate.unresponsiveTicks = 0
        candidate.lastReloadAtMs = now
        candidate.lastLoadAtMs = now
        val rawUrl = (candidate.webView.url ?: "").lowercase()
        val isErrorUrl = rawUrl.isBlank() ||
            rawUrl.startsWith("chrome-error://") ||
            rawUrl.startsWith("about:blank") ||
            !rawUrl.contains("gemini.google.com")
        if (isErrorUrl) {
            candidate.webView.loadUrl(candidate.initialUrl)
        } else {
            candidate.webView.reload()
        }
    }

    fun ensureContinuousZipWatchAlive() {
        if (!continuousZipWatchEnabled) return
        mainHandler.post {
            if (continuousWatchRunnable == null) {
                startContinuousZipWatch()
            }
        }
    }

    fun kickContinuousZipWatch() {
        if (!continuousZipWatchEnabled) return
        mainHandler.post {
            keepAllWebViewsResumed()
            stopContinuousZipWatch()
            startContinuousZipWatch()
        }
    }

    fun reload() {
        mainHandler.post {
            tabs[visibleTabKey]?.webView?.reload()
        }
    }

    fun currentUrl(): String = tabs[visibleTabKey]?.webView?.url ?: tabs[visibleTabKey]?.initialUrl ?: HOME_URL

    fun sendErrorPrompt(url: String, prompt: String, autoDownloadZip: Boolean, fromOutboxRetry: Boolean = false) {
        val target = url.trim().ifEmpty { HOME_URL }
        if (prompt.isBlank()) return
        GeminiBackgroundWorker.enqueuePendingErrorPrompt(context.applicationContext, target, prompt, autoDownloadZip)
        if (!GeminiBackgroundWorker.isNetworkOnline(context.applicationContext)) {
            GeminiBackgroundWorker.clearPromptDedupForRetry(target, prompt)
            GeminiBackgroundWorker.scheduleOutboxRetry(context.applicationContext, "Đang mất mạng")
            mainHandler.post {
                Toast.makeText(context, "Đang mất mạng • Tự động gửi lỗi ngay khi có mạng", Toast.LENGTH_LONG).show()
            }
            return
        }
        if (!fromOutboxRetry && !GeminiBackgroundWorker.shouldAllowPromptSend(target, prompt)) return
        mainHandler.post {
            try {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText("GitHub Push Error", prompt))
            } catch (_: Exception) {}

            if (isAnyTabOnCaptcha()) {
                GeminiBackgroundWorker.clearPromptDedupForRetry(target, prompt)
                GeminiBackgroundWorker.scheduleOutboxRetry(context.applicationContext, "Đang chờ xác minh CAPTCHA trên Gemini")
                Toast.makeText(context, "Đang có CAPTCHA trên Gemini • Sẽ tự gửi lỗi sau khi xác minh", Toast.LENGTH_LONG).show()
                return@post
            }

            // Route directly into this project's dedicated tab without disturbing whatever tab the user is currently viewing!
            val key = tabKeyFor(target)
            val alreadyOpen = tabs.containsKey(key)
            val tab = getOrCreateTab(target, makeVisible = false)

            tab.activePromptUrl = target
            tab.activePromptText = prompt
            tab.activePromptConfirmed = false
            tab.autoFixDeadlineMs = System.currentTimeMillis() + 900_000L
            tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
            val wd = Runnable {
                if (!tab.activePromptConfirmed && tab.activePromptText == prompt) {
                    tab.awaitingLoadToSend = false
                    tab.pendingPrompt = ""
                    tab.pendingAutoDownload = false
                    tab.activePromptText = ""
                    tab.autoFixDeadlineMs = 0L
                    GeminiBackgroundWorker.clearPromptDedupForRetry(target, prompt)
                    GeminiBackgroundWorker.scheduleOutboxRetry(context.applicationContext, "Mạng yếu / quá thời gian gửi")
                }
            }
            tab.sendWatchdogRunnable = wd
            mainHandler.postDelayed(wd, 45_000L)

            try {
                tab.webView.onResume()
                tab.webView.resumeTimers()
            } catch (_: Exception) {}
            startZipKeepAlive()

            val curNorm = normalizeChatUrl(tab.webView.url)
            val targetNorm = normalizeChatUrl(target)
            if (alreadyOpen && curNorm.isNotEmpty() && targetNorm.isNotEmpty() && (curNorm == targetNorm || curNorm.startsWith(targetNorm))) {
                injectPromptSend(tab, prompt, autoDownloadZip)
            } else {
                tab.pendingPrompt = prompt
                tab.pendingAutoDownload = autoDownloadZip
                tab.awaitingLoadToSend = true
                if (alreadyOpen) {
                    tab.webView.loadUrl(target)
                }
            }
        }
    }

    private fun injectPromptSend(tab: TabState, prompt: String, autoDownloadZip: Boolean) {
        val quoted = JSONObject.quote(prompt)
        val watchFlag = if (autoDownloadZip) "true" else "false"
        val js = listOf(
            "(function(){",
            "const promptText = " + quoted + ";",
            "const autoDl = " + watchFlag + ";",
            "if (!window.__dntDownloadHooked) {",
            "  window.__dntDownloadHooked = true;",
            "  function sendBlobUrl(url, name){",
            "    try {",
            "      fetch(url).then(function(r){ return r.blob(); }).then(function(b){",
            "        var rd = new FileReader();",
            "        rd.onloadend = function(){",
            "          var res = rd.result || '';",
            "          var idx = res.indexOf(',');",
            "          var b64 = idx >= 0 ? res.substring(idx + 1) : res;",
            "          if (window.DntZipBlobBridge && b64) window.DntZipBlobBridge.saveBase64File(name || 'gemini_fix.zip', b64);",
            "        };",
            "        rd.readAsDataURL(b);",
            "      }).catch(function(){});",
            "    } catch (e) {}",
            "  }",
            "  const origAnchorClick = HTMLAnchorElement.prototype.click;",
            "  HTMLAnchorElement.prototype.click = function(){",
            "    try {",
            "      const h = (this.getAttribute('href') || this.href || '').trim();",
            "      const d = (this.getAttribute('download') || '').trim();",
            "      if (h.indexOf('blob:') === 0) { window.__dntZipDownloadStarted = true; sendBlobUrl(h, d || 'gemini_fix.zip'); return; }",
            "      const hl = h.toLowerCase();",
            "      const isFileUrl = (hl.indexOf('http://') === 0 || hl.indexOf('https://') === 0) && (!!d || hl.indexOf('usercontent.google.com') >= 0 || hl.indexOf('googleapis.com') >= 0 || hl.indexOf('download') >= 0 || hl.indexOf('.zip') >= 0 || hl.indexOf('export') >= 0);",
            "      if (isFileUrl) {",
            "        window.__dntZipDownloadStarted = true;",
            "        if (window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) { window.DntZipBlobBridge.saveHttpUrl(h, d); return; }",
            "      }",
            "    } catch (e) {}",
            "    return origAnchorClick.apply(this, arguments);",
            "  };",
            "  const origOpen = window.open;",
            "  window.open = function(u){",
            "    try {",
            "      const s = String(u || '').trim();",
            "      const sl = s.toLowerCase();",
            "      if (sl.indexOf('blob:') === 0) { window.__dntZipDownloadStarted = true; sendBlobUrl(s, 'gemini_fix.zip'); return null; }",
            "      if ((sl.indexOf('http://') === 0 || sl.indexOf('https://') === 0) && sl.indexOf('gemini.google.com/app') < 0) {",
            "        window.__dntZipDownloadStarted = true;",
            "        if (window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) { window.DntZipBlobBridge.saveHttpUrl(s, ''); return null; }",
            "      }",
            "    } catch (e) {}",
            "    return origOpen.apply(this, arguments);",
            "  };",
            "}",
            "function queryAllDeep(root, sel){",
            "  const res = [];",
            "  function walk(node){",
            "    if (!node || !node.querySelectorAll) return;",
            "    try { node.querySelectorAll(sel).forEach(function(n){ res.push(n); }); } catch (e) {}",
            "    try { node.querySelectorAll('*').forEach(function(n){ if (n.shadowRoot) walk(n.shadowRoot); }); } catch (e) {}",
            "  }",
            "  walk(root);",
            "  return res;",
            "}",
            "function isUserPromptArea(el){",
            "  return !!(el && el.closest && el.closest('rich-textarea, form, input-container, user-query, .user-query-container, code, pre'));",
            "}",
            "function collectZipLinks(){",
            "  const out = [];",
            "  const seen = new Set();",
            "  function pushUnique(el){ if (el && !seen.has(el)) { seen.add(el); out.push(el); } }",
            "  queryAllDeep(document, 'span, div, p, small').forEach(function(leaf){",
            "    if (leaf.children && leaf.children.length > 0) return;",
            "    if (isUserPromptArea(leaf)) return;",
            "    const lt = (leaf.textContent || '').trim().toLowerCase();",
            "    const ok = (lt === 'zip' || lt === 'tệp' || lt === 'file' || lt.endsWith('.zip') || /^zip(\\s|[·•\\-]|$)/i.test(lt) || /^tệp(\\s|[·•\\-]|$)/i.test(lt));",
            "    if (!ok) return;",
            "    let card = null;",
            "    let p = leaf.parentElement;",
            "    for (let k = 0; k < 6 && p; k++, p = p.parentElement) {",
            "      const pt = ((p.innerText || p.textContent) || '').trim();",
            "      if (pt.length > 3 && pt.length <= 280) {",
            "        const btns = p.querySelectorAll('button, a[href], [role=\"button\"]');",
            "        if (btns && btns.length > 0) {",
            "          for (let bi = 0; bi < btns.length; bi++) {",
            "            const bl = ((btns[bi].getAttribute('aria-label') || '') + ' ' + (btns[bi].getAttribute('title') || '') + ' ' + (btns[bi].textContent || '')).toLowerCase();",
            "            if (bl.indexOf('tải') >= 0 || bl.indexOf('download') >= 0 || bl.indexOf('save') >= 0) { card = btns[bi]; break; }",
            "          }",
            "          if (!card) card = btns[btns.length - 1];",
            "          break;",
            "        }",
            "        if (p.querySelector('svg, mat-icon')) { card = p; break; }",
            "      }",
            "    }",
            "    if (!card && leaf.closest) card = leaf.closest('button, a[href], [role=\"button\"]');",
            "    if (card) pushUnique(card);",
            "  });",
            "  queryAllDeep(document, 'a[href], button, [role=\"button\"]').forEach(function(el){",
            "    if (isUserPromptArea(el)) return;",
            "    const h = (el.getAttribute('href') || '').toLowerCase();",
            "    const d = (el.getAttribute('download') || '').toLowerCase();",
            "    const it = ((el.innerText || el.textContent) || '').trim();",
            "    const tc = (el.textContent || '').trim();",
            "    const itl = it.toLowerCase();",
            "    const a = (el.getAttribute('aria-label') || '').toLowerCase();",
            "    const ti = (el.getAttribute('title') || '').toLowerCase();",
            "    const combinedLabel = a + ' ' + ti;",
            "    if (h.indexOf('.zip') >= 0 || d.indexOf('.zip') >= 0 || a.indexOf('.zip') >= 0 || ti.indexOf('.zip') >= 0) { pushUnique(el); return; }",
            "    if (it.length > 0 && it.length <= 220 && (itl.indexOf('.zip') >= 0 || /(^|[\\s\\n])zip($|[\\s\\n·•\\-])/i.test(it) || /[0-9a-z_-]zip$/i.test(tc))) { pushUnique(el); return; }",
            "    const isDlBtn = (combinedLabel.indexOf('tải xuống') >= 0 || combinedLabel.indexOf('download') >= 0 || combinedLabel.indexOf('tải tệp') >= 0 || itl === 'download' || itl === 'file_download' || itl === 'sim_card_download');",
            "    if (isDlBtn && combinedLabel.indexOf('hình ảnh') < 0 && combinedLabel.indexOf('image') < 0) { pushUnique(el); return; }",
            "  });",
            "  return out;",
            "}",
            "function cardLabelOf(el){",
            "  function clean(s){ return (s || '').replace(/\\s+/g, ' ').trim(); }",
            "  const direct = clean((el.innerText || el.textContent) || '');",
            "  const aria = clean(el.getAttribute && (el.getAttribute('aria-label') || el.getAttribute('title')) || '');",
            "  if (direct.length >= 6 && direct.length <= 140 && direct.toLowerCase() !== 'zip') return direct;",
            "  if (aria.length >= 6 && aria.length <= 140) return aria;",
            "  let p = el.parentElement;",
            "  for (let k = 0; k < 6 && p; k++, p = p.parentElement) {",
            "    const pt = clean((p.innerText || p.textContent) || '');",
            "    if (pt.length >= 6 && pt.length <= 240 && pt.toLowerCase() !== 'zip') return pt.slice(0, 120);",
            "  }",
            "  return direct || aria || 'ZIP';",
            "}",
            "function keyOf(el){",
            "  const h = (el.getAttribute && el.getAttribute('href') || '').trim();",
            "  if (h) return 'h:' + h;",
            "  const lbl = cardLabelOf(el).toLowerCase().replace(/\\s+/g, ' ').trim();",
            "  if (lbl && lbl !== 'zip') return 't:' + lbl;",
            "  return 'i:' + collectZipLinks().indexOf(el);",
            "}",
            "function pickBestClickTarget(el){",
            "  if (!el || !el.querySelectorAll) return el;",
            "  const btns = el.querySelectorAll('button, a[href], [role=\"button\"]');",
            "  for (let i = 0; i < btns.length; i++) {",
            "    const b = btns[i];",
            "    const lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
            "    if (lbl.indexOf('download') >= 0 || lbl.indexOf('tải') >= 0 || lbl.indexOf('save') >= 0) return b;",
            "  }",
            "  return btns.length > 0 ? btns[0] : el;",
            "}",
            "function dispatchRealClick(target){",
            "  if (!target) return;",
            "  try { target.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch (e) {}",
            "  const opts = { bubbles: true, cancelable: true, composed: true, view: window };",
            "  try { target.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new MouseEvent('mousedown', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new MouseEvent('mouseup', opts)); } catch (e) {}",
            "  try { target.click(); } catch (e) { try { target.dispatchEvent(new MouseEvent('click', opts)); } catch (e2) {} }",
            "}",
            "let attempts = 0;",
            "function findInput(){",
            "  return document.querySelector('rich-textarea .ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('.ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('div[role=\"textbox\"][contenteditable=\"true\"]')",
            "    || document.querySelector('textarea');",
            "}",
            "function isBtnEnabled(b){",
            "  if (!b) return false;",
            "  if (b.disabled) return false;",
            "  if ((b.getAttribute('aria-disabled') || '').toLowerCase() === 'true') return false;",
            "  if (b.classList && (b.classList.contains('disabled') || b.classList.contains('stop'))) return false;",
            "  const lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
            "  if (lbl.indexOf('stop') >= 0 || lbl.indexOf('dừng') >= 0 || lbl.indexOf('microphone') >= 0 || lbl.indexOf('micrô') >= 0) return false;",
            "  return true;",
            "}",
            "function findSendBtn(){",
            "  const sels = ['button.send-button', 'button[data-test-id=\"send-button\"]', 'button[aria-label*=\"Send\"]', 'button[aria-label*=\"Gửi\"]', 'button[mattooltip*=\"Send\"]', 'button[mattooltip*=\"Gửi\"]'];",
            "  for (let s = 0; s < sels.length; s++) {",
            "    const list = (typeof queryAllDeep === 'function') ? queryAllDeep(document, sels[s]) : document.querySelectorAll(sels[s]);",
            "    for (let i = 0; i < list.length; i++) {",
            "      if (isBtnEnabled(list[i])) return list[i];",
            "    }",
            "  }",
            "  return null;",
            "}",
            "function getEditorText(el){",
            "  if (!el) return '';",
            "  return String(el.value !== undefined ? el.value : (el.innerText || el.textContent || '')).split(String.fromCharCode(8203)).join('').replace(/\\s+/g, ' ').trim();",
            "}",
            "function insertIntoEditor(el, txt){",
            "  if (!el) return;",
            "  try { el.focus(); } catch (e) {}",
            "  try {",
            "    document.execCommand('selectAll', false, null);",
            "    document.execCommand('insertText', false, txt);",
            "  } catch (e) {}",
            "  if (getEditorText(el).length < 10) {",
            "    try {",
            "      const dt = new DataTransfer();",
            "      dt.setData('text/plain', txt);",
            "      const pe = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true });",
            "      el.dispatchEvent(pe);",
            "    } catch (e) {}",
            "  }",
            "  if (getEditorText(el).length < 10) {",
            "    if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {",
            "      el.value = txt;",
            "    } else {",
            "      try { el.classList.remove('ql-blank'); } catch (e) {}",
            "      el.innerHTML = '';",
            "      var lines = txt.split(String.fromCharCode(10));",
            "      for (var li = 0; li < lines.length; li++) {",
            "        var p = document.createElement('p');",
            "        if (lines[li].length > 0) p.textContent = lines[li];",
            "        else p.appendChild(document.createElement('br'));",
            "        el.appendChild(p);",
            "      }",
            "    }",
            "  }",
            "  try { el.classList.remove('ql-blank'); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertFromPaste', data: txt })); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertFromPaste', data: txt })); } catch (e) { el.dispatchEvent(new Event('input', { bubbles: true })); }",
            "  try { el.dispatchEvent(new Event('change', { bubbles: true })); } catch (e) {}",
            "  try { el.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true, key: ' ' })); } catch (e) {}",
            "}",
            "function extractPromptAnchor(txt){",
            "  const m = String(txt || '').match(/Run\\s*#\\d+/i);",
            "  if (m) return m[0].toLowerCase();",
            "  const c = String(txt || '').replace(/\\s+/g, ' ').trim().toLowerCase();",
            "  return c.length > 48 ? c.slice(0, 48) : c;",
            "}",
            "function findSentPromptNode(anchor){",
            "  if (!anchor) return null;",
            "  const uq = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "  for (let i = uq.length - 1; i >= 0; i--) {",
            "    const txt = ((uq[i].innerText || uq[i].textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "    if (txt.indexOf(anchor) >= 0) return uq[i];",
            "  }",
            "  const fallback = queryAllDeep(document, 'p, div, span');",
            "  for (let i = fallback.length - 1; i >= 0; i--) {",
            "    const n = fallback[i];",
            "    if (n.closest && n.closest('rich-textarea, form, input-container')) continue;",
            "    const txt = ((n.innerText || n.textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "    if (txt.length >= anchor.length && txt.length <= 2500 && txt.indexOf(anchor) >= 0) return n;",
            "  }",
            "  return null;",
            "}",
            "function isStrictlyAfter(anchorNode, candidate){",
            "  if (!anchorNode || !candidate || anchorNode === candidate) return false;",
            "  if (anchorNode.contains && anchorNode.contains(candidate)) return false;",
            "  try {",
            "    const pos = anchorNode.compareDocumentPosition(candidate);",
            "    return (pos & 4) !== 0 && (pos & 16) === 0;",
            "  } catch (e) { return false; }",
            "}",
            "const promptAnchor = extractPromptAnchor(promptText);",
            "const timer = setInterval(function(){",
            "  attempts++;",
            "  const el = findInput();",
            "  if (el) {",
            "    clearInterval(timer);",
            "    const preExistingPromptNodes = new Set();",
            "    queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]').forEach(function(n){ preExistingPromptNodes.add(n); });",
            "    function isDeliveryConfirmed(){",
            "      const uqNow = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "      for (let i = uqNow.length - 1; i >= 0; i--) {",
            "        if (!preExistingPromptNodes.has(uqNow[i])) return true;",
            "      }",
            "      const curEl = findInput();",
            "      const stopBtn = document.querySelector('button.send-button.stop, button[aria-label*=\"Stop\"], button[aria-label*=\"Dừng\"]');",
            "      if (stopBtn && (!curEl || getEditorText(curEl).length < 5)) return true;",
            "      return false;",
            "    }",
            "    insertIntoEditor(el, promptText);",
            "    var sendRound = 0;",
            "    var waitTicks = 0;",
            "    var clickedOnce = false;",
            "    var sendLoop = setInterval(function(){",
            "      if (isDeliveryConfirmed()) {",
            "        clearInterval(sendLoop);",
            "        try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "        return;",
            "      }",
            "      waitTicks++;",
            "      const curEl = findInput() || el;",
            "      const btn = findSendBtn();",
            "      if (!clickedOnce && btn) {",
            "        const nowClick = Date.now();",
            "        if (window.__dntLastSendClickMs && (nowClick - window.__dntLastSendClickMs) < 10000) return;",
            "        window.__dntLastSendClickMs = nowClick;",
            "        clickedOnce = true;",
            "        waitTicks = 0;",
            "        try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onStepStatus) window.DntZipBlobBridge.onStepStatus('2/3 Đã điền lỗi • Đang bấm Gửi...'); } catch (e) {}",
            "        const popts = { bubbles: true, cancelable: true, composed: true, view: window };",
            "        try { btn.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch (e) {}",
            "        try { btn.dispatchEvent(new PointerEvent('pointerdown', popts)); } catch (e) {}",
            "        try { btn.dispatchEvent(new PointerEvent('pointerup', popts)); } catch (e) {}",
            "        setTimeout(function(){",
            "          const edNow = findInput() || curEl;",
            "          if (isDeliveryConfirmed() || getEditorText(edNow).length < 5) return;",
            "          const bNow = findSendBtn() || btn;",
            "          try { bNow.dispatchEvent(new MouseEvent('mousedown', popts)); } catch (e) {}",
            "          try { bNow.dispatchEvent(new MouseEvent('mouseup', popts)); } catch (e) {}",
            "          try { bNow.click(); } catch (e) {}",
            "        }, 450);",
            "        return;",
            "      }",
            "      if (clickedOnce) {",
            "        if (getEditorText(curEl).length < 5 && waitTicks >= 4) {",
            "          clearInterval(sendLoop);",
            "          try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "          return;",
            "        }",
            "        if (waitTicks >= 18) {",
            "          clearInterval(sendLoop);",
            "          if (isDeliveryConfirmed() || getEditorText(curEl).length < 5) {",
            "            try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "          } else {",
            "            try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('Gemini chưa nhận tin nhắn'); } catch (e) {}",
            "          }",
            "        }",
            "        return;",
            "      }",
            "      if (waitTicks >= 7) {",
            "        sendRound++;",
            "        waitTicks = 0;",
            "        if (sendRound >= 3) {",
            "          clearInterval(sendLoop);",
            "          try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('nút Gửi chưa kích hoạt'); } catch (e) {}",
            "          return;",
            "        }",
            "        insertIntoEditor(curEl, promptText);",
            "      }",
            "    }, 550);",
            "    setTimeout(function(){",
            "      if (autoDl) {",
            "        if (window.__dntErrZipTimer) { clearInterval(window.__dntErrZipTimer); window.__dntErrZipTimer = null; }",
            "        window.__dntZipDownloadStarted = false;",
            "        let dlTicks = 0;",
            "        let lastPollMs = 0;",
            "        let sentNode = null;",
            "        let firstChipTick = -1;",
            "        let dlClickTries = 0;",
            "        let lastDlClickTick = -10;",
            "        window.__dntPollZipOnce = function(){",
            "          const nowMs = Date.now();",
            "          if (nowMs - lastPollMs < 1800) return;",
            "          lastPollMs = nowMs;",
            "          dlTicks++;",
            "          if (window.__dntZipDownloadStarted) {",
            "            clearInterval(window.__dntErrZipTimer);",
            "            window.__dntErrZipTimer = null;",
            "            window.__dntPollZipOnce = null;",
            "            return;",
            "          }",
            "          if (!sentNode || !document.contains(sentNode)) {",
            "            const uqNow = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "            for (let i = uqNow.length - 1; i >= 0; i--) {",
            "              if (!preExistingPromptNodes.has(uqNow[i])) {",
            "                const txt = ((uqNow[i].innerText || uqNow[i].textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "                if (!promptAnchor || txt.indexOf(promptAnchor) >= 0) { sentNode = uqNow[i]; break; }",
            "              }",
            "            }",
            "            if (!sentNode) sentNode = findSentPromptNode(promptAnchor);",
            "          }",
            "          if (sentNode) {",
            "            const nowLinks = collectZipLinks();",
            "            const afterLinks = [];",
            "            for (let i = nowLinks.length - 1; i >= 0; i--) {",
            "              if (isStrictlyAfter(sentNode, nowLinks[i])) afterLinks.push(nowLinks[i]);",
            "            }",
            "            if (afterLinks.length > 0) {",
            "              if (firstChipTick < 0) firstChipTick = dlTicks;",
            "              const isStillGenerating = !!document.querySelector('button.send-button.stop, button[aria-label*=\"Stop\"], button[aria-label*=\"Dừng\"]');",
            "              if (isStillGenerating && (dlTicks - firstChipTick) < 6) return;",
            "              if ((dlTicks - lastDlClickTick) < 3) return;",
            "              const newest = afterLinks[Math.min(dlClickTries, afterLinks.length - 1)];",
            "              dlClickTries++;",
            "              lastDlClickTick = dlTicks;",
            "              try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onStepStatus) window.DntZipBlobBridge.onStepStatus('3/3 Đã thấy tệp ZIP • Đang bấm tải xuống...'); } catch (e) {}",
            "              try {",
            "                const lbl = cardLabelOf(newest);",
            "                const zm = lbl.match(/([A-Za-z0-9._-]+\\.zip)\\b/i);",
            "                if (zm && zm[1] && window.DntZipBlobBridge && window.DntZipBlobBridge.setLastClickedZipName) {",
            "                  window.DntZipBlobBridge.setLastClickedZipName(zm[1]);",
            "                }",
            "                const target = pickBestClickTarget(newest);",
            "                const href = (target.getAttribute && target.getAttribute('href') || '').trim();",
            "                if (href && (href.indexOf('http://') === 0 || href.indexOf('https://') === 0) && window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) {",
            "                  window.__dntZipDownloadStarted = true;",
            "                  window.DntZipBlobBridge.saveHttpUrl(href, '');",
            "                } else {",
            "                  dispatchRealClick(target);",
            "                }",
            "              } catch (e) {}",
            "              if (dlClickTries >= 3) {",
            "                clearInterval(window.__dntErrZipTimer);",
            "                window.__dntErrZipTimer = null;",
            "                window.__dntPollZipOnce = null;",
            "              }",
            "              return;",
            "            }",
            "          }",
            "          if (dlTicks >= 360) {",
            "            clearInterval(window.__dntErrZipTimer);",
            "            window.__dntErrZipTimer = null;",
            "            window.__dntPollZipOnce = null;",
            "          }",
            "        };",
            "        window.__dntErrZipTimer = setInterval(window.__dntPollZipOnce, 2500);",
            "      }",
            "    }, 750);",
            "  } else if (attempts >= 50) { clearInterval(timer); try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('không mở được ô nhập Gemini'); } catch (e) {} }",
            "}, 700);",
            "})();"
        ).joinToString("\n")
        tab.webView.evaluateJavascript(js, null)
        if (autoDownloadZip) {
            tab.autoFixDeadlineMs = System.currentTimeMillis() + 900_000L
            startZipKeepAlive()
        }
    }


    override fun getView(): View = tabContainer

    override fun dispose() {
        stopZipKeepAlive()
        stopContinuousZipWatch()
        if (activeInstance === this) activeInstance = null
        mainHandler.removeCallbacksAndMessages(null)
        for (k in tabs.keys.toList()) {
            destroyTab(k)
        }
    }
}
"""
GEMINI_BACKGROUND_WORKER_KT = r"""package com.dnt.github_push_dnt

import android.annotation.SuppressLint
import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.media.MediaScannerConnection
import android.util.Base64
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.URLUtil
import android.widget.Toast
import java.io.File
import java.io.FileOutputStream
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder
import java.util.concurrent.Executors
import java.util.zip.ZipFile

object GeminiBackgroundWorker {
    private const val CHROME_MOBILE_UA =
        "Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    fun resolveNativeChromeUa(context: Context): String {
        return try {
            val raw = WebSettings.getDefaultUserAgent(context) ?: ""
            val cleaned = raw
                .replace("; wv)", ")")
                .replace(Regex("\\s*Version/\\d+\\.\\d+\\s*"), " ")
                .replace(Regex("\\s{2,}"), " ")
                .trim()
            if (cleaned.contains("Chrome/")) cleaned else CHROME_MOBILE_UA
        } catch (_: Exception) {
            CHROME_MOBILE_UA
        }
    }
    private const val PREFS_NAME = "dnt_gemini_bg_autofix_prefs"
    private const val MAX_ATTEMPTS = 3
    private const val ATTEMPTS_WINDOW_MS = 15 * 60_000L
    private const val TIMEOUT_MS = 900_000L

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    @Volatile
    var isRunning: Boolean = false
        private set

    @Volatile
    private var lastSentSignature: String = ""
    @Volatile
    private var lastSentAtMs: Long = 0L

    private var activeWebView: WebView? = null
    private var timeoutRunnable: Runnable? = null
    private var keepAliveRunnable: Runnable? = null
    private var wakeLock: PowerManager.WakeLock? = null

    @Volatile
    private var pendingFallbackUrl: String = ""
    @Volatile
    private var pendingFallbackPrompt: String = ""
    @Volatile
    private var pendingFallbackAtMs: Long = 0L

    fun savePendingFallback(chatUrl: String, prompt: String) {
        if (chatUrl.isBlank() || prompt.isBlank()) return
        pendingFallbackUrl = chatUrl.trim()
        pendingFallbackPrompt = prompt
        pendingFallbackAtMs = System.currentTimeMillis()
    }

    fun consumePendingFallback(): Pair<String, String>? {
        val u = pendingFallbackUrl
        val pr = pendingFallbackPrompt
        val ts = pendingFallbackAtMs
        if (u.isEmpty() || pr.isEmpty()) return null
        pendingFallbackUrl = ""
        pendingFallbackPrompt = ""
        pendingFallbackAtMs = 0L
        if ((System.currentTimeMillis() - ts) > 30 * 60_000L) return null
        return Pair(u, pr)
    }

    private val recentSentByChatUrl = HashMap<String, Long>()
    private val recentSentRunKeys = HashMap<String, Long>()
    @Volatile
    private var activeChatUrl: String = ""

    private fun normalizeChatUrl(raw: String): String {
        val s = raw.trim().substringBefore('?').substringBefore('#').trimEnd('/').lowercase()
        return s.replace(Regex("://gemini\\.google\\.com/u/\\d+/"), "://gemini.google.com/")
    }

    @Synchronized
    fun shouldAllowPromptSend(chatUrl: String, prompt: String): Boolean {
        val normUrl = normalizeChatUrl(chatUrl)
        if (normUrl.isEmpty()) return false
        val now = System.currentTimeMillis()

        // 1. Dedup across Kotlin & Dart by (chatUrl + Run #N) for 30 minutes
        val runMatch = Regex("Run\\s*#(\\d+)", RegexOption.IGNORE_CASE).find(prompt)
        val runKey = if (runMatch != null) "$normUrl|run_${runMatch.groupValues[1]}" else ""
        if (runKey.isNotEmpty()) {
            val prevRunAt = recentSentRunKeys[runKey]
            if (prevRunAt != null && (now - prevRunAt) < 30 * 60_000L) {
                return false
            }
        }

        // 2. Hard cooldown: max 1 auto-prompt per chatUrl every 90 seconds (blocks Kotlin/Dart race completely)
        val prevChatAt = recentSentByChatUrl[normUrl]
        if (prevChatAt != null && (now - prevChatAt) < 90_000L) {
            return false
        }

        // 3. Also keep legacy signature check
        val sig = "$normUrl|${prompt.trim().hashCode()}"
        if (sig == lastSentSignature && (now - lastSentAtMs) < 90_000L) {
            return false
        }

        recentSentByChatUrl[normUrl] = now
        if (runKey.isNotEmpty()) recentSentRunKeys[runKey] = now
        lastSentSignature = sig
        lastSentAtMs = now
        return true
    }

    @Synchronized
    fun clearPromptDedupForRetry(chatUrl: String, prompt: String) {
        val normUrl = normalizeChatUrl(chatUrl)
        if (normUrl.isNotEmpty()) {
            recentSentByChatUrl.remove(normUrl)
            val runMatch = Regex("Run\\s*#(\\d+)", RegexOption.IGNORE_CASE).find(prompt)
            if (runMatch != null) {
                recentSentRunKeys.remove("$normUrl|run_${runMatch.groupValues[1]}")
            }
            val sig = "$normUrl|${prompt.trim().hashCode()}"
            if (lastSentSignature == sig) {
                lastSentSignature = ""
                lastSentAtMs = 0L
            }
        }
    }

    private const val KEY_ERROR_OUTBOX = "dnt_pending_error_outbox_v1"
    private const val OUTBOX_TTL_MS = 24 * 60 * 60_000L
    private const val OUTBOX_MAX_ITEMS = 10
    private const val SEND_CONFIRM_TIMEOUT_MS = 45_000L

    private val outboxLock = Any()
    private var outboxRetryRunnable: Runnable? = null
    private var sendConfirmRunnable: Runnable? = null
    @Volatile
    private var outboxRetryAttempts: Int = 0
    @Volatile
    private var currentPromptSentConfirmed: Boolean = false
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    private fun outboxItemKey(chatUrl: String, prompt: String): String {
        return "${normalizeChatUrl(chatUrl)}|${prompt.trim().hashCode()}"
    }

    fun isNetworkOnline(context: Context): Boolean {
        return try {
            val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val net = cm.activeNetwork ?: return false
                val caps = cm.getNetworkCapabilities(net) ?: return false
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && (
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
                    )
            } else {
                @Suppress("DEPRECATION")
                cm.activeNetworkInfo?.isConnected == true
            }
        } catch (_: Exception) {
            true
        }
    }

    private fun loadOutboxItemsLocked(context: Context): MutableList<JSONObject> {
        val list = mutableListOf<JSONObject>()
        val now = System.currentTimeMillis()
        try {
            val raw = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_ERROR_OUTBOX, "[]") ?: "[]"
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val u = obj.optString("chatUrl", "").trim()
                val p = obj.optString("prompt", "")
                val createdAt = obj.optLong("createdAt", now)
                if (u.isEmpty() || p.isBlank()) continue
                if ((now - createdAt) > OUTBOX_TTL_MS) continue
                list.add(obj)
            }
        } catch (_: Exception) {}
        return list
    }

    private fun saveOutboxItemsLocked(context: Context, items: List<JSONObject>) {
        try {
            val arr = JSONArray()
            for (item in items.takeLast(OUTBOX_MAX_ITEMS)) {
                arr.put(item)
            }
            context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_ERROR_OUTBOX, arr.toString())
                .apply()
        } catch (_: Exception) {}
    }

    fun hasPendingErrorOutbox(context: Context): Boolean {
        synchronized(outboxLock) {
            return loadOutboxItemsLocked(context).isNotEmpty()
        }
    }

    fun enqueuePendingErrorPrompt(context: Context, chatUrl: String, prompt: String, autoDownloadZip: Boolean) {
        val u = chatUrl.trim()
        if (u.isEmpty() || prompt.isBlank()) return
        val key = outboxItemKey(u, prompt)
        synchronized(outboxLock) {
            val items = loadOutboxItemsLocked(context)
            val exists = items.any { it.optString("key", "") == key }
            if (!exists) {
                val obj = JSONObject()
                obj.put("key", key)
                obj.put("chatUrl", u)
                obj.put("prompt", prompt)
                obj.put("autoDownloadZip", autoDownloadZip)
                obj.put("createdAt", System.currentTimeMillis())
                items.add(obj)
                saveOutboxItemsLocked(context, items)
            }
        }
        ensureNetworkCallback(context.applicationContext)
    }

    fun markPendingErrorPromptSent(context: Context, chatUrl: String, prompt: String) {
        val key = outboxItemKey(chatUrl, prompt)
        val remainingEmpty: Boolean
        synchronized(outboxLock) {
            val items = loadOutboxItemsLocked(context)
            val filtered = items.filterNot { it.optString("key", "") == key }
            saveOutboxItemsLocked(context, filtered)
            remainingEmpty = filtered.isEmpty()
        }
        if (remainingEmpty) {
            outboxRetryAttempts = 0
            outboxRetryRunnable?.let { mainHandler.removeCallbacks(it) }
            outboxRetryRunnable = null
            unregisterNetworkCallback(context.applicationContext)
        } else {
            mainHandler.postDelayed({ processOutbox(context.applicationContext) }, 2500L)
        }
    }

    private fun keepForegroundServiceAliveForOutbox(context: Context) {
        try {
            val appCtx = context.applicationContext
            val intent = Intent(appCtx, BuildMonitorService::class.java).apply {
                action = BuildMonitorService.ACTION_KEEP_ALIVE_GEMINI_BG
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                appCtx.startForegroundService(intent)
            } else {
                appCtx.startService(intent)
            }
        } catch (_: Exception) {}
    }

    private fun ensureNetworkCallback(context: Context) {
        synchronized(outboxLock) {
            if (networkCallback != null) return
            try {
                val appCtx = context.applicationContext
                val cm = appCtx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
                val cb = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        mainHandler.postDelayed({
                            processOutbox(appCtx)
                        }, 1500L)
                    }
                }
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, cb)
                networkCallback = cb
            } catch (_: Exception) {}
        }
    }

    private fun unregisterNetworkCallback(context: Context) {
        synchronized(outboxLock) {
            val cb = networkCallback ?: return
            networkCallback = null
            try {
                val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                cm?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {}
        }
    }

    fun scheduleOutboxRetry(context: Context, reason: String) {
        val appCtx = context.applicationContext
        if (!hasPendingErrorOutbox(appCtx)) return
        ensureNetworkCallback(appCtx)
        keepForegroundServiceAliveForOutbox(appCtx)

        val delayMs = when (outboxRetryAttempts) {
            0 -> 10_000L
            1 -> 15_000L
            2 -> 20_000L
            else -> 30_000L
        }
        outboxRetryAttempts++

        val statusBody = if (!isNetworkOnline(appCtx)) {
            "Đang mất mạng • Tự động gửi ngay khi có mạng (thử lại sau ${delayMs / 1000}s)"
        } else {
            "${reason.ifBlank { "Chưa gửi được lỗi" }} • Tự động thử lại sau ${delayMs / 1000}s (lần $outboxRetryAttempts)"
        }
        try {
            BuildMonitorService.postBuildAlertNotification(
                context = appCtx,
                id = BuildMonitorService.NOTIF_ID_SERVICE,
                title = "Chờ gửi lỗi sang Gemini",
                body = statusBody,
                status = "building",
                openTab = "gemini",
                progress = -1,
                silentUpdate = true
            )
        } catch (_: Exception) {}

        outboxRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            processOutbox(appCtx)
        }
        outboxRetryRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    fun processOutbox(context: Context) {
        val appCtx = context.applicationContext
        val nextItem: JSONObject? = synchronized(outboxLock) {
            val items = loadOutboxItemsLocked(appCtx)
            if (items.isEmpty()) null else items.first()
        }
        if (nextItem == null) {
            unregisterNetworkCallback(appCtx)
            return
        }
        if (isRunning) return
        if (!isNetworkOnline(appCtx)) {
            scheduleOutboxRetry(appCtx, "Đang mất mạng")
            return
        }

        val chatUrl = nextItem.optString("chatUrl", "").trim()
        val prompt = nextItem.optString("prompt", "")
        val autoDl = nextItem.optBoolean("autoDownloadZip", true)
        if (chatUrl.isEmpty() || prompt.isBlank()) return

        clearPromptDedupForRetry(chatUrl, prompt)
        mainHandler.post {
            val fgView = if (MainActivity.isAppInForeground) GeminiPlatformView.activeInstance else null
            if (fgView != null) {
                fgView.sendErrorPrompt(chatUrl, prompt, autoDl, fromOutboxRetry = true)
            } else {
                sendPromptHeadless(
                    context = appCtx,
                    chatUrl = chatUrl,
                    prompt = prompt,
                    autoDownloadZip = autoDl,
                    fromOutboxRetry = true
                )
            }
        }
    }

    private val recentDownloadsLock = Any()
    private val recentDownloadTimestamps = HashMap<String, Long>()
    private val downloadExecutor = Executors.newCachedThreadPool()
    @Volatile
    private var lastClickedZipName: String = ""
    @Volatile
    private var lastClickedZipAtMs: Long = 0L

    fun recordClickedZipHint(rawName: String?) {
        val clean = sanitizeFileName(rawName)
        if (clean.isNotEmpty() && !isGenericDownloadName(clean)) {
            lastClickedZipName = if (clean.lowercase().endsWith(".zip")) clean else "$clean.zip"
            lastClickedZipAtMs = System.currentTimeMillis()
        }
    }

    private fun consumeRecentClickedZipHint(): String? {
        val now = System.currentTimeMillis()
        val hint = lastClickedZipName
        if (hint.isNotEmpty() && (now - lastClickedZipAtMs) <= 25_000L) {
            return hint
        }
        return null
    }

    private fun inferZipFileNameFromContent(zipFile: File): String? {
        return try {
            ZipFile(zipFile).use { zf ->
                val roots = HashSet<String>()
                var version: String? = null
                val entries = zf.entries()
                var count = 0
                while (entries.hasMoreElements() && count < 400) {
                    count++
                    val e = entries.nextElement()
                    val name = e.name.replace('\\', '/').trimStart('/')
                    if (name.isEmpty() || name.startsWith("__MACOSX/")) continue
                    val slash = name.indexOf('/')
                    if (slash > 0) roots.add(name.substring(0, slash))
                    if (!e.isDirectory && (name == "pubspec.yaml" || name.endsWith("/pubspec.yaml")) && version == null) {
                        val txt = zf.getInputStream(e).bufferedReader().use { it.readText() }
                        for (line in txt.lineSequence()) {
                            val trimmed = line.trim()
                            if (trimmed.startsWith("version:")) {
                                val verPart = trimmed.substringAfter("version:").trim().substringBefore('+').trim()
                                if (verPart.isNotEmpty() && verPart[0].isDigit()) {
                                    version = verPart
                                }
                                break
                            }
                        }
                    }
                }
                val root = if (roots.size == 1) sanitizeFileName(roots.first()) else ""
                if (root.isNotEmpty()) {
                    if (!version.isNullOrEmpty()) "$root-v$version.zip" else "$root.zip"
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun shouldStartDownload(url: String): Boolean {
        val key = url.trim()
        val now = System.currentTimeMillis()
        synchronized(recentDownloadsLock) {
            val prev = recentDownloadTimestamps[key]
            if (prev != null && (now - prev) < 6_000L) return false
            recentDownloadTimestamps[key] = now
            if (recentDownloadTimestamps.size > 40) {
                recentDownloadTimestamps.entries.removeIf { (now - it.value) > 30_000L }
            }
            return true
        }
    }

    private fun sanitizeFileName(raw: String?): String {
        if (raw.isNullOrBlank()) return ""
        return raw.trim()
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[/\\\\:*?\"<>|\\r\\n]"), "_")
            .trim('.')
            .trim()
    }

    private fun isGenericDownloadName(name: String): Boolean {
        val lower = name.lowercase()
        return lower.isEmpty() ||
            lower == "download" ||
            lower == "download.zip" ||
            lower == "download.bin" ||
            lower == "file" ||
            lower == "file.zip"
    }

    private fun extractFileNameFromDisposition(disposition: String?): String? {
        if (disposition.isNullOrBlank()) return null
        val starIdx = disposition.indexOf("filename*=", ignoreCase = true)
        if (starIdx >= 0) {
            var part = disposition.substring(starIdx + 10).substringBefore(';').trim().trim('"', '\'')
            val qq = part.indexOf("''")
            if (qq >= 0) part = part.substring(qq + 2)
            val decoded = try { URLDecoder.decode(part, "UTF-8") } catch (_: Exception) { part }
            val clean = sanitizeFileName(decoded)
            if (clean.isNotEmpty()) return clean
        }
        val fnIdx = disposition.indexOf("filename=", ignoreCase = true)
        if (fnIdx >= 0) {
            val part = disposition.substring(fnIdx + 9).substringBefore(';').trim().trim('"', '\'')
            val clean = sanitizeFileName(part)
            if (clean.isNotEmpty()) return clean
        }
        return null
    }

    private fun downloadHttpDirectly(
        context: Context,
        url: String,
        userAgent: String?,
        initialDisposition: String?,
        initialMime: String?,
        suggestedName: String?,
        onSaved: (() -> Unit)? = null
    ) {
        val trimmed = url.trim()
        if (!trimmed.startsWith("http://", ignoreCase = true) &&
            !trimmed.startsWith("https://", ignoreCase = true)) {
            return
        }
        if (!shouldStartDownload(trimmed)) return



        downloadExecutor.execute {
            var conn: HttpURLConnection? = null
            var partFile: File? = null
            try {
                var currentUrl = trimmed
                var responseCode = -1
                for (hop in 0 until 10) {
                    try { conn?.disconnect() } catch (_: Exception) {}
                    val c = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                        instanceFollowRedirects = false
                        requestMethod = "GET"
                        connectTimeout = 20_000
                        readTimeout = 60_000
                        setRequestProperty("User-Agent", userAgent ?: resolveNativeChromeUa(context))
                        setRequestProperty("Accept", "*/*")
                        setRequestProperty("Referer", "https://gemini.google.com/")
                        val cookies = try { CookieManager.getInstance().getCookie(currentUrl) } catch (_: Exception) { null }
                        if (!cookies.isNullOrEmpty()) {
                            setRequestProperty("Cookie", cookies)
                        }
                    }
                    conn = c
                    responseCode = c.responseCode
                    if (responseCode in listOf(301, 302, 303, 307, 308)) {
                        val loc = c.getHeaderField("Location")?.trim()
                        if (loc.isNullOrEmpty()) break
                        currentUrl = URL(URL(currentUrl), loc).toString()
                        continue
                    }
                    break
                }

                val activeConn = conn ?: return@execute
                if (responseCode !in 200..299) {
                    mainHandler.post {
                        Toast.makeText(context, "Tải tệp thất bại (HTTP $responseCode)", Toast.LENGTH_LONG).show()
                    }
                    return@execute
                }

                val respMime = (activeConn.contentType ?: initialMime ?: "").lowercase()
                val respDisp = activeConn.getHeaderField("Content-Disposition")
                if (respMime.contains("text/html") && respDisp.isNullOrBlank()) {
                    mainHandler.post {
                        Toast.makeText(context, "Không tải được tệp (Gemini trả về trang HTML, hãy thử tải lại)", Toast.LENGTH_LONG).show()
                    }
                    return@execute
                }

                val dispName = extractFileNameFromDisposition(respDisp)
                    ?: extractFileNameFromDisposition(initialDisposition)
                val cleanSuggested = sanitizeFileName(suggestedName)
                val clickedHint = consumeRecentClickedZipHint()
                val guessed = sanitizeFileName(URLUtil.guessFileName(currentUrl, respDisp ?: initialDisposition, respMime))

                var finalName = when {
                    !dispName.isNullOrEmpty() && !isGenericDownloadName(dispName) -> dispName
                    !clickedHint.isNullOrEmpty() -> clickedHint
                    cleanSuggested.isNotEmpty() && !isGenericDownloadName(cleanSuggested) -> cleanSuggested
                    guessed.isNotEmpty() && !isGenericDownloadName(guessed) -> guessed
                    else -> "gemini_file_${System.currentTimeMillis()}.zip"
                }
                if (respMime.contains("zip") && !finalName.lowercase().endsWith(".zip")) {
                    finalName = "$finalName.zip"
                }

                val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                if (!dlDir.exists()) dlDir.mkdirs()
                val tmp = File(dlDir, ".dnt_dl_${System.currentTimeMillis()}.part")
                partFile = tmp

                var totalBytes = 0L
                activeConn.inputStream.use { input ->
                    FileOutputStream(tmp).use { output ->
                        val buf = ByteArray(32 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            output.write(buf, 0, n)
                            totalBytes += n
                        }
                        output.flush()
                    }
                }

                if (totalBytes <= 0L) {
                    try { tmp.delete() } catch (_: Exception) {}
                    notifyZipDownloadResult(context, finalName, 0L, false, "Tệp tải về rỗng (0 B)")
                    mainHandler.post {
                        Toast.makeText(context, "Tệp tải về rỗng (0 B)", Toast.LENGTH_LONG).show()
                    }
                    return@execute
                }

                if (finalName.lowercase().endsWith(".zip") && !hasZipMagicHeader(tmp)) {
                    try { tmp.delete() } catch (_: Exception) {}
                    notifyZipDownloadResult(context, finalName, totalBytes, false, "Tệp tải về không phải ZIP hợp lệ (có thể hết phiên đăng nhập Gemini)")
                    mainHandler.post {
                        Toast.makeText(context, "Lỗi tải ZIP: tệp không hợp lệ", Toast.LENGTH_LONG).show()
                    }
                    return@execute
                }

                // Layer 3 fallback: if header + UI hint still gave a generic name, peek inside ZIP (root folder + pubspec.yaml)
                if (isGenericDownloadName(finalName) ||
                    finalName.startsWith("gemini_file_", ignoreCase = true) ||
                    finalName.startsWith("gemini_fix_", ignoreCase = true)) {
                    val inferred = inferZipFileNameFromContent(tmp)
                    if (!inferred.isNullOrEmpty()) {
                        finalName = inferred
                    }
                }

                val outFile = File(dlDir, finalName)
                if (outFile.exists()) {
                    try { outFile.delete() } catch (_: Exception) {}
                }
                if (!tmp.renameTo(outFile)) {
                    tmp.copyTo(outFile, overwrite = true)
                    try { tmp.delete() } catch (_: Exception) {}
                }
                partFile = null

                MediaScannerConnection.scanFile(context, arrayOf(outFile.absolutePath), null, null)
                MainActivity.notifyGeminiZipSaved()
                notifyZipDownloadResult(context, finalName, totalBytes, true, null)
                onSaved?.invoke()
            } catch (e: Exception) {
                try { partFile?.delete() } catch (_: Exception) {}
                val errMsg = e.message ?: "không xác định"
                notifyZipDownloadResult(context, "ZIP", 0L, false, errMsg)
                mainHandler.post {
                    Toast.makeText(context, "Lỗi tải tệp: $errMsg", Toast.LENGTH_LONG).show()
                }
            } finally {
                try { conn?.disconnect() } catch (_: Exception) {}
            }
        }
    }

    fun handleBlobOrHttpDownload(
        context: Context,
        webView: WebView,
        url: String,
        userAgent: String?,
        contentDisposition: String?,
        mimeType: String?,
        onBlobSaved: (() -> Unit)? = null
    ) {
        val rawName = extractFileNameFromDisposition(contentDisposition)
            ?: sanitizeFileName(URLUtil.guessFileName(url, contentDisposition, mimeType))
                .ifEmpty { "gemini_fix_${System.currentTimeMillis()}.zip" }
        val fileName = if ((mimeType ?: "").contains("zip", ignoreCase = true) && !rawName.lowercase().endsWith(".zip")) {
            "$rawName.zip"
        } else {
            rawName
        }
        if (url.startsWith("blob:", ignoreCase = true)) {
            val js = listOf(
                "(function(){",
                "fetch(" + JSONObject.quote(url) + ").then(function(r){ return r.blob(); }).then(function(b){",
                "  var rd = new FileReader();",
                "  rd.onloadend = function(){",
                "    var res = rd.result || '';",
                "    var idx = res.indexOf(',');",
                "    var b64 = idx >= 0 ? res.substring(idx + 1) : res;",
                "    if (window.DntZipBlobBridge && b64) window.DntZipBlobBridge.saveBase64File(" + JSONObject.quote(fileName) + ", b64);",
                "  };",
                "  rd.readAsDataURL(b);",
                "}).catch(function(){});",
                "})();"
            ).joinToString("\n")
            webView.evaluateJavascript(js, null)
            return
        }
        downloadHttpDirectly(
            context = context,
            url = url,
            userAgent = userAgent,
            initialDisposition = contentDisposition,
            initialMime = mimeType,
            suggestedName = fileName,
            onSaved = onBlobSaved
        )
    }

    private const val NOTIF_ID_ZIP_DOWNLOAD = 88886
    private const val KEY_DOWNLOADED_ZIPS = "dnt_gemini_downloaded_zips_v2"
    private const val KEY_TAB_CHECKPOINTS = "dnt_gemini_tab_checkpoints_v3"
    private val downloadedZipsLock = Any()

    fun recordDownloadedZip(context: Context, fileName: String, key: String = "") {
        val f = sanitizeFileName(fileName).trim().lowercase(java.util.Locale.ROOT)
        // Only record real .zip filenames (never generic button labels like "t:tải xuống" or "i:0")
        val validF = if (f.endsWith(".zip") && f != "gemini_fix.zip") f else ""
        val k = key.trim().lowercase(java.util.Locale.ROOT)
        val validK = if (k.startsWith("z:") && k.endsWith(".zip")) k else ""
        if (validF.isEmpty() && validK.isEmpty()) return
        synchronized(downloadedZipsLock) {
            try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val arr = JSONArray(prefs.getString(KEY_DOWNLOADED_ZIPS, "[]") ?: "[]")
                val list = mutableListOf<String>()
                for (i in 0 until arr.length()) {
                    val v = arr.optString(i, "").trim().lowercase(java.util.Locale.ROOT)
                    if (v.isNotEmpty() && v !in list) list.add(v)
                }
                if (validF.isNotEmpty() && validF !in list) list.add(validF)
                if (validK.isNotEmpty() && validK !in list) list.add(validK)
                val out = JSONArray()
                for (v in list.takeLast(120)) out.put(v)
                prefs.edit().putString(KEY_DOWNLOADED_ZIPS, out.toString()).apply()
            } catch (_: Exception) {}
        }
    }

    fun isZipAlreadyDownloaded(context: Context, fileName: String, key: String = ""): Boolean {
        val cleanName = sanitizeFileName(fileName)
        if (cleanName.isNotEmpty() && cleanName.lowercase(java.util.Locale.ROOT).endsWith(".zip")) {
            try {
                val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val existing = File(dlDir, cleanName)
                if (existing.exists() && existing.length() > 100L) return true
            } catch (_: Exception) {}
        }
        val f = cleanName.lowercase(java.util.Locale.ROOT)
        val k = key.trim().lowercase(java.util.Locale.ROOT)
        synchronized(downloadedZipsLock) {
            try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val arr = JSONArray(prefs.getString(KEY_DOWNLOADED_ZIPS, "[]") ?: "[]")
                for (i in 0 until arr.length()) {
                    val v = arr.optString(i, "").trim().lowercase(java.util.Locale.ROOT)
                    if (v.isNotEmpty() && (v == f || (k.isNotEmpty() && v == k))) return true
                }
            } catch (_: Exception) {}
        }
        return false
    }

    fun getTabCheckpoint(context: Context, chatUrl: String): String {
        val norm = GeminiPlatformView.normalizeChatUrl(chatUrl)
        if (norm.isEmpty()) return ""
        synchronized(downloadedZipsLock) {
            return try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val obj = JSONObject(prefs.getString(KEY_TAB_CHECKPOINTS, "{}") ?: "{}")
                obj.optString(norm, "").trim()
            } catch (_: Exception) {
                ""
            }
        }
    }

    fun setTabCheckpoint(context: Context, chatUrl: String, marker: String) {
        val norm = GeminiPlatformView.normalizeChatUrl(chatUrl)
        val m = marker.trim()
        if (norm.isEmpty() || m.isEmpty()) return
        synchronized(downloadedZipsLock) {
            try {
                val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                val obj = JSONObject(prefs.getString(KEY_TAB_CHECKPOINTS, "{}") ?: "{}")
                obj.put(norm, m)
                prefs.edit().putString(KEY_TAB_CHECKPOINTS, obj.toString()).apply()
            } catch (_: Exception) {}
        }
    }

    private fun parseSemverParts(raw: String): List<Int> {
        val m = Regex("(\\d+(?:\\.\\d+)+)").find(raw) ?: return emptyList()
        return m.groupValues[1].split('.').map { it.toIntOrNull() ?: 0 }
    }

    private fun compareSemver(a: String, b: String): Int {
        val pa = parseSemverParts(a)
        val pb = parseSemverParts(b)
        val len = maxOf(pa.size, pb.size)
        for (i in 0 until len) {
            val va = if (i < pa.size) pa[i] else 0
            val vb = if (i < pb.size) pb[i] else 0
            if (va != vb) return va.compareTo(vb)
        }
        return 0
    }

    fun shouldDownloadZipForUrl(context: Context, chatUrl: String, zipName: String): Boolean {
        val cleanName = sanitizeFileName(zipName)
        if (cleanName.isNotEmpty() && cleanName.lowercase(java.util.Locale.ROOT).endsWith(".zip")) {
            try {
                val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val existing = File(dlDir, cleanName)
                if (existing.exists() && existing.length() > 100L) return false
            } catch (_: Exception) {}
        }
        val norm = GeminiPlatformView.normalizeChatUrl(chatUrl)
        val currentVer = GeminiPlatformView.projectVersionsByUrl[norm] ?: ""
        val zipParts = parseSemverParts(zipName)
        val curParts = parseSemverParts(currentVer)
        if (zipParts.isNotEmpty() && curParts.isNotEmpty()) {
            return compareSemver(zipName, currentVer) > 0
        }
        return !isZipAlreadyDownloaded(context, zipName, "")
    }

    private fun formatZipSize(bytes: Long): String {
        return if (bytes >= 1024L * 1024L) {
            String.format(java.util.Locale.US, "%.2f MB", bytes / (1024.0 * 1024.0))
        } else {
            String.format(java.util.Locale.US, "%.0f KB", bytes / 1024.0)
        }
    }

    private fun hasZipMagicHeader(file: File): Boolean {
        return try {
            if (!file.exists() || file.length() < 4L) return false
            val head = ByteArray(4)
            file.inputStream().use { inp ->
                if (inp.read(head) < 4) return false
            }
            head[0] == 0x50.toByte() && head[1] == 0x4B.toByte() &&
                (head[2] == 0x03.toByte() || head[2] == 0x05.toByte() || head[2] == 0x07.toByte())
        } catch (_: Exception) {
            false
        }
    }

    private fun notifyZipDownloadResult(
        context: Context,
        fileName: String,
        totalBytes: Long,
        success: Boolean,
        errorMsg: String?
    ) {
        try {
            if (success) {
                recordDownloadedZip(context, fileName, "")
                try {
                    val mgr = context.getSystemService(Context.NOTIFICATION_SERVICE) as? android.app.NotificationManager
                    mgr?.cancel(NOTIF_ID_ZIP_DOWNLOAD)
                } catch (_: Exception) {}
            } else {
                BuildMonitorService.postBuildAlertNotification(
                    context = context,
                    id = NOTIF_ID_ZIP_DOWNLOAD,
                    title = "Lỗi tải file ZIP từ Gemini",
                    body = errorMsg ?: "Không thể tải $fileName",
                    status = "failure",
                    openTab = "gemini",
                    progress = -1,
                    silentUpdate = false
                )
            }
        } catch (_: Exception) {}
    }

    class DntZipBlobBridge(
        private val context: Context,
        private val onSaved: (() -> Unit)? = null,
        private val onFailed: ((String) -> Unit)? = null,
        private val onSent: (() -> Unit)? = null
    ) {

        @JavascriptInterface
        fun saveBase64File(fileName: String, base64Data: String) {
            var tmp: File? = null
            try {
                val clickedHint = consumeRecentClickedZipHint()
                val safeName = sanitizeFileName(fileName)
                var finalName = when {
                    !clickedHint.isNullOrEmpty() -> clickedHint
                    safeName.isNotEmpty() && !isGenericDownloadName(safeName) -> safeName
                    else -> "gemini_fix_${System.currentTimeMillis()}.zip"
                }
                if (!finalName.lowercase().endsWith(".zip")) finalName = "$finalName.zip"
                val dlDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                if (!dlDir.exists()) dlDir.mkdirs()
                val bytes = Base64.decode(base64Data, Base64.DEFAULT)
                if (bytes.size < 4) {
                    notifyZipDownloadResult(context, finalName, 0L, false, "Tệp ZIP rỗng")
                    return
                }
                val part = File(dlDir, ".dnt_dl_${System.currentTimeMillis()}.part")
                tmp = part
                part.writeBytes(bytes)
                if (!hasZipMagicHeader(part)) {
                    try { part.delete() } catch (_: Exception) {}
                    notifyZipDownloadResult(context, finalName, bytes.size.toLong(), false, "Tệp tải về không phải ZIP hợp lệ")
                    return
                }
                if (isGenericDownloadName(finalName) || finalName.startsWith("gemini_fix_", ignoreCase = true)) {
                    val inferred = inferZipFileNameFromContent(part)
                    if (!inferred.isNullOrEmpty()) finalName = inferred
                }
                val outFile = File(dlDir, finalName)
                if (outFile.exists()) {
                    try { outFile.delete() } catch (_: Exception) {}
                }
                if (!part.renameTo(outFile)) {
                    part.copyTo(outFile, overwrite = true)
                    try { part.delete() } catch (_: Exception) {}
                }
                tmp = null
                MediaScannerConnection.scanFile(context, arrayOf(outFile.absolutePath), null, null)
                MainActivity.notifyGeminiZipSaved()
                notifyZipDownloadResult(context, finalName, bytes.size.toLong(), true, null)
                onSaved?.invoke()
            } catch (e: Exception) {
                try { tmp?.delete() } catch (_: Exception) {}
                notifyZipDownloadResult(context, fileName, 0L, false, e.message ?: "Lỗi lưu tệp ZIP")
            }
        }

        @JavascriptInterface
        fun setLastClickedZipName(name: String) {
            try {
                recordClickedZipHint(name)
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun isZipAlreadyDownloaded(fileName: String, key: String): Boolean {
            return try {
                GeminiBackgroundWorker.isZipAlreadyDownloaded(context, fileName, key)
            } catch (_: Exception) {
                true
            }
        }

        @JavascriptInterface
        fun markZipDownloaded(fileName: String, key: String) {
            try {
                GeminiBackgroundWorker.recordDownloadedZip(context, fileName, key)
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun getTabCheckpoint(chatUrl: String): String {
            return try {
                GeminiBackgroundWorker.getTabCheckpoint(context, chatUrl)
            } catch (_: Exception) {
                ""
            }
        }

        @JavascriptInterface
        fun setTabCheckpoint(chatUrl: String, marker: String) {
            try {
                GeminiBackgroundWorker.setTabCheckpoint(context, chatUrl, marker)
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun shouldDownloadZipForUrl(chatUrl: String, zipName: String): Boolean {
            return try {
                GeminiBackgroundWorker.shouldDownloadZipForUrl(context, chatUrl, zipName)
            } catch (_: Exception) {
                false
            }
        }

        @JavascriptInterface
        fun getProjectVersionForUrl(chatUrl: String): String {
            return try {
                val norm = GeminiPlatformView.normalizeChatUrl(chatUrl)
                GeminiPlatformView.projectVersionsByUrl[norm] ?: ""
            } catch (_: Exception) {
                ""
            }
        }

        @JavascriptInterface
        fun onStepStatus(stepText: String) {
            try {
                if (stepText.isBlank()) return
                if (stepText.startsWith("Tự động tải")) return
                BuildMonitorService.postBuildAlertNotification(
                    context = context,
                    id = BuildMonitorService.NOTIF_ID_SERVICE,
                    title = "Gemini đang tự sửa lỗi nền",
                    body = stepText,
                    status = "building",
                    openTab = "gemini",
                    progress = -1,
                    silentUpdate = true
                )
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun onPromptSent() {
            try { onSent?.invoke() } catch (_: Exception) {}
            try {
                BuildMonitorService.postBuildAlertNotification(
                    context = context,
                    id = BuildMonitorService.NOTIF_ID_SERVICE,
                    title = "Gemini đang tự sửa lỗi nền",
                    body = "3/3 Đã gửi lỗi thành công • Đang chờ tạo & tải tệp ZIP...",
                    status = "building",
                    openTab = "gemini",
                    progress = -1,
                    silentUpdate = true
                )
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun onPromptFailed(reason: String) {
            try {
                onFailed?.invoke(reason)
            } catch (_: Exception) {}
        }

        @JavascriptInterface
        fun saveHttpUrl(url: String, suggestedName: String) {
            try {
                val u = url.trim()
                if (u.isEmpty() || u.startsWith("javascript:", ignoreCase = true)) return
                downloadHttpDirectly(
                    context = context,
                    url = u,
                    userAgent = resolveNativeChromeUa(context),
                    initialDisposition = null,
                    initialMime = null,
                    suggestedName = suggestedName,
                    onSaved = onSaved
                )
            } catch (_: Exception) {
            }
        }

    }

    fun resetAttempts(context: Context, repoFullName: String) {
        try {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .remove("attempts_$repoFullName")
                .remove("attempts_ts_$repoFullName")
                .apply()
        } catch (_: Exception) {}
    }

    private fun getAttempts(context: Context, repoFullName: String): Int {
        return try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val ts = prefs.getLong("attempts_ts_$repoFullName", 0L)
            if (ts <= 0L || (System.currentTimeMillis() - ts) > ATTEMPTS_WINDOW_MS) {
                prefs.edit()
                    .remove("attempts_$repoFullName")
                    .remove("attempts_ts_$repoFullName")
                    .apply()
                0
            } else {
                prefs.getInt("attempts_$repoFullName", 0)
            }
        } catch (_: Exception) { 0 }
    }

    private fun markAttempt(context: Context, repoFullName: String, runId: Long) {
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val cur = getAttempts(context, repoFullName)
            prefs.edit()
                .putInt("attempts_$repoFullName", cur + 1)
                .putLong("attempts_ts_$repoFullName", System.currentTimeMillis())
                .putBoolean("sent_run_$runId", true)
                .apply()
        } catch (_: Exception) {}
    }

    private fun alreadySentRun(context: Context, runId: Long): Boolean {
        return try {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean("sent_run_$runId", false)
        } catch (_: Exception) { false }
    }

    fun triggerAutoFixFromService(
        context: Context,
        token: String,
        runObj: JSONObject,
        onAllDone: (() -> Unit)? = null
    ): Boolean {
        val repoFullName = runObj.optString("repoFullName", "").trim()
        val runId = runObj.optLong("runId", 0L)
        val runNumber = runObj.optInt("runNumber", 0)
        val chatUrl = runObj.optString("geminiChatUrl", "").trim()
        val commitMessage = runObj.optString("commitMessage", "").trim()
        val headBranch = runObj.optString("headBranch", "main").trim().ifEmpty { "main" }
        val headSha = runObj.optString("headSha", "").trim()

        if (repoFullName.isEmpty() || runId <= 0L || chatUrl.isEmpty() || token.isEmpty()) return false
        if (alreadySentRun(context, runId)) return false
        if (getAttempts(context, repoFullName) >= MAX_ATTEMPTS) return false

        markAttempt(context, repoFullName, runId)
        isRunning = true

        ioExecutor.execute {
            try {
                val prompt = buildFailedRunPrompt(
                    token = token,
                    repoFullName = repoFullName,
                    runId = runId,
                    runNumber = runNumber,
                    headBranch = headBranch,
                    headSha = headSha,
                    commitMessage = commitMessage
                )
                sendPromptHeadless(
                    context = context,
                    chatUrl = chatUrl,
                    prompt = prompt,
                    autoDownloadZip = true,
                    onFinished = onAllDone
                )
            } catch (_: Exception) {
                isRunning = false
                activeChatUrl = ""
                try { onAllDone?.invoke() } catch (_: Exception) {}
            }
        }
        return true
    }

    @SuppressLint("SetJavaScriptEnabled")
    fun sendPromptHeadless(
        context: Context,
        chatUrl: String,
        prompt: String,
        autoDownloadZip: Boolean,
        onFinished: (() -> Unit)? = null,
        fromOutboxRetry: Boolean = false
    ) {
        val appCtx = context.applicationContext
        val normTarget = normalizeChatUrl(chatUrl)
        if (chatUrl.isBlank() || prompt.isBlank()) {
            if (activeChatUrl.isEmpty()) isRunning = false
            onFinished?.invoke()
            return
        }
        enqueuePendingErrorPrompt(appCtx, chatUrl, prompt, autoDownloadZip)
        if (!isNetworkOnline(appCtx)) {
            if (activeChatUrl.isEmpty()) isRunning = false
            clearPromptDedupForRetry(chatUrl, prompt)
            scheduleOutboxRetry(appCtx, "Đang mất mạng")
            return
        }
        if (isRunning && activeChatUrl == normTarget) {
            return
        }
        if (!fromOutboxRetry && !shouldAllowPromptSend(chatUrl, prompt)) {
            if (activeChatUrl.isEmpty()) isRunning = false
            if (!isRunning) onFinished?.invoke()
            return
        }
        isRunning = true
        activeChatUrl = normTarget
        currentPromptSentConfirmed = false
        mainHandler.post {
            cleanupWebView()
            var injected = false
            try {
                val pm = context.applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                val wl = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "GitHubPushDNT:GeminiBgFix")
                wl?.setReferenceCounted(false)
                wl?.acquire(TIMEOUT_MS + 15_000L)
                wakeLock = wl
            } catch (_: Exception) {}

            val wv = WebView(context.applicationContext)
            wv.measure(
                android.view.View.MeasureSpec.makeMeasureSpec(1080, android.view.View.MeasureSpec.EXACTLY),
                android.view.View.MeasureSpec.makeMeasureSpec(1920, android.view.View.MeasureSpec.EXACTLY)
            )
            wv.layout(0, 0, 1080, 1920)
            try {
                wv.onResume()
                wv.resumeTimers()
            } catch (_: Exception) {}
            activeWebView = wv
            wv.addJavascriptInterface(
                DntZipBlobBridge(
                    context = appCtx,
                    onSaved = {
                        mainHandler.postDelayed({ finishAndCleanup(onFinished) }, 1500L)
                    },
                    onSent = {
                        currentPromptSentConfirmed = true
                        sendConfirmRunnable?.let { mainHandler.removeCallbacks(it) }
                        sendConfirmRunnable = null
                        outboxRetryAttempts = 0
                        markPendingErrorPromptSent(appCtx, chatUrl, prompt)
                    },
                    onFailed = { reason ->
                        clearPromptDedupForRetry(chatUrl, prompt)
                        mainHandler.post {
                            finishAndCleanup(onFinished)
                            scheduleOutboxRetry(appCtx, reason.ifBlank { "Chưa gửi được lỗi sang Gemini" })
                        }
                    }
                ),
                "DntZipBlobBridge"
            )

            val settings = wv.settings
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.databaseEnabled = true
            settings.allowFileAccess = true
            settings.loadWithOverviewMode = true
            settings.useWideViewPort = true
            settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            settings.userAgentString = resolveNativeChromeUa(appCtx)

            val cookieMgr = CookieManager.getInstance()
            cookieMgr.setAcceptCookie(true)
            cookieMgr.setAcceptThirdPartyCookies(wv, true)

            wv.webChromeClient = WebChromeClient()
            wv.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
                    return false
                }

                override fun onPageFinished(view: WebView?, url: String?) {
                    super.onPageFinished(view, url)
                    try {
                        wv.onResume()
                        wv.resumeTimers()
                        CookieManager.getInstance().flush()
                    } catch (_: Exception) {}
                    val u = (url ?: "").lowercase()
                    if (!injected && u.contains("accounts.google.com")) {
                        injected = true
                        savePendingFallback(chatUrl, prompt)
                        BuildMonitorService.postBuildAlertNotification(
                            context = context.applicationContext,
                            id = 9899,
                            title = "Chưa tự gửi được lỗi sang Gemini",
                            body = "Phiên đăng nhập Gemini hết hạn • Chạm để đăng nhập lại",
                            status = "error",
                            openTab = "gemini",
                            progress = -1,
                            silentUpdate = false
                        )
                        mainHandler.post { finishAndCleanup(onFinished) }
                    } else if (!injected && u.contains("gemini.google.com")) {
                        injected = true
                        injectPromptAndWatchZip(wv, prompt, autoDownloadZip)
                    }
                }

                override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
                    super.onReceivedError(view, request, error)
                    if (request?.isForMainFrame == true && !currentPromptSentConfirmed) {
                        clearPromptDedupForRetry(chatUrl, prompt)
                        mainHandler.post {
                            finishAndCleanup(onFinished)
                            scheduleOutboxRetry(appCtx, "Mất mạng khi tải Gemini")
                        }
                    }
                }
            }

            wv.setDownloadListener { url, userAgent, contentDisposition, mimeType, _ ->
                try {
                    wv.evaluateJavascript("window.__dntZipDownloadStarted = true;", null)
                    handleBlobOrHttpDownload(
                        context = context.applicationContext,
                        webView = wv,
                        url = url,
                        userAgent = userAgent,
                        contentDisposition = contentDisposition,
                        mimeType = mimeType,
                        onBlobSaved = {
                            mainHandler.postDelayed({ finishAndCleanup(onFinished) }, 3000L)
                        }
                    )
                } catch (_: Exception) {
                    mainHandler.postDelayed({ finishAndCleanup(onFinished) }, 3000L)
                }
            }

            val scr = Runnable {
                if (!currentPromptSentConfirmed && isRunning) {
                    clearPromptDedupForRetry(chatUrl, prompt)
                    finishAndCleanup(onFinished)
                    scheduleOutboxRetry(appCtx, "Mạng chậm / quá thời gian gửi")
                }
            }
            sendConfirmRunnable = scr
            mainHandler.postDelayed(scr, SEND_CONFIRM_TIMEOUT_MS)

            val tr = Runnable {
                finishAndCleanup(onFinished)
            }
            timeoutRunnable = tr
            mainHandler.postDelayed(tr, TIMEOUT_MS)

            val ka = object : Runnable {
                override fun run() {
                    val cur = activeWebView ?: return
                    try {
                        cur.onResume()
                        cur.resumeTimers()
                        cur.evaluateJavascript(
                            "if (window.__dntPollZipOnce && !window.__dntZipDownloadStarted) window.__dntPollZipOnce();",
                            null
                        )
                    } catch (_: Exception) {}
                    if (isRunning) {
                        mainHandler.postDelayed(this, 3000L)
                    }
                }
            }
            keepAliveRunnable = ka
            mainHandler.postDelayed(ka, 2500L)

            wv.loadUrl(chatUrl)
        }
    }

    private fun finishAndCleanup(onFinished: (() -> Unit)?) {
        cleanupWebView()
        isRunning = false
        activeChatUrl = ""
        try {
            onFinished?.invoke()
        } catch (_: Exception) {}
    }

    private fun cleanupWebView() {
        sendConfirmRunnable?.let { mainHandler.removeCallbacks(it) }
        sendConfirmRunnable = null
        timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        timeoutRunnable = null
        keepAliveRunnable?.let { mainHandler.removeCallbacks(it) }
        keepAliveRunnable = null
        try { CookieManager.getInstance().flush() } catch (_: Exception) {}
        try {
            activeWebView?.stopLoading()
            activeWebView?.destroy()
        } catch (_: Exception) {}
        activeWebView = null
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {}
        wakeLock = null
    }

    private fun injectPromptAndWatchZip(webView: WebView, prompt: String, autoDownloadZip: Boolean) {
        val quoted = JSONObject.quote(prompt)
        val watchFlag = if (autoDownloadZip) "true" else "false"
        val js = listOf(
            "(function(){",
            "const promptText = " + quoted + ";",
            "const autoDl = " + watchFlag + ";",
            "if (!window.__dntDownloadHooked) {",
            "  window.__dntDownloadHooked = true;",
            "  function sendBlobUrl(url, name){",
            "    try {",
            "      fetch(url).then(function(r){ return r.blob(); }).then(function(b){",
            "        var rd = new FileReader();",
            "        rd.onloadend = function(){",
            "          var res = rd.result || '';",
            "          var idx = res.indexOf(',');",
            "          var b64 = idx >= 0 ? res.substring(idx + 1) : res;",
            "          if (window.DntZipBlobBridge && b64) window.DntZipBlobBridge.saveBase64File(name || 'gemini_fix.zip', b64);",
            "        };",
            "        rd.readAsDataURL(b);",
            "      }).catch(function(){});",
            "    } catch (e) {}",
            "  }",
            "  const origAnchorClick = HTMLAnchorElement.prototype.click;",
            "  HTMLAnchorElement.prototype.click = function(){",
            "    try {",
            "      const h = (this.getAttribute('href') || this.href || '').trim();",
            "      const d = (this.getAttribute('download') || '').trim();",
            "      if (h.indexOf('blob:') === 0) { window.__dntZipDownloadStarted = true; sendBlobUrl(h, d || 'gemini_fix.zip'); return; }",
            "      const hl = h.toLowerCase();",
            "      const isFileUrl = (hl.indexOf('http://') === 0 || hl.indexOf('https://') === 0) && (!!d || hl.indexOf('usercontent.google.com') >= 0 || hl.indexOf('googleapis.com') >= 0 || hl.indexOf('download') >= 0 || hl.indexOf('.zip') >= 0 || hl.indexOf('export') >= 0);",
            "      if (isFileUrl) {",
            "        window.__dntZipDownloadStarted = true;",
            "        if (window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) { window.DntZipBlobBridge.saveHttpUrl(h, d); return; }",
            "      }",
            "    } catch (e) {}",
            "    return origAnchorClick.apply(this, arguments);",
            "  };",
            "  const origOpen = window.open;",
            "  window.open = function(u){",
            "    try {",
            "      const s = String(u || '').trim();",
            "      const sl = s.toLowerCase();",
            "      if (sl.indexOf('blob:') === 0) { window.__dntZipDownloadStarted = true; sendBlobUrl(s, 'gemini_fix.zip'); return null; }",
            "      if ((sl.indexOf('http://') === 0 || sl.indexOf('https://') === 0) && sl.indexOf('gemini.google.com/app') < 0) {",
            "        window.__dntZipDownloadStarted = true;",
            "        if (window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) { window.DntZipBlobBridge.saveHttpUrl(s, ''); return null; }",
            "      }",
            "    } catch (e) {}",
            "    return origOpen.apply(this, arguments);",
            "  };",
            "}",
            "function queryAllDeep(root, sel){",
            "  const res = [];",
            "  function walk(node){",
            "    if (!node || !node.querySelectorAll) return;",
            "    try { node.querySelectorAll(sel).forEach(function(n){ res.push(n); }); } catch (e) {}",
            "    try { node.querySelectorAll('*').forEach(function(n){ if (n.shadowRoot) walk(n.shadowRoot); }); } catch (e) {}",
            "  }",
            "  walk(root);",
            "  return res;",
            "}",
            "function isUserPromptArea(el){",
            "  return !!(el && el.closest && el.closest('rich-textarea, form, input-container, user-query, .user-query-container, code, pre'));",
            "}",
            "function collectZipLinks(){",
            "  const out = [];",
            "  const seen = new Set();",
            "  function pushUnique(el){ if (el && !seen.has(el)) { seen.add(el); out.push(el); } }",
            "  queryAllDeep(document, 'span, div, p, small').forEach(function(leaf){",
            "    if (leaf.children && leaf.children.length > 0) return;",
            "    if (isUserPromptArea(leaf)) return;",
            "    const lt = (leaf.textContent || '').trim().toLowerCase();",
            "    const ok = (lt === 'zip' || lt === 'tệp' || lt === 'file' || lt.endsWith('.zip') || /^zip(\\s|[·•\\-]|$)/i.test(lt) || /^tệp(\\s|[·•\\-]|$)/i.test(lt));",
            "    if (!ok) return;",
            "    let card = null;",
            "    let p = leaf.parentElement;",
            "    for (let k = 0; k < 6 && p; k++, p = p.parentElement) {",
            "      const pt = ((p.innerText || p.textContent) || '').trim();",
            "      if (pt.length > 3 && pt.length <= 280) {",
            "        const btns = p.querySelectorAll('button, a[href], [role=\"button\"]');",
            "        if (btns && btns.length > 0) {",
            "          for (let bi = 0; bi < btns.length; bi++) {",
            "            const bl = ((btns[bi].getAttribute('aria-label') || '') + ' ' + (btns[bi].getAttribute('title') || '') + ' ' + (btns[bi].textContent || '')).toLowerCase();",
            "            if (bl.indexOf('tải') >= 0 || bl.indexOf('download') >= 0 || bl.indexOf('save') >= 0) { card = btns[bi]; break; }",
            "          }",
            "          if (!card) card = btns[btns.length - 1];",
            "          break;",
            "        }",
            "        if (p.querySelector('svg, mat-icon')) { card = p; break; }",
            "      }",
            "    }",
            "    if (!card && leaf.closest) card = leaf.closest('button, a[href], [role=\"button\"]');",
            "    if (card) pushUnique(card);",
            "  });",
            "  queryAllDeep(document, 'a[href], button, [role=\"button\"]').forEach(function(el){",
            "    if (isUserPromptArea(el)) return;",
            "    const h = (el.getAttribute('href') || '').toLowerCase();",
            "    const d = (el.getAttribute('download') || '').toLowerCase();",
            "    const it = ((el.innerText || el.textContent) || '').trim();",
            "    const tc = (el.textContent || '').trim();",
            "    const itl = it.toLowerCase();",
            "    const a = (el.getAttribute('aria-label') || '').toLowerCase();",
            "    const ti = (el.getAttribute('title') || '').toLowerCase();",
            "    const combinedLabel = a + ' ' + ti;",
            "    if (h.indexOf('.zip') >= 0 || d.indexOf('.zip') >= 0 || a.indexOf('.zip') >= 0 || ti.indexOf('.zip') >= 0) { pushUnique(el); return; }",
            "    if (it.length > 0 && it.length <= 220 && (itl.indexOf('.zip') >= 0 || /(^|[\\s\\n])zip($|[\\s\\n·•\\-])/i.test(it) || /[0-9a-z_-]zip$/i.test(tc))) { pushUnique(el); return; }",
            "    const isDlBtn = (combinedLabel.indexOf('tải xuống') >= 0 || combinedLabel.indexOf('download') >= 0 || combinedLabel.indexOf('tải tệp') >= 0 || itl === 'download' || itl === 'file_download' || itl === 'sim_card_download');",
            "    if (isDlBtn && combinedLabel.indexOf('hình ảnh') < 0 && combinedLabel.indexOf('image') < 0) { pushUnique(el); return; }",
            "  });",
            "  return out;",
            "}",
            "function cardLabelOf(el){",
            "  function clean(s){ return (s || '').replace(/\\s+/g, ' ').trim(); }",
            "  const direct = clean((el.innerText || el.textContent) || '');",
            "  const aria = clean(el.getAttribute && (el.getAttribute('aria-label') || el.getAttribute('title')) || '');",
            "  if (direct.length >= 6 && direct.length <= 140 && direct.toLowerCase() !== 'zip') return direct;",
            "  if (aria.length >= 6 && aria.length <= 140) return aria;",
            "  let p = el.parentElement;",
            "  for (let k = 0; k < 6 && p; k++, p = p.parentElement) {",
            "    const pt = clean((p.innerText || p.textContent) || '');",
            "    if (pt.length >= 6 && pt.length <= 240 && pt.toLowerCase() !== 'zip') return pt.slice(0, 120);",
            "  }",
            "  return direct || aria || 'ZIP';",
            "}",
            "function keyOf(el){",
            "  const h = (el.getAttribute && el.getAttribute('href') || '').trim();",
            "  if (h) return 'h:' + h;",
            "  const lbl = cardLabelOf(el).toLowerCase().replace(/\\s+/g, ' ').trim();",
            "  if (lbl && lbl !== 'zip') return 't:' + lbl;",
            "  return 'i:' + collectZipLinks().indexOf(el);",
            "}",
            "function pickBestClickTarget(el){",
            "  if (!el || !el.querySelectorAll) return el;",
            "  const btns = el.querySelectorAll('button, a[href], [role=\"button\"]');",
            "  for (let i = 0; i < btns.length; i++) {",
            "    const b = btns[i];",
            "    const lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
            "    if (lbl.indexOf('download') >= 0 || lbl.indexOf('tải') >= 0 || lbl.indexOf('save') >= 0) return b;",
            "  }",
            "  return btns.length > 0 ? btns[0] : el;",
            "}",
            "function dispatchRealClick(target){",
            "  if (!target) return;",
            "  try { target.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch (e) {}",
            "  const opts = { bubbles: true, cancelable: true, composed: true, view: window };",
            "  try { target.dispatchEvent(new PointerEvent('pointerdown', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new MouseEvent('mousedown', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new PointerEvent('pointerup', opts)); } catch (e) {}",
            "  try { target.dispatchEvent(new MouseEvent('mouseup', opts)); } catch (e) {}",
            "  try { target.click(); } catch (e) { try { target.dispatchEvent(new MouseEvent('click', opts)); } catch (e2) {} }",
            "}",
            "let attempts = 0;",
            "function findInput(){",
            "  return document.querySelector('rich-textarea .ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('.ql-editor[contenteditable=\"true\"]')",
            "    || document.querySelector('div[role=\"textbox\"][contenteditable=\"true\"]')",
            "    || document.querySelector('textarea');",
            "}",
            "function isBtnEnabled(b){",
            "  if (!b) return false;",
            "  if (b.disabled) return false;",
            "  if ((b.getAttribute('aria-disabled') || '').toLowerCase() === 'true') return false;",
            "  if (b.classList && (b.classList.contains('disabled') || b.classList.contains('stop'))) return false;",
            "  const lbl = ((b.getAttribute('aria-label') || '') + ' ' + (b.getAttribute('title') || '')).toLowerCase();",
            "  if (lbl.indexOf('stop') >= 0 || lbl.indexOf('dừng') >= 0 || lbl.indexOf('microphone') >= 0 || lbl.indexOf('micrô') >= 0) return false;",
            "  return true;",
            "}",
            "function findSendBtn(){",
            "  const sels = ['button.send-button', 'button[data-test-id=\"send-button\"]', 'button[aria-label*=\"Send\"]', 'button[aria-label*=\"Gửi\"]', 'button[mattooltip*=\"Send\"]', 'button[mattooltip*=\"Gửi\"]'];",
            "  for (let s = 0; s < sels.length; s++) {",
            "    const list = (typeof queryAllDeep === 'function') ? queryAllDeep(document, sels[s]) : document.querySelectorAll(sels[s]);",
            "    for (let i = 0; i < list.length; i++) {",
            "      if (isBtnEnabled(list[i])) return list[i];",
            "    }",
            "  }",
            "  return null;",
            "}",
            "function getEditorText(el){",
            "  if (!el) return '';",
            "  return String(el.value !== undefined ? el.value : (el.innerText || el.textContent || '')).split(String.fromCharCode(8203)).join('').replace(/\\s+/g, ' ').trim();",
            "}",
            "function insertIntoEditor(el, txt){",
            "  if (!el) return;",
            "  try { el.focus(); } catch (e) {}",
            "  try {",
            "    document.execCommand('selectAll', false, null);",
            "    document.execCommand('insertText', false, txt);",
            "  } catch (e) {}",
            "  if (getEditorText(el).length < 10) {",
            "    try {",
            "      const dt = new DataTransfer();",
            "      dt.setData('text/plain', txt);",
            "      const pe = new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true });",
            "      el.dispatchEvent(pe);",
            "    } catch (e) {}",
            "  }",
            "  if (getEditorText(el).length < 10) {",
            "    if (el.tagName === 'TEXTAREA' || el.tagName === 'INPUT') {",
            "      el.value = txt;",
            "    } else {",
            "      try { el.classList.remove('ql-blank'); } catch (e) {}",
            "      el.innerHTML = '';",
            "      var lines = txt.split(String.fromCharCode(10));",
            "      for (var li = 0; li < lines.length; li++) {",
            "        var p = document.createElement('p');",
            "        if (lines[li].length > 0) p.textContent = lines[li];",
            "        else p.appendChild(document.createElement('br'));",
            "        el.appendChild(p);",
            "      }",
            "    }",
            "  }",
            "  try { el.classList.remove('ql-blank'); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertFromPaste', data: txt })); } catch (e) {}",
            "  try { el.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertFromPaste', data: txt })); } catch (e) { el.dispatchEvent(new Event('input', { bubbles: true })); }",
            "  try { el.dispatchEvent(new Event('change', { bubbles: true })); } catch (e) {}",
            "  try { el.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true, key: ' ' })); } catch (e) {}",
            "}",
            "function extractPromptAnchor(txt){",
            "  const m = String(txt || '').match(/Run\\s*#\\d+/i);",
            "  if (m) return m[0].toLowerCase();",
            "  const c = String(txt || '').replace(/\\s+/g, ' ').trim().toLowerCase();",
            "  return c.length > 48 ? c.slice(0, 48) : c;",
            "}",
            "function findSentPromptNode(anchor){",
            "  if (!anchor) return null;",
            "  const uq = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "  for (let i = uq.length - 1; i >= 0; i--) {",
            "    const txt = ((uq[i].innerText || uq[i].textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "    if (txt.indexOf(anchor) >= 0) return uq[i];",
            "  }",
            "  const fallback = queryAllDeep(document, 'p, div, span');",
            "  for (let i = fallback.length - 1; i >= 0; i--) {",
            "    const n = fallback[i];",
            "    if (n.closest && n.closest('rich-textarea, form, input-container')) continue;",
            "    const txt = ((n.innerText || n.textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "    if (txt.length >= anchor.length && txt.length <= 2500 && txt.indexOf(anchor) >= 0) return n;",
            "  }",
            "  return null;",
            "}",
            "function isStrictlyAfter(anchorNode, candidate){",
            "  if (!anchorNode || !candidate || anchorNode === candidate) return false;",
            "  if (anchorNode.contains && anchorNode.contains(candidate)) return false;",
            "  try {",
            "    const pos = anchorNode.compareDocumentPosition(candidate);",
            "    return (pos & 4) !== 0 && (pos & 16) === 0;",
            "  } catch (e) { return false; }",
            "}",
            "const promptAnchor = extractPromptAnchor(promptText);",
            "const timer = setInterval(function(){",
            "  attempts++;",
            "  const el = findInput();",
            "  if (el) {",
            "    clearInterval(timer);",
            "    const preExistingPromptNodes = new Set();",
            "    queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]').forEach(function(n){ preExistingPromptNodes.add(n); });",
            "    function isDeliveryConfirmed(){",
            "      const uqNow = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "      for (let i = uqNow.length - 1; i >= 0; i--) {",
            "        if (!preExistingPromptNodes.has(uqNow[i])) return true;",
            "      }",
            "      const curEl = findInput();",
            "      const stopBtn = document.querySelector('button.send-button.stop, button[aria-label*=\"Stop\"], button[aria-label*=\"Dừng\"]');",
            "      if (stopBtn && (!curEl || getEditorText(curEl).length < 5)) return true;",
            "      return false;",
            "    }",
            "    insertIntoEditor(el, promptText);",
            "    var sendRound = 0;",
            "    var waitTicks = 0;",
            "    var clickedOnce = false;",
            "    var sendLoop = setInterval(function(){",
            "      if (isDeliveryConfirmed()) {",
            "        clearInterval(sendLoop);",
            "        try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "        return;",
            "      }",
            "      waitTicks++;",
            "      const curEl = findInput() || el;",
            "      const btn = findSendBtn();",
            "      if (!clickedOnce && btn) {",
            "        const nowClick = Date.now();",
            "        if (window.__dntLastSendClickMs && (nowClick - window.__dntLastSendClickMs) < 10000) return;",
            "        window.__dntLastSendClickMs = nowClick;",
            "        clickedOnce = true;",
            "        waitTicks = 0;",
            "        try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onStepStatus) window.DntZipBlobBridge.onStepStatus('2/3 Đã điền lỗi • Đang bấm Gửi...'); } catch (e) {}",
            "        const popts = { bubbles: true, cancelable: true, composed: true, view: window };",
            "        try { btn.scrollIntoView({ block: 'center', behavior: 'instant' }); } catch (e) {}",
            "        try { btn.dispatchEvent(new PointerEvent('pointerdown', popts)); } catch (e) {}",
            "        try { btn.dispatchEvent(new PointerEvent('pointerup', popts)); } catch (e) {}",
            "        setTimeout(function(){",
            "          const edNow = findInput() || curEl;",
            "          if (isDeliveryConfirmed() || getEditorText(edNow).length < 5) return;",
            "          const bNow = findSendBtn() || btn;",
            "          try { bNow.dispatchEvent(new MouseEvent('mousedown', popts)); } catch (e) {}",
            "          try { bNow.dispatchEvent(new MouseEvent('mouseup', popts)); } catch (e) {}",
            "          try { bNow.click(); } catch (e) {}",
            "        }, 450);",
            "        return;",
            "      }",
            "      if (clickedOnce) {",
            "        if (getEditorText(curEl).length < 5 && waitTicks >= 4) {",
            "          clearInterval(sendLoop);",
            "          try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "          return;",
            "        }",
            "        if (waitTicks >= 18) {",
            "          clearInterval(sendLoop);",
            "          if (isDeliveryConfirmed() || getEditorText(curEl).length < 5) {",
            "            try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptSent) window.DntZipBlobBridge.onPromptSent(); } catch (e) {}",
            "          } else {",
            "            try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('Gemini chưa nhận tin nhắn'); } catch (e) {}",
            "          }",
            "        }",
            "        return;",
            "      }",
            "      if (waitTicks >= 7) {",
            "        sendRound++;",
            "        waitTicks = 0;",
            "        if (sendRound >= 3) {",
            "          clearInterval(sendLoop);",
            "          try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('nút Gửi chưa kích hoạt'); } catch (e) {}",
            "          return;",
            "        }",
            "        insertIntoEditor(curEl, promptText);",
            "      }",
            "    }, 550);",
            "    setTimeout(function(){",
            "      if (autoDl) {",
            "        if (window.__dntErrZipTimer) { clearInterval(window.__dntErrZipTimer); window.__dntErrZipTimer = null; }",
            "        window.__dntZipDownloadStarted = false;",
            "        let dlTicks = 0;",
            "        let lastPollMs = 0;",
            "        let sentNode = null;",
            "        let firstChipTick = -1;",
            "        let dlClickTries = 0;",
            "        let lastDlClickTick = -10;",
            "        window.__dntPollZipOnce = function(){",
            "          const nowMs = Date.now();",
            "          if (nowMs - lastPollMs < 1800) return;",
            "          lastPollMs = nowMs;",
            "          dlTicks++;",
            "          if (window.__dntZipDownloadStarted) {",
            "            clearInterval(window.__dntErrZipTimer);",
            "            window.__dntErrZipTimer = null;",
            "            window.__dntPollZipOnce = null;",
            "            return;",
            "          }",
            "          if (!sentNode || !document.contains(sentNode)) {",
            "            const uqNow = queryAllDeep(document, 'user-query, .user-query-container, [data-test-id*=\"user-query\"]');",
            "            for (let i = uqNow.length - 1; i >= 0; i--) {",
            "              if (!preExistingPromptNodes.has(uqNow[i])) {",
            "                const txt = ((uqNow[i].innerText || uqNow[i].textContent) || '').replace(/\\s+/g, ' ').toLowerCase();",
            "                if (!promptAnchor || txt.indexOf(promptAnchor) >= 0) { sentNode = uqNow[i]; break; }",
            "              }",
            "            }",
            "            if (!sentNode) sentNode = findSentPromptNode(promptAnchor);",
            "          }",
            "          if (sentNode) {",
            "            const nowLinks = collectZipLinks();",
            "            const afterLinks = [];",
            "            for (let i = nowLinks.length - 1; i >= 0; i--) {",
            "              if (isStrictlyAfter(sentNode, nowLinks[i])) afterLinks.push(nowLinks[i]);",
            "            }",
            "            if (afterLinks.length > 0) {",
            "              if (firstChipTick < 0) firstChipTick = dlTicks;",
            "              const isStillGenerating = !!document.querySelector('button.send-button.stop, button[aria-label*=\"Stop\"], button[aria-label*=\"Dừng\"]');",
            "              if (isStillGenerating && (dlTicks - firstChipTick) < 6) return;",
            "              if ((dlTicks - lastDlClickTick) < 3) return;",
            "              const newest = afterLinks[Math.min(dlClickTries, afterLinks.length - 1)];",
            "              dlClickTries++;",
            "              lastDlClickTick = dlTicks;",
            "              try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onStepStatus) window.DntZipBlobBridge.onStepStatus('3/3 Đã thấy tệp ZIP • Đang bấm tải xuống...'); } catch (e) {}",
            "              try {",
            "                const lbl = cardLabelOf(newest);",
            "                const zm = lbl.match(/([A-Za-z0-9._-]+\\.zip)\\b/i);",
            "                if (zm && zm[1] && window.DntZipBlobBridge && window.DntZipBlobBridge.setLastClickedZipName) {",
            "                  window.DntZipBlobBridge.setLastClickedZipName(zm[1]);",
            "                }",
            "                const target = pickBestClickTarget(newest);",
            "                const href = (target.getAttribute && target.getAttribute('href') || '').trim();",
            "                if (href && (href.indexOf('http://') === 0 || href.indexOf('https://') === 0) && window.DntZipBlobBridge && window.DntZipBlobBridge.saveHttpUrl) {",
            "                  window.__dntZipDownloadStarted = true;",
            "                  window.DntZipBlobBridge.saveHttpUrl(href, '');",
            "                } else {",
            "                  dispatchRealClick(target);",
            "                }",
            "              } catch (e) {}",
            "              if (dlClickTries >= 3) {",
            "                clearInterval(window.__dntErrZipTimer);",
            "                window.__dntErrZipTimer = null;",
            "                window.__dntPollZipOnce = null;",
            "              }",
            "              return;",
            "            }",
            "          }",
            "          if (dlTicks >= 360) {",
            "            clearInterval(window.__dntErrZipTimer);",
            "            window.__dntErrZipTimer = null;",
            "            window.__dntPollZipOnce = null;",
            "          }",
            "        };",
            "        window.__dntErrZipTimer = setInterval(window.__dntPollZipOnce, 2500);",
            "      }",
            "    }, 750);",
            "  } else if (attempts >= 50) { clearInterval(timer); try { if (window.DntZipBlobBridge && window.DntZipBlobBridge.onPromptFailed) window.DntZipBlobBridge.onPromptFailed('không mở được ô nhập Gemini'); } catch (e) {} }",
            "}, 700);",
            "})();"
        ).joinToString("\n")
        webView.evaluateJavascript(js, null)
    }

    private fun httpGetText(urlStr: String, token: String, sendAuth: Boolean = true): String {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                instanceFollowRedirects = false
                connectTimeout = 15_000
                readTimeout = 20_000
                setRequestProperty("Accept", "application/vnd.github+json")
                setRequestProperty("User-Agent", "GitHub-Push-DNT-Android")
                if (sendAuth) setRequestProperty("Authorization", "Bearer $token")
            }
            val code = conn.responseCode
            if (code in 301..308) {
                val loc = conn.getHeaderField("Location")
                if (!loc.isNullOrEmpty()) {
                    return httpGetText(loc, token, sendAuth = false)
                }
            }
            if (code in 200..299) {
                conn.inputStream.bufferedReader().use { it.readText() }
            } else {
                ""
            }
        } catch (_: Exception) {
            ""
        } finally {
            try { conn?.disconnect() } catch (_: Exception) {}
        }
    }

    private fun buildFailedRunPrompt(
        token: String,
        repoFullName: String,
        runId: Long,
        runNumber: Int,
        headBranch: String,
        headSha: String,
        commitMessage: String
    ): String {
        val jobsText = httpGetText("https://api.github.com/repos/$repoFullName/actions/runs/$runId/jobs", token)
        val failedJobLabels = mutableListOf<String>()
        val errorLines = LinkedHashSet<String>()

        try {
            val root = JSONObject(jobsText)
            val jobs = root.optJSONArray("jobs")
            if (jobs != null) {
                var fetchedLogs = 0
                for (i in 0 until jobs.length()) {
                    val job = jobs.optJSONObject(i) ?: continue
                    val concl = job.optString("conclusion", "")
                    if (concl == "failure" || concl == "timed_out") {
                        val jobId = job.optLong("id", 0L)
                        val jobName = job.optString("name", "Build")
                        val failedSteps = mutableListOf<String>()
                        val steps = job.optJSONArray("steps")
                        if (steps != null) {
                            for (s in 0 until steps.length()) {
                                val st = steps.optJSONObject(s) ?: continue
                                if (st.optString("conclusion", "") == "failure") {
                                    failedSteps.add(st.optString("name", ""))
                                }
                            }
                        }
                        val stepStr = if (failedSteps.isNotEmpty()) " → Step: ${failedSteps.joinToString(", ")}" else ""
                        failedJobLabels.add("$jobName [$concl]$stepStr")

                        if (jobId > 0L && fetchedLogs < 2) {
                            fetchedLogs++
                            val rawLog = httpGetText("https://api.github.com/repos/$repoFullName/actions/jobs/$jobId/logs", token)
                            extractKeyErrors(rawLog, errorLines)
                        }
                    }
                }
            }
        } catch (_: Exception) {}

        val shortSha = if (headSha.length >= 7) headSha.substring(0, 7) else headSha
        val sb = StringBuilder()
        sb.append("Build GitHub Actions bị LỖI, hãy chỉ rõ file/dòng lỗi, sửa dứt điểm và tăng phiên bản:\n")
        sb.append("- Repo: $repoFullName ($headBranch) | Run #$runNumber")
        if (shortSha.isNotEmpty()) sb.append(" | Commit $shortSha")
        sb.append("\n")
        if (commitMessage.isNotEmpty()) {
            sb.append("- Ghi chú: ${commitMessage.lines().first().trim()}\n")
        }
        if (failedJobLabels.isNotEmpty()) {
            sb.append("- Job lỗi: ${failedJobLabels.joinToString(" ; ")}\n")
        }
        sb.append("```text\n")
        if (errorLines.isNotEmpty()) {
            sb.append(errorLines.take(35).joinToString("\n"))
        } else {
            sb.append("Không trích xuất được dòng log chi tiết từ GitHub Actions (Run #$runNumber).")
        }
        sb.append("\n```")
        return sb.toString()
    }

    private fun extractKeyErrors(rawLog: String, out: LinkedHashSet<String>) {
        if (rawLog.isEmpty()) return
        val regex = Regex(
            "(^e:\\s|error:|fatal:|exception|failure:|unresolved reference|syntaxerror|assertionerror|traceback|gradle task .* failed|build failed|process completed with exit code)",
            RegexOption.IGNORE_CASE
        )
        for (line in rawLog.lines()) {
            val cleaned = line.replace(Regex("^\\d{4}-\\d{2}-\\d{2}T[0-9:.]+Z\\s*"), "").trim()
            if (cleaned.isEmpty() || cleaned.startsWith("##[")) continue
            if (regex.containsMatchIn(cleaned)) {
                out.add(if (cleaned.length > 260) cleaned.substring(0, 260) else cleaned)
                if (out.size >= 35) break
            }
        }
    }
}
"""

def clean_old_kotlin_activities():
    kotlin_root = os.path.join(MAIN_DIR, "kotlin")
    if not os.path.exists(kotlin_root):
        return
    for dirpath, _, filenames in os.walk(kotlin_root):
        for fn in filenames:
            if fn == "MainActivity.kt":
                full = os.path.join(dirpath, fn)
                if os.path.abspath(full) != os.path.abspath(os.path.join(KOTLIN_PKG_DIR, "MainActivity.kt")):
                    os.remove(full)
                    print(f"Removed duplicate default MainActivity.kt: {full}")


def main():
    if not os.path.exists(ANDROID_DIR):
        print("Error: android/ directory not found. Run 'flutter create .' first.", file=sys.stderr)
        sys.exit(1)

    write_text(os.path.join(MAIN_DIR, "AndroidManifest.xml"), ANDROID_MANIFEST)
    write_text(os.path.join(RES_DIR, "xml", "file_paths.xml"), FILE_PATHS_XML)
    write_text(os.path.join(RES_DIR, "drawable", "ic_stat_upload.xml"), IC_STAT_UPLOAD_XML)
    write_text(os.path.join(RES_DIR, "drawable", "ic_stat_done.xml"), IC_STAT_DONE_XML)
    write_text(os.path.join(RES_DIR, "drawable", "ic_stat_error.xml"), IC_STAT_ERROR_XML)
    write_text(os.path.join(RES_DIR, "layout", "notif_build_status.xml"), NOTIF_BUILD_STATUS_XML)
    write_text(os.path.join(RES_DIR, "layout", "notif_build_expanded.xml"), NOTIF_BUILD_EXPANDED_XML)
    clean_old_kotlin_activities()
    write_text(os.path.join(KOTLIN_PKG_DIR, "BuildMonitorService.kt"), BUILD_MONITOR_SERVICE_KT)
    write_text(os.path.join(KOTLIN_PKG_DIR, "MainActivity.kt"), MAIN_ACTIVITY_KT)
    write_text(os.path.join(KOTLIN_PKG_DIR, "GeminiWebActivity.kt"), GEMINI_WEB_ACTIVITY_KT)
    write_text(os.path.join(KOTLIN_PKG_DIR, "GeminiPlatformView.kt"), GEMINI_PLATFORM_VIEW_KT)
    write_text(os.path.join(KOTLIN_PKG_DIR, "GeminiBackgroundWorker.kt"), GEMINI_BACKGROUND_WORKER_KT)
    setup_icons()
    patch_pub_cache_plugins()
    patch_root_gradle_mirror()
    setup_signing()
    print("Android platform configuration completed successfully.")


if __name__ == "__main__":
    main()
