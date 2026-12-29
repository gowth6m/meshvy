import Foundation

/// The phone client: one small page, served by `meshvy serve` itself so
/// there is nothing to install. Add it to the home screen and it opens like
/// an app. It holds no data until it is paired; every call it makes carries
/// the token, which it keeps in the browser's local storage.
enum PhoneApp {
    static func serve(_ request: HTTPRequest) -> HTTPResponse {
        guard request.method == "GET" || request.method == "HEAD" else { return .text("Method not allowed", status: 405) }
        switch request.path {
        case "/", "/index.html": return asset(html, "text/html; charset=utf-8")
        case "/app.js": return asset(script, "text/javascript; charset=utf-8")
        case "/app.css": return asset(style, "text/css; charset=utf-8")
        case "/manifest.webmanifest": return asset(manifest, "application/manifest+json")
        case "/icon.svg": return asset(icon, "image/svg+xml")
        default: return .text("Not found", status: 404)
        }
    }

    /// Scripts and styles only from this server, no inline code, no frames:
    /// a message an agent writes can't run in the page.
    static let contentSecurityPolicy = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; "
        + "img-src 'self' data:; manifest-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

    private static func asset(_ text: String, _ type: String) -> HTTPResponse {
        HTTPResponse(headers: ["Content-Type": type, "Content-Security-Policy": contentSecurityPolicy, "Cache-Control": "no-cache"],
                     body: Data(text.utf8))
    }

