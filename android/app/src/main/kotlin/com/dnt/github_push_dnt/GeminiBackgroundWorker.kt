package com.dnt.github_push_dnt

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

    private const val KEY_ERROR_OUTBOX = "dnt_pending_error_outbox_v2"
    private const val OUTBOX_TTL_MS = 5 * 60_000L
    private const val OUTBOX_MAX_ITEMS = 5
    private const val OUTBOX_MAX_RETRIES = 4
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
        val normTarget = GeminiPlatformView.normalizeChatUrl(u)
        synchronized(outboxLock) {
            val items = loadOutboxItemsLocked(context)
            // Replace any older pending error for the same project chatUrl so stale errors never pile up
            val kept = items.filterNot {
                val itKey = it.optString("key", "")
                val itNorm = GeminiPlatformView.normalizeChatUrl(it.optString("chatUrl", ""))
                itKey == key || (normTarget.isNotEmpty() && itNorm == normTarget)
            }.toMutableList()
            val obj = JSONObject()
            obj.put("key", key)
            obj.put("chatUrl", u)
            obj.put("prompt", prompt)
            obj.put("autoDownloadZip", autoDownloadZip)
            obj.put("createdAt", System.currentTimeMillis())
            kept.add(obj)
            saveOutboxItemsLocked(context, kept)
        }
        ensureNetworkCallback(context.applicationContext)
    }

    fun clearPendingErrorForUrl(context: Context, chatUrl: String) {
        val normTarget = GeminiPlatformView.normalizeChatUrl(chatUrl)
        if (normTarget.isEmpty()) return
        val remainingEmpty: Boolean
        synchronized(outboxLock) {
            val items = loadOutboxItemsLocked(context)
            val filtered = items.filterNot {
                GeminiPlatformView.normalizeChatUrl(it.optString("chatUrl", "")) == normTarget
            }
            if (filtered.size != items.size) {
                saveOutboxItemsLocked(context, filtered)
            }
            remainingEmpty = filtered.isEmpty()
        }
        if (remainingEmpty) {
            outboxRetryAttempts = 0
            outboxRetryRunnable?.let { mainHandler.removeCallbacks(it) }
            outboxRetryRunnable = null
            unregisterNetworkCallback(context.applicationContext)
        }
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
        if (outboxRetryAttempts >= OUTBOX_MAX_RETRIES) {
            val remainingEmpty: Boolean
            synchronized(outboxLock) {
                val items = loadOutboxItemsLocked(appCtx)
                if (items.isNotEmpty()) items.removeAt(0)
                saveOutboxItemsLocked(appCtx, items)
                remainingEmpty = items.isEmpty()
            }
            outboxRetryAttempts = 0
            outboxRetryRunnable?.let { mainHandler.removeCallbacks(it) }
            outboxRetryRunnable = null
            if (remainingEmpty) {
                unregisterNetworkCallback(appCtx)
            } else {
                mainHandler.postDelayed({ processOutbox(appCtx) }, 2500L)
            }
            return
        }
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
