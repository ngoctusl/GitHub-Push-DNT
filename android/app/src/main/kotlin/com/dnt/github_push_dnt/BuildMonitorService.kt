package com.dnt.github_push_dnt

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

                // 1. Check ZIP/APK magic bytes PK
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