    static let html = #"""
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="theme-color" content="#FAF9F5" media="(prefers-color-scheme: light)">
    <meta name="theme-color" content="#262624" media="(prefers-color-scheme: dark)">
    <meta name="apple-mobile-web-app-capable" content="yes">
    <meta name="mobile-web-app-capable" content="yes">
    <meta name="apple-mobile-web-app-title" content="Meshvy">
    <meta name="robots" content="noindex">
    <title>Meshvy</title>
    <link rel="manifest" href="/manifest.webmanifest">
    <link rel="icon" href="/icon.svg" type="image/svg+xml">
    <link rel="stylesheet" href="/app.css">
    </head>
    <body>
    <header id="bar">
      <button id="back" class="icon" aria-label="Back" hidden>‹</button>
      <div id="titles"><div id="title">Meshvy</div><div id="subtitle"></div></div>
      <span id="live" class="dot" title="Live updates"></span>
    </header>
    <main id="view" aria-live="polite"></main>
    <script src="/app.js"></script>
    </body>
    </html>
    """#

    static let manifest = #"""
    {
      "name": "Meshvy",
      "short_name": "Meshvy",
      "start_url": "/#/",
      "display": "standalone",
      "background_color": "#FAF9F5",
      "theme_color": "#FAF9F5",
      "icons": [{ "src": "/icon.svg", "sizes": "any", "type": "image/svg+xml" }]
    }
    """#

    static let icon = #"""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><rect width="64" height="64" rx="14" fill="#262624"/><g fill="none" stroke="#D97757" stroke-width="4" stroke-linecap="round"><path d="M16 46V20l16 16 16-16v26"/></g></svg>
    """#

    static let style = #"""
    :root {
      --canvas: #FAF9F5; --surface: #FFFFFF; --raised: #F5F4ED; --text: #1F1E1D; --text2: #4A4945; --text3: #85837B;
      --line: #E3E0D6; --fill: rgba(31,30,29,.07); --clay: #D97757; --clayDeep: #C6613F; --amber: #A87A1F;
      --sage: #4F7D62; --rose: #C0434F; --sky: #3F6FAE;
      color-scheme: light dark;
    }
    @media (prefers-color-scheme: dark) {
      :root { --canvas: #262624; --surface: #30302E; --raised: #3A3937; --text: #ECEAE3; --text2: #B8B5AB; --text3: #8A877E;
        --line: #3E3D3A; --fill: rgba(245,244,239,.07); --amber: #D4A24C; --sage: #7FA88E; --rose: #E0707A; --sky: #7EA6D8; }
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: var(--canvas); color: var(--text);
      font: 16px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif; -webkit-text-size-adjust: 100%; }
    button, textarea, input { font: inherit; color: inherit; }
    #bar { position: sticky; top: 0; z-index: 2; display: flex; align-items: center; gap: 8px;
      padding: calc(env(safe-area-inset-top) + 10px) 14px 10px; background: color-mix(in srgb, var(--canvas) 88%, transparent);
      backdrop-filter: blur(16px); -webkit-backdrop-filter: blur(16px); border-bottom: 1px solid var(--line); }
    #titles { flex: 1; min-width: 0; }
    #title { font-weight: 650; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    #subtitle { font-size: 13px; color: var(--text3); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    #subtitle:empty { display: none; }
    .icon { border: 0; background: none; font-size: 30px; line-height: 1; padding: 0 8px 4px 0; color: var(--clay); }
    .dot { width: 8px; height: 8px; border-radius: 4px; background: var(--text3); flex: none; }
    .dot.on { background: var(--sage); }
    main { padding: 12px 14px calc(env(safe-area-inset-bottom) + 24px); max-width: 720px; margin: 0 auto; }
    h2 { font-size: 13px; text-transform: uppercase; letter-spacing: .04em; color: var(--text3); margin: 20px 4px 8px; font-weight: 600; }
    .card { background: var(--surface); border: 1px solid var(--line); border-radius: 14px; padding: 14px; margin-bottom: 10px; }
    .row { display: flex; align-items: center; gap: 10px; padding: 12px 14px; background: var(--surface); border: 1px solid var(--line);
      border-radius: 12px; margin-bottom: 8px; text-decoration: none; color: inherit; }
    .row .main { flex: 1; min-width: 0; }
    .row .name { font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .row .sub { font-size: 14px; color: var(--text3); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
    .badge { font-size: 12px; font-weight: 600; padding: 2px 8px; border-radius: 999px; background: var(--fill); color: var(--text2); white-space: nowrap; }
    .badge.waitingOnYou { background: color-mix(in srgb, var(--clay) 18%, transparent); color: var(--clayDeep); }
    .badge.working { background: color-mix(in srgb, var(--sky) 18%, transparent); color: var(--sky); }
    .badge.ready { background: color-mix(in srgb, var(--sage) 18%, transparent); color: var(--sage); }
    .where { font-size: 13px; color: var(--text3); margin-bottom: 4px; }
    .where a { color: inherit; }
    .question { font-weight: 650; font-size: 17px; margin-bottom: 6px; }
    .context { font-size: 14px; color: var(--text2); margin-bottom: 10px; display: -webkit-box; -webkit-line-clamp: 4; -webkit-box-orient: vertical; overflow: hidden; }
    .reason { font-size: 13px; color: var(--text3); margin-top: 8px; }
    .option { display: block; width: 100%; text-align: left; border: 1px solid var(--line); background: var(--raised); border-radius: 12px;
      padding: 11px 12px; margin-top: 8px; }
    .option.recommended { border-color: var(--clay); }
    .option .label { font-weight: 600; }
    .option .tag { font-size: 11px; font-weight: 700; color: var(--clay); text-transform: uppercase; letter-spacing: .04em; margin-left: 6px; }
    .option .consequence { font-size: 14px; color: var(--text2); margin-top: 2px; }
    .option.chosen { background: color-mix(in srgb, var(--clay) 14%, transparent); border-color: var(--clay); }
    .option:disabled { opacity: .75; }
    .empty { text-align: center; color: var(--text3); padding: 28px 10px; }
    .msg { margin: 12px 0; }
    .msg .who { font-size: 13px; color: var(--text3); margin-bottom: 2px; }
    .msg.person .bubble { background: var(--raised); border-radius: 14px; padding: 9px 12px; margin-left: 40px; }
    .msg.system .bubble, .msg.relay .bubble { color: var(--text3); font-size: 14px; }
    .msg.error .bubble { color: var(--rose); }
    .msg .queued { font-size: 12px; color: var(--amber); }
    .bubble p { margin: 0 0 8px; } .bubble p:last-child { margin: 0; }
    .bubble code { font: 13px ui-monospace, SFMono-Regular, Menlo, monospace; background: var(--fill); border-radius: 4px; padding: 1px 4px; }
    .bubble pre { background: var(--fill); padding: 10px; border-radius: 8px; overflow-x: auto; }
    .bubble pre code { background: none; padding: 0; }
    .bubble a { color: var(--clay); word-break: break-word; }
    .bubble ul { margin: 0 0 8px; padding-left: 20px; }
    .pill { display: inline-block; font-size: 12px; font-weight: 600; color: var(--text3); }
    .activity { font-size: 14px; color: var(--sky); margin: 10px 0; }
    .checklist { white-space: pre-wrap; font-size: 14px; color: var(--text2); }
    .composer { position: sticky; bottom: 0; background: var(--canvas); padding: 10px 0 calc(env(safe-area-inset-bottom) + 6px); }
    .composer textarea { width: 100%; min-height: 48px; max-height: 40vh; resize: vertical; border: 1px solid var(--line); border-radius: 14px;
      background: var(--surface); padding: 11px 12px; font-size: 16px; }
    .actions { display: flex; gap: 8px; margin-top: 8px; flex-wrap: wrap; }
    .btn { border: 1px solid var(--line); background: var(--surface); border-radius: 999px; padding: 8px 14px; font-weight: 600; }
    .btn.primary { background: var(--clay); border-color: var(--clay); color: #fff; }
    .btn.danger { color: var(--rose); }
    .spacer { flex: 1; }
    .notice { font-size: 14px; color: var(--rose); margin: 8px 4px; }
    .pair input { width: 100%; border: 1px solid var(--line); border-radius: 12px; background: var(--surface); padding: 11px 12px; margin: 10px 0; }
    """#

    static let script = #"""
    "use strict";
    (() => {
      const view = document.getElementById("view");
      const titleEl = document.getElementById("title");
      const subtitleEl = document.getElementById("subtitle");
      const backEl = document.getElementById("back");
      const liveEl = document.getElementById("live");
      const KEY = "meshvy.token";

      // Pairing: the link `meshvy serve` prints ends in #pair=TOKEN. A fragment
      // never reaches a server or a log, and it is dropped from the address bar.
      if (location.hash.startsWith("#pair=")) {
        localStorage.setItem(KEY, decodeURIComponent(location.hash.slice(6)));
        history.replaceState(null, "", "/#/");
      }
      const token = () => localStorage.getItem(KEY);

      // ---- helpers
      const el = (tag, attrs = {}, ...children) => {
        const node = document.createElement(tag);
        for (const [k, v] of Object.entries(attrs)) {
          if (k === "class") node.className = v;
          else if (k.startsWith("on")) node.addEventListener(k.slice(2), v);
          else if (v !== false && v != null) node.setAttribute(k, v === true ? "" : v);
        }
        for (const child of children.flat()) {
          if (child == null || child === false) continue;
          node.append(child.nodeType ? child : document.createTextNode(String(child)));
        }
        return node;
      };
      const esc = (s) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
      const ago = (iso) => {
        const s = Math.max(0, (Date.now() - new Date(iso)) / 1000);
        if (s < 60) return "now";
        if (s < 3600) return Math.floor(s / 60) + "m";
        if (s < 86400) return Math.floor(s / 3600) + "h";
        return Math.floor(s / 86400) + "d";
      };

      // A little Markdown, after escaping everything: paragraphs, lists, code,
      // bold, italics and http(s) links. Nothing an agent writes becomes HTML.
      function markdown(text) {
        const blocks = [];
        const parts = esc(text || "").split(/```[^\n]*\n?/);
        parts.forEach((part, i) => {
          if (i % 2 === 1) { blocks.push("<pre><code>" + part.replace(/\n$/, "") + "</code></pre>"); return; }
          for (const para of part.split(/\n{2,}/)) {
            if (!para.trim()) continue;
            const lines = para.split("\n");
            if (lines.every((l) => /^\s*([-*•]|\d+\.)\s+/.test(l))) {
              blocks.push("<ul>" + lines.map((l) => "<li>" + inline(l.replace(/^\s*([-*•]|\d+\.)\s+/, "")) + "</li>").join("") + "</ul>");
            } else {
              blocks.push("<p>" + lines.map((l) => inline(l.replace(/^#+\s+/, ""))).join("<br>") + "</p>");
            }
          }
        });
        return blocks.join("");
      }
      function inline(s) {
        return s
          .replace(/`([^`]+)`/g, "<code>$1</code>")
          .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
          .replace(/(^|[^*])\*([^*\s][^*]*)\*/g, "$1<em>$2</em>")
          .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2" target="_blank" rel="noopener noreferrer">$1</a>')
          .replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, '$1<a href="$2" target="_blank" rel="noopener noreferrer">$2</a>');
      }
      const md = (text) => { const div = el("div", { class: "bubble" }); div.innerHTML = markdown(text); return div; };

      async function api(path, options = {}) {
        const response = await fetch("/api/" + path, {
          ...options,
          headers: { "Authorization": "Bearer " + token(), ...(options.body ? { "Content-Type": "application/json" } : {}) },
        });
        if (response.status === 401) { localStorage.removeItem(KEY); showPair("This device isn't paired any more."); throw new Error("unpaired"); }
        const body = await response.json().catch(() => ({}));
        if (!response.ok) throw new Error(body.error || ("HTTP " + response.status));
        return body;
      }
      const post = (path, body = {}) => api(path, { method: "POST", body: JSON.stringify(body) });

      function header(title, subtitle, back) {
        titleEl.textContent = title;
        subtitleEl.textContent = subtitle || "";
        backEl.hidden = !back;
        backEl.onclick = () => { location.hash = back; };
        document.title = title === "Meshvy" ? "Meshvy" : title + " · Meshvy";
      }
      const notice = (error) => el("div", { class: "notice" }, String(error.message || error));

      // ---- pairing
      function showPair(why) {
        header("Pair with Meshvy");
        const input = el("input", { placeholder: "Paste the pairing link or token", autocomplete: "off", autocapitalize: "off" });
        view.replaceChildren(el("div", { class: "card pair" },
          why ? el("p", {}, why) : null,
          el("p", {}, "Open the link that ", el("code", {}, "meshvy serve"), " printed on this phone, or paste it here."),
          input,
          el("button", { class: "btn primary", onclick: () => {
            const value = input.value.trim();
            const match = value.match(/#pair=([^\s&]+)/);
            const t = match ? match[1] : value;
            if (t.length < 32) return;
            localStorage.setItem(KEY, t);
            location.hash = "#/";
            route();
            connect();
          } }, "Pair")));
      }

      // ---- cards
      function decisionCard(card, opts) {
        // card: {question, options, recommended, reason, chosen, merges}; opts: {project, conversation, message, where, context}
        const box = el("div", { class: "card" });
        if (opts.where) box.append(opts.where);
        box.append(el("div", { class: "question" }, card.question));
        if (opts.context) box.append(el("div", { class: "context" }, opts.context));
        const buttons = card.options.map((option, index) => {
          const chosen = card.chosen === index;
          const b = el("button", {
            class: "option" + (index === card.recommended && card.chosen == null ? " recommended" : "") + (chosen ? " chosen" : ""),
            disabled: card.chosen != null,
            onclick: async () => {
              if (index === 0 && card.merges && !confirm("This merges " + card.merges + ". Merge it?")) return;
              buttons.forEach((x) => (x.disabled = true));
              try {
                await post(`projects/${enc(opts.project)}/conversations/${enc(opts.conversation)}/decisions/${enc(opts.message)}/answer`, { option: index });
                route();
              } catch (e) { buttons.forEach((x) => (x.disabled = false)); box.append(notice(e)); }
            },
          },
            el("div", {}, el("span", { class: "label" }, option.label),
              index === card.recommended && card.chosen == null ? el("span", { class: "tag" }, "Recommended") : null,
              chosen ? el("span", { class: "tag" }, "Chosen") : null),
            option.consequence ? el("div", { class: "consequence" }, option.consequence) : null);
          return b;
        });
        box.append(...buttons);
        if (card.reason && card.chosen == null) box.append(el("div", { class: "reason" }, "Why: " + card.reason));
        return box;
      }
      const enc = encodeURIComponent;
      const stateBadge = (state, title) => el("span", { class: "badge " + state }, title);

      // ---- views
      async function home() {
        header("Meshvy", "", null);
        const [waiting, projects] = await Promise.all([api("waiting"), api("projects")]);
        const nodes = [el("h2", {}, waiting.length ? `Waiting on you · ${waiting.length}` : "Waiting on you")];
        if (!waiting.length) nodes.push(el("div", { class: "empty" }, "Nothing needs you right now."));
        for (const card of waiting) {
          nodes.push(decisionCard({ ...card, chosen: null }, {
            project: card.project, conversation: card.conversation, message: card.message, context: card.context,
            where: el("div", { class: "where" }, el("a", { href: `#/p/${enc(card.project)}/c/${enc(card.conversation)}` },
              card.projectName + " · " + card.conversationTitle), " · " + ago(card.at)),
          }));
        }
        nodes.push(el("h2", {}, "Projects"));
        if (!projects.length) nodes.push(el("div", { class: "empty" }, "No projects yet. Make one in the Meshvy app."));
        for (const p of projects) {
          const sub = [p.waiting ? `${p.waiting} waiting` : null, p.working ? `${p.working} working` : null].filter(Boolean).join(" · ") || (p.archived ? "Archived" : "Idle");
          nodes.push(el("a", { class: "row", href: `#/p/${enc(p.id)}` },
            el("div", { class: "main" }, el("div", { class: "name" }, p.name), el("div", { class: "sub" }, sub)),
            el("span", { class: "pill" }, ago(p.lastActivity))));
        }
        view.replaceChildren(...nodes);
      }

      async function project(id) {
        const p = await api(`projects/${enc(id)}`);
        header(p.name, p.goal, "#/");
        const order = ["waitingOnYou", "working", "ready", "idle", "resolved"];
        const chat = p.conversations.find((c) => c.isCoordinator);
        const threads = p.conversations.filter((c) => !c.isCoordinator)
          .sort((a, b) => order.indexOf(a.state) - order.indexOf(b.state) || new Date(b.lastActivity) - new Date(a.lastActivity));
        const row = (c) => el("a", { class: "row", href: `#/p/${enc(id)}/c/${enc(c.id)}` },
          el("div", { class: "main" }, el("div", { class: "name" }, c.title), el("div", { class: "sub" }, c.preview || c.model)),
          stateBadge(c.state, c.stateTitle));
        const task = el("textarea", { placeholder: "Start a thread: say what it should do", rows: 2 });
        const startBox = el("div", { class: "composer" }, task, el("div", { class: "actions" }, el("span", { class: "spacer" }),
          el("button", { class: "btn primary", onclick: async (event) => {
            if (!task.value.trim()) return;
            event.target.disabled = true;
            try {
              const created = await post(`projects/${enc(id)}/threads`, { task: task.value });
              location.hash = `#/p/${enc(id)}/c/${enc(created.summary.id)}`;
            } catch (e) { startBox.append(notice(e)); event.target.disabled = false; }
          } }, "Start thread")));
        view.replaceChildren(
          el("h2", {}, "Project chat"), chat ? row(chat) : null,
          el("h2", {}, `Threads · ${threads.length}`),
          threads.length ? threads.map(row) : el("div", { class: "empty" }, "No threads yet."),
          startBox);
      }

      let drafts = {};
      async function conversation(pid, cid) {
        const c = await api(`projects/${enc(pid)}/conversations/${enc(cid)}`);
        const s = c.summary;
        header(s.title, c.projectName + " · " + s.stateTitle, `#/p/${enc(pid)}`);
        const key = pid + "/" + cid;
        const nodes = [];
        if (c.checklist) nodes.push(el("details", { class: "card" }, el("summary", {}, "Checklist"), el("div", { class: "checklist" }, c.checklist)));
        if (!c.messages.length) nodes.push(el("div", { class: "empty" }, "No messages yet."));
        for (const m of c.messages) {
          if (m.kind === "decision" && m.decision) {
            if (m.text && m.text !== m.decision.question) nodes.push(message(m));
            nodes.push(decisionCard(m.decision, { project: pid, conversation: cid, message: m.id, where: el("div", { class: "where" }, m.authorLabel + " · " + ago(m.at)) }));
          } else if (m.kind === "threadStarted") {
            nodes.push(el("div", { class: "msg system" }, el("a", { class: "bubble", href: `#/p/${enc(pid)}/c/${enc(m.threadID)}` }, "Started thread: " + m.text)));
          } else {
            nodes.push(message(m));
          }
        }
        if (c.activity && s.state === "working") nodes.push(el("div", { class: "activity" }, c.activity + "…"));
        const box = el("textarea", { placeholder: s.isCoordinator ? "Message the coordinator" : "Reply in this thread", rows: 2 });
        box.value = drafts[key] || "";
        box.addEventListener("input", () => { drafts[key] = box.value; });
        const send = el("button", { class: "btn primary", onclick: async () => {
          const text = box.value.trim();
          if (!text) return;
          send.disabled = true;
          try { await post(`projects/${enc(pid)}/conversations/${enc(cid)}/messages`, { text }); drafts[key] = ""; await route(); }
          catch (e) { composer.append(notice(e)); send.disabled = false; }
        } }, "Send");
        const action = (label, path, cls = "btn") => el("button", { class: cls, onclick: async () => {
          try { await post(`projects/${enc(pid)}/conversations/${enc(cid)}/${path}`); route(); } catch (e) { composer.append(notice(e)); }
        } }, label);
        const composer = el("div", { class: "composer" }, box, el("div", { class: "actions" },
          s.state === "working" ? action("Stop", "stop", "btn danger") : null,
          c.canRetry ? action("Retry", "retry") : null,
          !s.isCoordinator && s.state !== "resolved" ? action("Resolve", "resolve") : null,
          s.state === "resolved" ? action("Reopen", "reopen") : null,
          el("span", { class: "spacer" }), send));
        nodes.push(composer);
        const atBottom = window.innerHeight + window.scrollY >= document.body.scrollHeight - 80;
        const focused = document.activeElement && document.activeElement.tagName === "TEXTAREA";
        view.replaceChildren(...nodes);
        if (focused) box.focus();
        if (atBottom || firstRender) window.scrollTo(0, document.body.scrollHeight);
      }
      function message(m) {
        return el("div", { class: "msg " + m.author + (m.kind === "error" ? " error" : "") + (m.kind === "relay" ? " relay" : "") },
          m.author === "person" ? null : el("div", { class: "who" }, m.authorLabel + " · " + ago(m.at)),
          md(m.text),
          m.queued ? el("div", { class: "queued" }, "Queued: sent when the current turn ends") : null);
      }

      // ---- routing
      let current = "";
      let firstRender = true;
      let rendering = null;
      async function route() {
        if (!token()) { showPair(); return; }
        const hash = location.hash || "#/";
        firstRender = hash !== current;
        current = hash;
        const parts = hash.replace(/^#\/?/, "").split("/").map(decodeURIComponent);
        const run = async () => {
          try {
            if (parts[0] === "p" && parts[2] === "c") await conversation(parts[1], parts[3]);
            else if (parts[0] === "p" && parts[1]) await project(parts[1]);
            else await home();
          } catch (e) {
            if (e.message !== "unpaired") view.replaceChildren(notice(e));
          }
        };
        rendering = run();
        return rendering;
      }
      window.addEventListener("hashchange", route);

      // Live updates: a streamed fetch, since EventSource can't send the token.
      let refreshTimer = null;
      function changed(event) {
        const parts = current.replace(/^#\/?/, "").split("/").map(decodeURIComponent);
        const relevant = parts[0] !== "p" || (parts[1] === event.project && (parts[2] !== "c" || parts[3] === event.conversation));
        if (!relevant) return;
        clearTimeout(refreshTimer);
        refreshTimer = setTimeout(() => { if (!document.activeElement || document.activeElement.tagName !== "TEXTAREA" || parts[2] === "c") route(); }, 350);
      }
      let streaming = null;
      async function connect(delay = 1000) {
        if (!token() || streaming) return;
        const controller = new AbortController();
        streaming = controller;
        try {
          const response = await fetch("/api/events", { headers: { "Authorization": "Bearer " + token() }, signal: controller.signal });
          if (response.status === 401) { localStorage.removeItem(KEY); showPair("This device isn't paired any more."); streaming = null; return; }
          if (!response.ok || !response.body) throw new Error("stream " + response.status);
          liveEl.classList.add("on");
          delay = 1000;
          const reader = response.body.getReader();
          const decoder = new TextDecoder();
          let buffer = "";
          for (;;) {
            const { value, done } = await reader.read();
            if (done) break;
            buffer += decoder.decode(value, { stream: true });
            let cut;
            while ((cut = buffer.indexOf("\n\n")) >= 0) {
              const chunk = buffer.slice(0, cut);
              buffer = buffer.slice(cut + 2);
              const name = (chunk.match(/^event: (.*)$/m) || [])[1];
              const data = chunk.split("\n").filter((l) => l.startsWith("data: ")).map((l) => l.slice(6)).join("\n");
              if (name === "change") { try { changed(JSON.parse(data)); } catch (_) {} }
            }
          }
        } catch (_) { /* dropped: retry below */ }
        liveEl.classList.remove("on");
        streaming = null;
        if (document.visibilityState === "visible") setTimeout(() => connect(Math.min(delay * 2, 30000)), delay);
      }
      document.addEventListener("visibilitychange", () => {
        if (document.visibilityState === "visible") { route(); connect(); }
        else if (streaming) { streaming.abort(); }
      });

      route();
      connect();
    })();
    """#
}
