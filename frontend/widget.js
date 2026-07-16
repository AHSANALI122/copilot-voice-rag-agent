/*
 * VoiceRAG Automation — F17 embeddable chat widget.
 * Single-file, no framework, no external deps (CSP-safe). Embed with:
 *   <script src=".../widget.js" data-tenant="acme" data-color="#0f766e"
 *           data-title="Acme Assistant" data-welcome="Ask me anything about Acme docs."
 *           data-endpoint="https://rag.yourdomain.com/webhook"></script>
 *
 * data-tenant must match a real tenants.voice_slug row (see supabase/06_tenants.sql /
 * 08_widget_config.sql) — like voice.html, this widget never holds a tenant's real
 * X-Tenant-Key, only the public slug; /widget-ask resolves it server-side to the
 * lower-privilege voice_proxy_key (same F14 pattern voice.html uses for /ask-public).
 *
 * Rendered inside a Shadow DOM so host-page CSS can never leak in or out — the one thing
 * voice.html (a page we host ourselves) never had to worry about, but a widget dropped
 * into an arbitrary third-party site does.
 */
(function () {
  "use strict";

  var thisScript = document.currentScript;
  if (!thisScript) return; // no way to read data-* attrs or a safe injection point

  var CFG = {
    tenant: thisScript.getAttribute("data-tenant") || "",
    color: thisScript.getAttribute("data-color") || "#0f766e",
    title: thisScript.getAttribute("data-title") || "Assistant",
    welcome: thisScript.getAttribute("data-welcome") || "Ask me anything — answers are cited from the source documents.",
    // Base webhook URL (no trailing slash), e.g. https://rag.yourdomain.com/webhook.
    // /widget-config and /widget-ask are appended to it (F17's new public endpoints).
    base: (thisScript.getAttribute("data-endpoint") || "https://rag.yourdomain.com/webhook").replace(/\/+$/, "")
  };

  if (!CFG.tenant) {
    console.error("[VoiceRAG widget] missing required data-tenant attribute — widget not mounted.");
    return;
  }

  function uuid() {
    if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
    return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g, function (c) {
      var r = (Math.random() * 16) | 0;
      return (c === "x" ? r : (r & 0x3) | 0x8).toString(16);
    });
  }
  function lsGet(k, d) { try { return localStorage.getItem(k) || d; } catch (e) { return d; } }
  function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }

  var sessionKey = "voicerag_widget_session_" + CFG.tenant;
  var sessionId = lsGet(sessionKey, "");
  if (!sessionId) { sessionId = uuid(); lsSet(sessionKey, sessionId); }

  var CSS = "" +
    ":host, .vr-root { all: initial; font-family: system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif; }" +
    ".vr-bubble { position: fixed; right: 20px; bottom: 20px; width: 58px; height: 58px; border-radius: 50%;" +
    " background: var(--vr-color); color: #fff; border: 0; cursor: pointer; box-shadow: 0 6px 20px rgba(0,0,0,.25);" +
    " font-size: 26px; display: flex; align-items: center; justify-content: center; z-index: 2147483000; }" +
    ".vr-bubble:hover { filter: brightness(1.08); }" +
    ".vr-panel { position: fixed; right: 20px; bottom: 90px; width: 360px; max-width: calc(100vw - 24px);" +
    " height: 520px; max-height: calc(100vh - 120px); background: #fff; border-radius: 16px;" +
    " box-shadow: 0 12px 40px rgba(0,0,0,.25); display: flex; flex-direction: column; overflow: hidden;" +
    " z-index: 2147483000; }" +
    ".vr-panel[hidden] { display: none; }" +
    ".vr-head { background: var(--vr-color); color: #fff; padding: 14px 16px; display: flex; align-items: center; gap: 8px; }" +
    ".vr-head b { flex: 1; font-size: 0.95rem; }" +
    ".vr-head button { background: transparent; border: 0; color: #fff; font-size: 18px; cursor: pointer; line-height: 1; padding: 4px; }" +
    ".vr-body { flex: 1; overflow-y: auto; padding: 14px; display: flex; flex-direction: column; gap: 10px; background: #f7f7f8; }" +
    ".vr-msg { max-width: 88%; padding: 9px 12px; border-radius: 12px; font-size: 0.88rem; line-height: 1.4; white-space: pre-wrap; word-wrap: break-word; }" +
    ".vr-msg.user { align-self: flex-end; background: var(--vr-color); color: #fff; border-bottom-right-radius: 3px; }" +
    ".vr-msg.bot { align-self: flex-start; background: #fff; color: #1b1d22; border: 1px solid #e5e5e8; border-bottom-left-radius: 3px; }" +
    ".vr-msg.bot.err { border-color: #c23b52; color: #c23b52; }" +
    ".vr-sources { align-self: flex-start; max-width: 88%; font-size: 0.72rem; }" +
    ".vr-sources summary { cursor: pointer; color: var(--vr-color); }" +
    ".vr-chip { display: inline-block; margin: 4px 4px 0 0; padding: 2px 8px; border-radius: 999px; background: #eee; font-size: 0.7rem; color: #444; }" +
    ".vr-foot { border-top: 1px solid #e5e5e8; padding: 10px; display: flex; gap: 6px; align-items: center; background: #fff; }" +
    ".vr-foot input { flex: 1; border: 1px solid #ddd; border-radius: 20px; padding: 9px 14px; font-size: 0.86rem; outline: none; min-width: 0; }" +
    ".vr-foot input:focus { border-color: var(--vr-color); }" +
    ".vr-foot button { border: 0; background: var(--vr-color); color: #fff; border-radius: 50%; width: 36px; height: 36px;" +
    " min-width: 36px; cursor: pointer; font-size: 15px; display: flex; align-items: center; justify-content: center; }" +
    ".vr-foot button.mic { background: #fff; color: #555; border: 1px solid #ddd; }" +
    ".vr-foot button.mic.live { background: #c23b52; color: #fff; border-color: #c23b52; }" +
    ".vr-foot button:disabled { opacity: .5; cursor: default; }" +
    "@media (max-width: 480px) { .vr-panel { right: 8px; left: 8px; width: auto; bottom: 84px; } .vr-bubble { right: 14px; bottom: 14px; } }";

  function mount() {
    var host = document.createElement("div");
    host.setAttribute("id", "voicerag-widget-" + CFG.tenant);
    document.body.appendChild(host);
    var root = host.attachShadow({ mode: "open" });
    root.style.setProperty("--vr-color", CFG.color);

    var style = document.createElement("style");
    style.textContent = CSS;
    root.appendChild(style);

    var wrap = document.createElement("div");
    wrap.className = "vr-root";
    wrap.style.setProperty("--vr-color", CFG.color);
    root.appendChild(wrap);

    var bubble = document.createElement("button");
    bubble.className = "vr-bubble";
    bubble.setAttribute("aria-label", "Open chat");
    bubble.textContent = "💬";
    wrap.appendChild(bubble);

    var panel = document.createElement("div");
    panel.className = "vr-panel";
    panel.setAttribute("role", "dialog");
    panel.setAttribute("aria-label", CFG.title);
    panel.hidden = true;
    panel.innerHTML =
      '<div class="vr-head"><b></b><button class="vr-close" aria-label="Close chat">✕</button></div>' +
      '<div class="vr-body" aria-live="polite"></div>' +
      '<div class="vr-foot">' +
      '<button class="mic" type="button" aria-label="Voice input" hidden>🎤</button>' +
      '<input type="text" placeholder="Type a question…" aria-label="Type your question" />' +
      '<button class="send" type="button" aria-label="Send">➤</button>' +
      "</div>";
    wrap.appendChild(panel);

    var titleEl = panel.querySelector(".vr-head b");
    var closeBtn = panel.querySelector(".vr-close");
    var body = panel.querySelector(".vr-body");
    var input = panel.querySelector("input");
    var sendBtn = panel.querySelector(".send");
    var micBtn = panel.querySelector(".mic");

    titleEl.textContent = CFG.title;

    function applyBranding(cfg) {
      cfg = cfg || {};
      if (cfg.title) { CFG.title = cfg.title; titleEl.textContent = cfg.title; panel.setAttribute("aria-label", cfg.title); }
      if (cfg.color) { CFG.color = cfg.color; root.style.setProperty("--vr-color", cfg.color); wrap.style.setProperty("--vr-color", cfg.color); }
      if (cfg.welcome_message) { CFG.welcome = cfg.welcome_message; }
    }

    fetch(CFG.base + "/widget-config?tenant=" + encodeURIComponent(CFG.tenant))
      .then(function (res) { return res.ok ? res.json() : null; })
      .then(function (cfg) { if (cfg) applyBranding(cfg); })
      .catch(function () { /* keep script-tag defaults — branding is best-effort */ });

    var opened = false;
    function open() {
      if (opened) return;
      opened = true;
      panel.hidden = false;
      if (!body.childElementCount) addBotMessage(CFG.welcome);
      input.focus();
    }
    function close() { panel.hidden = true; }
    bubble.addEventListener("click", open);
    closeBtn.addEventListener("click", close);

    function scrollDown() { body.scrollTop = body.scrollHeight; }

    function addUserMessage(text) {
      var el = document.createElement("div");
      el.className = "vr-msg user";
      el.textContent = text;
      body.appendChild(el);
      scrollDown();
    }
    function addBotMessage(text, sources, isError) {
      var el = document.createElement("div");
      el.className = "vr-msg bot" + (isError ? " err" : "");
      el.textContent = text;
      body.appendChild(el);
      if (!isError && sources && sources.length) {
        var det = document.createElement("details");
        det.className = "vr-sources";
        var sum = document.createElement("summary");
        sum.textContent = "Sources (" + sources.length + ")";
        det.appendChild(sum);
        sources.forEach(function (s) {
          var chip = document.createElement("span");
          chip.className = "vr-chip";
          chip.textContent = s;
          det.appendChild(chip);
        });
        body.appendChild(det);
      }
      scrollDown();
      return el;
    }
    function addThinking() {
      var el = document.createElement("div");
      el.className = "vr-msg bot";
      el.textContent = "…";
      body.appendChild(el);
      scrollDown();
      return el;
    }

    var busy = false;
    function setBusy(b) { busy = b; sendBtn.disabled = b; }

    function speak(text) {
      if (!("speechSynthesis" in window) || !text) return;
      try { speechSynthesis.cancel(); speechSynthesis.speak(new SpeechSynthesisUtterance(text)); } catch (e) {}
    }

    // Spoken answers only follow a spoken question (mic button) — typed chat stays silent
    // so an embedded widget never surprises a host page with audio on its own.
    function ask(question, viaVoice) {
      question = (question || "").trim();
      if (!question || busy) return;
      addUserMessage(question);
      input.value = "";
      var thinking = addThinking();
      setBusy(true);

      var url = CFG.base + "/widget-ask?tenant=" + encodeURIComponent(CFG.tenant);
      fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ question: question, session_id: sessionId })
      })
        .then(function (res) {
          if (!res.ok) throw new Error("HTTP " + res.status);
          return res.json();
        })
        .then(function (data) {
          thinking.remove();
          var answer = (data && (data.answer != null ? data.answer : data.output)) || "(empty response)";
          var sources = data && Array.isArray(data.sources) ? data.sources : [];
          addBotMessage(String(answer), sources);
          if (viaVoice) speak(String(answer));
        })
        .catch(function (err) {
          thinking.remove();
          addBotMessage("Sorry, I couldn't reach the assistant (" + err.message + ").", null, true);
        })
        .then(function () { setBusy(false); });
    }

    sendBtn.addEventListener("click", function () { ask(input.value, false); });
    input.addEventListener("keydown", function (e) { if (e.key === "Enter") ask(input.value, false); });

    var SR = window.SpeechRecognition || window.webkitSpeechRecognition;
    if (SR) {
      micBtn.hidden = false;
      var recognizing = false, rec = null;
      micBtn.addEventListener("click", function () {
        if (recognizing) { rec && rec.stop(); return; }
        rec = new SR();
        rec.lang = "en-US";
        rec.interimResults = false;
        rec.continuous = false;
        rec.maxAlternatives = 1;
        rec.onstart = function () { recognizing = true; micBtn.classList.add("live"); };
        rec.onerror = function () {};
        rec.onend = function () {
          recognizing = false;
          micBtn.classList.remove("live");
        };
        rec.onresult = function (ev) {
          var said = ev.results && ev.results[0] && ev.results[0][0] && ev.results[0][0].transcript;
          if (said) ask(said, true);
        };
        try { rec.start(); } catch (e) {}
      });
    }
  }

  if (document.body) mount();
  else document.addEventListener("DOMContentLoaded", mount);
})();
