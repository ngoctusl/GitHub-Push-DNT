package com.dnt.github_push_dnt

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

    fun cancelPendingErrorForUrl(url: String) {
        val norm = normalizeChatUrl(url)
        if (norm.isEmpty()) return
        mainHandler.post {
            for (tab in tabs.values) {
                val tabNorm = normalizeChatUrl(tab.webView.url ?: tab.initialUrl)
                val initNorm = normalizeChatUrl(tab.initialUrl)
                if (tabNorm == norm || initNorm == norm) {
                    tab.pendingPrompt = ""
                    tab.pendingAutoDownload = false
                    tab.awaitingLoadToSend = false
                    tab.activePromptConfirmed = true
                    tab.activePromptText = ""
                    tab.autoFixDeadlineMs = 0L
                    tab.sendWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                    tab.sendWatchdogRunnable = null
                }
            }
        }
    }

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
