package com.dnt.github_push_dnt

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
