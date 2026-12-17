/// 원격 접속(실험실) 웹 화면. 글은 모두 textContent 로만 넣는다 (세션 이름·터미널 출력에 HTML 이 있어도 실행되지 않게)
enum RemotePage {
    static let manifest = ##"{"name":"Claude Hub","short_name":"Claude Hub","id":"%BASE%/","start_url":"%BASE%/","scope":"%BASE%/","display":"standalone","background_color":"#1c1c1f","theme_color":"#1c1c1f","icons":[{"src":"%BASE%/icon-192.png","sizes":"192x192","type":"image/png"},{"src":"%BASE%/icon-512.png","sizes":"512x512","type":"image/png"}]}"##
    // maskable 아이콘은 넣지 않는다: 삼성 인터넷이 그 아이콘(꽉 찬 정사각형)을 시작 화면에 그대로 써서 네모나게 나온다

    /// 서비스 워커: 푸시를 받아 알림을 띄우고, 누르면 그 세션을 연다.
    /// Mac 에 닿지 못하면(Tailscale 꺼짐·Mac 잠자기) 브라우저 오류 대신 안내 화면을 보여 주고, 다시 시도하면 가려던 세션으로 간다.
    /// 화면은 저장해 두지 않는다 (늘 Mac 에서 받는다)
    static let serviceWorker = #"""
    const OFFLINE = `<!doctype html><html lang="ko"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="theme-color" content="#1c1c1f"><title>Claude Hub</title>
    <style>
    :root { color-scheme: light dark; }
    body { margin: 0; min-height: 100vh; display: grid; place-items: center; font: 16px/1.5 -apple-system, system-ui, sans-serif;
           background: #1c1c1f; color: #eee; padding: env(safe-area-inset-top) 24px env(safe-area-inset-bottom); box-sizing: border-box; }
    @media (prefers-color-scheme: light) { body { background: #f5f5f7; color: #1d1d1f; } li { color: #555 !important; } }
    main { max-width: 360px; text-align: center; }
    h1 { font-size: 20px; margin: 0 0 8px; }
    ul { text-align: left; padding-left: 20px; margin: 16px 0 24px; } li { color: #aaa; margin: 4px 0; }
    button { font: inherit; font-weight: 600; border: 0; border-radius: 10px; padding: 12px 28px; background: #d9683f; color: #fff; }
    small { display: block; margin-top: 14px; color: #888; }
    </style></head><body><main>
    <h1>Mac 에 연결할 수 없어요</h1>
    <div>연결되면 보려던 세션으로 바로 들어가요.</div>
    <ul><li>폰의 Tailscale 이 켜져 있는지</li><li>Mac 이 잠자기 상태가 아닌지</li><li>Mac 에서 Claude Hub 가 켜져 있는지</li></ul>
    <button onclick="location.reload()">다시 시도</button>
    <small>이 화면은 기기에 저장해 둔 안내예요.</small>
    </main><script>
    navigator.serviceWorker.addEventListener('message', e => { if (e.data && e.data.open) { location.hash = 's=' + e.data.open; location.reload(); } });
    </script></body></html>`;

    self.addEventListener('install', () => self.skipWaiting());
    self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));

    // 화면 이동만 받는다. 10초 안에 Mac 에 닿지 못하면 안내 화면
    self.addEventListener('fetch', e => {
      if (e.request.mode !== 'navigate') return;
      e.respondWith(Promise.race([
        fetch(e.request),
        new Promise((_, no) => setTimeout(() => no(new Error('timeout')), 10000)),
      ]).catch(() => new Response(OFFLINE, { headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' } })));
    });

    self.addEventListener('push', e => {
      let d = {};
      try { d = e.data ? e.data.json() : {}; } catch {}
      e.waitUntil(self.registration.showNotification(d.title || 'Claude Hub', {
        body: d.body || '', tag: d.tag || undefined, renotify: !!d.tag,
        icon: self.registration.scope + 'icon-192.png', data: { url: d.url || '' },
      }));
    });

    // 알림을 누르면: 열린 화면이 있으면 그 화면에서 세션을 열고, 없으면 세션 주소로 새로 연다
    self.addEventListener('notificationclick', e => {
      e.notification.close();
      const hash = (e.notification.data && e.notification.data.url) || '';
      const id = hash.startsWith('s=') ? hash.slice(2) : '';
      e.waitUntil((async () => {
        const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
        const win = wins.find(c => c.url.startsWith(self.registration.scope));
        if (win) { await win.focus(); if (id) win.postMessage({ open: id }); return; }
        await self.clients.openWindow(self.registration.scope + (hash ? '#' + hash : ''));
      })());
    });
    """#

    static let html = #"""
    <!doctype html>
    <html lang="ko">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content">
    <meta name="theme-color" content="#1c1c1f">
    <title>Claude Hub</title>
    <link rel="manifest" href="%BASE%/manifest.webmanifest">
    <link rel="apple-touch-icon" href="%BASE%/apple-touch-icon.png">
    <meta name="apple-mobile-web-app-title" content="Claude Hub">
    %SPLASH%
    <link rel="stylesheet" href="%BASE%/app.css">
    <script src="%BASE%/theme.js"></script>
    </head>
    <body>
    <main id="pair" hidden>
      <h1>Claude Hub</h1>
      <p id="pair-text"></p>
      <input id="pair-code" maxlength="12" inputmode="numeric" autocomplete="off" placeholder="0000 0000" aria-label="등록 코드" hidden>
      <input id="pair-name" maxlength="40" autocomplete="off" placeholder="기기 이름 (예: 거실 맥북)" aria-label="기기 이름">
      <button id="pair-go" class="primary">이 기기 등록</button>
      <div id="pair-number" aria-live="polite"></div>
    </main>
    <main id="install" hidden>
      <img id="install-icon" src="%BASE%/icon-192.png" alt="">
      <h1>Claude Hub</h1>
      <p><b>폰에서는 설치한 앱으로 써요</b></p>
      <p id="install-text"></p>
      <button id="install-go" class="primary" hidden>앱 설치</button>
      <small id="install-note"></small>
      <button id="install-perm" hidden>알림 먼저 허용하기</button>
      <small id="install-perm-note" hidden>웹앱에서 알림 허용 창이 안 뜰 때, 여기서 허용해 두면 웹앱에서 바로 켤 수 있어요.</small>
    </main>
    <div id="app" hidden>
      <nav id="side">
        <header><button class="sidet" aria-label="사이드 메뉴 접기·펴기" title="사이드 메뉴 접기·펴기 (⌃⌘S)"></button><b>Claude Hub</b><span id="conn"></span><button id="theme" aria-label="화면 모드"></button></header>
        <div id="chips"></div>
        <div id="top"></div>
        <input id="find" type="search" placeholder="세션 찾기" aria-label="세션 찾기">
        <div id="lists"></div>
        <div id="push"></div>
      </nav>
      <section id="work">
        <header>
          <button id="back" class="back" aria-label="목록">‹</button>
          <button class="sidet" aria-label="사이드 메뉴 접기·펴기" title="사이드 메뉴 접기·펴기 (⌃⌘S)"></button>
          <div id="title"></div>
          <button id="subbtn" hidden title="이 세션이 띄운 서브에이전트"></button>
          <button id="fit" title="터미널 크기를 이 화면에 맞춰요. Mac 화면도 같이 바뀌어요.">여기에 맞추기</button>
          <button id="smaller" aria-label="글자 작게">A−</button>
          <button id="bigger" aria-label="글자 크게">A+</button>
        </header>
        <div id="panes" class="seg"><button data-p="term">터미널</button><button data-p="conv">대화</button><button data-p="git">Git</button></div>
        <div id="child" hidden><span id="child-msg"></span><button id="child-parent">지휘 세션 보기</button><button id="child-manual"></button></div>
        <div id="term"><div id="screen"></div></div>
        <div id="wconv-wrap" hidden><div id="wconv" class="conv"></div></div>
        <div id="wgit" hidden>
          <div id="grepos-pane">
            <header><b>저장소</b><small id="gcount"></small><button id="grescan" title="저장소 다시 찾기">↻</button></header>
            <div id="grepos"></div>
          </div>
          <div id="gmain">
            <header id="ghead">
              <button id="gback" aria-label="저장소 목록">‹</button>
              <div id="gtitle"><b id="gname"></b><small id="gbranch"></small></div>
              <div class="seg" id="gtabs"><button data-g="changes">변경</button><button data-g="branches">브랜치</button><button data-g="log">로그</button></div>
              <button id="grefresh" title="다시 읽기">↻</button>
            </header>
            <div id="gbody"></div>
          </div>
        </div>
        <div id="subp" hidden>
          <header><b>서브에이전트</b><small id="subcount"></small><button id="subx" aria-label="숨기기">✕</button></header>
          <div id="sublist"></div>
          <div id="subfeed"></div>
        </div>
        <div id="stat" hidden><div id="stat-items"></div><div id="stat-arts"></div></div>
        <div id="ended" hidden><span>세션이 종료됐어요.</span><button id="reopen" class="primary">다시 열기</button></div>
        <div id="keys"></div>
        <form id="form">
          <textarea id="input" rows="1" placeholder="입력할 내용" autocapitalize="off" autocomplete="off" spellcheck="false" aria-label="입력할 내용"></textarea>
          <button class="primary">보내기</button>
        </form>
      </section>
      <section id="browse">
        <div id="blist-pane">
          <header>
            <button class="back" aria-label="목록">‹</button>
            <button class="sidet" aria-label="사이드 메뉴 접기·펴기" title="사이드 메뉴 접기·펴기 (⌃⌘S)"></button>
            <b id="btitle"></b><small id="bcount"></small>
            <button id="bsort" hidden></button>
          </header>
          <div id="blist"></div>
        </div>
        <div id="conv-pane">
          <header id="conv-head"><button id="conv-back" aria-label="목록">‹</button><button class="sidet" aria-label="사이드 메뉴 접기·펴기" title="사이드 메뉴 접기·펴기 (⌃⌘S)"></button><b id="conv-title"></b></header>
          <div id="conv" class="conv"></div>
          <footer id="conv-bar">
            <span id="conv-cwd"></span><span id="conv-at"></span><code id="conv-id"></code><span id="conv-arts"></span>
            <button id="conv-resume" class="primary">이어서 열기</button>
          </footer>
        </div>
      </section>
      <div id="none">왼쪽에서 세션을 고르세요.</div>
    </div>
    <div id="toast" role="status" hidden></div>
    <script src="%BASE%/app.js" id="appjs" data-base="%BASE%"></script>
    </body>
    </html>
    """#

    /// 고른 화면 모드(시스템·라이트·다크)를 페이지를 그리기 전에 적용한다
    static let themeJS = #"""
    try { const t = localStorage.getItem('theme'); if (t === 'light' || t === 'dark') document.documentElement.dataset.theme = t; } catch {}
    """#

    static let css = #"""
    :root { color-scheme: dark; --bg:#1c1c1f; --side:#252528; --line:#3a3a3e; --text:#e6e6e8; --dim:#98989f; --blue:#0a84ff;
      --btn:#36363a; --sel:#46464b; --on:#1f4f86; --seg:#2c2c30; --segon:#55555b; --menu:#3a3a3e; --box:#2a2a2e; --toast:#48484d; --track:rgba(255,255,255,.14); --link:#5aa9ff; }
    /* 라이트: 기기 설정이 라이트이거나 직접 고른 경우. 터미널·대화·변경 내용은 Claude 출력 색에 맞춰 늘 어둡게 둔다 */
    :root[data-theme=light] { color-scheme:light; --bg:#ffffff; --side:#f2f2f5; --line:#d9d9de; --text:#1c1c1e; --dim:#6e6e73; --btn:#e6e6eb; --sel:#dcdce1; --on:#cfe3ff; --seg:#e6e6eb; --segon:#ffffff; --menu:#ffffff; --box:#f2f2f5; --toast:#e6e6eb; --track:rgba(0,0,0,.1); --link:#0066d6; }
    @media (prefers-color-scheme: light) { :root:not([data-theme=dark]) { color-scheme:light; --bg:#ffffff; --side:#f2f2f5; --line:#d9d9de; --text:#1c1c1e; --dim:#6e6e73; --btn:#e6e6eb; --sel:#dcdce1; --on:#cfe3ff; --seg:#e6e6eb; --segon:#ffffff; --menu:#ffffff; --box:#f2f2f5; --toast:#e6e6eb; --track:rgba(0,0,0,.1); --link:#0066d6; } }
    * { box-sizing: border-box; }
    [hidden] { display: none !important; }
    html, body { margin:0; height:100%; background:var(--bg); color:var(--text); font:15px/1.4 -apple-system, system-ui, sans-serif; overflow:hidden; overscroll-behavior:none; }
    /* iPad·iPhone 은 overflow:hidden 이어도 페이지를 밀어 올릴 수 있어 고정해 둔다 */
    body { position:fixed; inset:0; width:100%; }
    button, input, textarea { font:inherit; color:inherit; background:var(--btn); border:0; border-radius:8px; padding:8px 12px; }
    button { cursor:pointer; touch-action:manipulation; }
    button:active { opacity:.6; }
    button.primary { background:var(--blue); color:#fff; }
    button.on { background:var(--on); }
    :focus-visible { outline:2px solid var(--blue); outline-offset:-2px; }
    #pair, #install { max-width:360px; margin:15vh auto 0; padding:24px; display:flex; flex-direction:column; gap:14px; text-align:center; }
    #pair h1, #install h1 { margin:0; } #pair p, #install p { margin:0; color:var(--dim); } #install b { color:var(--text); }
    #install small { color:var(--dim); }
    #install-icon { width:96px; height:96px; align-self:center; }
    #pair-code { font:600 26px ui-monospace, monospace; letter-spacing:3px; text-align:center; }
    #pair-number { font:700 52px ui-monospace, monospace; letter-spacing:6px; }
    #app { display:grid; grid-template-columns:300px 1fr; position:relative; top:var(--top, 0px); height:var(--vh, 100dvh); padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left); }
    #side { background:var(--side); display:flex; flex-direction:column; min-height:0; border-right:1px solid var(--line); }
    #side header { display:flex; justify-content:space-between; align-items:center; padding:12px 14px 6px; }
    #conn { font-size:12px; color:var(--dim); flex:1; text-align:right; margin-right:8px; }
    #theme { padding:3px 9px; font-size:12px; }
    #find { margin:6px 12px; }
    #lists { overflow-y:auto; flex:1; padding:0 8px 16px; }
    #push { border-top:1px solid var(--line); padding:10px 14px max(12px, env(safe-area-inset-bottom)); font-size:13px; color:var(--dim); display:flex; flex-direction:column; gap:6px; }
    #push:empty { display:none; }
    #push b, #push .on { color:var(--text); }
    #push .row { display:flex; gap:6px; }
    #push button { padding:6px 12px; }
    #lists h2 { font-size:12px; color:var(--dim); margin:14px 6px 4px; font-weight:600; display:flex; justify-content:space-between; }
    #chips { display:flex; gap:6px; overflow-x:auto; padding:2px 12px 6px; scrollbar-width:none; }
    #chips button { padding:4px 11px; border-radius:14px; font-size:13px; flex:none; }
    #chips button.on { background:var(--blue); color:#fff; }
    #top { padding:0 14px; }
    #top:empty { display:none; }
    .acct { font-size:12px; color:var(--dim); overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .acct.out { color:#ff9f0a; }
    .usage { display:grid; grid-template-columns:34px 1fr auto 62px; gap:2px 6px; align-items:center; font-size:11px; margin:4px 0 6px; }
    .usage .bar { height:5px; border-radius:3px; background:var(--track); overflow:hidden; }
    .usage .bar i { display:block; height:100%; border-radius:3px; background:var(--blue); }
    .usage .bar i.mid { background:#ff9f0a; } .usage .bar i.high { background:#ff453a; }
    .usage .pct { text-align:right; font-variant-numeric:tabular-nums; } .usage .when { text-align:right; color:var(--dim); }
    .usage.none { display:block; color:#6e6e73; }
    .prof { display:grid; grid-template-columns:16px 18px 1fr auto; gap:0 4px; align-items:center; width:100%; background:none; padding:8px 6px 2px; text-align:left; }
    .prof b { font-weight:700; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
    .prof .n { font-size:12px; color:var(--dim); }
    .prof .acct { grid-column:3 / 5; }
    .prof-usage { padding:0 6px 4px 44px; }
    .chev { color:var(--dim); font-size:11px; display:inline-block; transition:transform .12s; width:14px; text-align:center; }
    .chev.open { transform:rotate(90deg); }
    .pic { display:inline-flex; } .pic .doc { width:17px; height:17px; }
    .ic .doc, .fi .doc { width:14px; height:14px; vertical-align:-2px; }
    .ind1 { padding-left:24px !important; } .ind2 { padding-left:40px !important; }
    .row { display:grid; grid-template-columns:10px 1fr auto; gap:2px 8px; align-items:center; width:100%; text-align:left; background:none; padding:7px 8px; border-radius:8px; }
    .row.sel { background:var(--sel); }
    .row b { font-weight:500; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .row small { color:var(--dim); font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .row .sub { grid-column:2 / 4; }
    .row .wait { grid-column:2 / 4; color:#ff9f0a; font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .nmw { display:flex; align-items:center; gap:5px; min-width:0; }
    .nmw b { min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .nmw .rc, .nmw .docw { flex:none; }
    .docw { display:inline-flex; vertical-align:-2px; color:var(--dim); }
    .doc { width:13px; height:13px; fill:none; stroke:currentColor; stroke-width:1.3; stroke-linejoin:round; stroke-linecap:round; }
    .prow.sel .docw { color:#d7e6ff; }
    .rc { color:#4da3ff; font-size:11px; margin-left:4px; }
    .dot { width:8px; height:8px; border-radius:50%; background:#77777c; }
    .ended .dot { opacity:.5; } .ended .state { color:var(--dim); }
    .working .dot { background:#30d158; } .waiting .dot { background:#ff9f0a; } .done .dot { background:#0a84ff; }
    .waiting .state { color:#ff9f0a; } .working .state { color:#30d158; } .done .state { color:#4da3ff; }
    .ic { color:var(--dim); font-size:12px; text-align:center; }
    .group { display:grid; grid-template-columns:16px 1fr auto; gap:4px; width:100%; background:none; padding:6px 6px; text-align:left; color:var(--dim); }
    .hist { display:grid; grid-template-columns:18px 1fr auto; gap:6px; align-items:center; width:100%; background:none; padding:7px 8px; text-align:left; border-radius:8px; }
    .hist.sel { background:var(--sel); }
    .hist small { color:var(--dim); font-size:12px; }
    .empty { color:var(--dim); font-size:12px; padding:6px 10px; }
    #work { display:none; flex-direction:column; min-width:0; min-height:0; position:relative; }
    /* 오케스트레이션: 지휘 칩, 연주 세션 자물쇠·프로필 칩, 연주 세션 배너 */
    .cchip { flex:none; font-size:11px; font-weight:700; color:#fff; background:#ff9f0a; padding:0 5px; border-radius:8px; line-height:16px; }
    .pchip { flex:none; font-size:11px; font-weight:700; color:var(--dim); border:1px solid var(--dim); padding:0 5px; border-radius:8px; line-height:14px; }
    .row .par { grid-column:2 / 4; color:#ff9f0a; font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    #child { display:flex; gap:8px; align-items:center; padding:6px 12px; background:rgba(255,159,10,.15); font-size:13px; }
    #child[hidden] { display:none; } #child span { flex:1; min-width:0; } #child button { padding:4px 10px; font-size:12px; white-space:nowrap; }
    /* 서브에이전트: 목록 줄, 상태 표시, 떠 있는 패널 */
    .subrow { display:grid; grid-template-columns:14px 1fr auto; gap:6px; align-items:center; width:100%; background:none; padding:2px 8px 2px 26px; font-size:12px; color:var(--dim); text-align:left; border-radius:6px; }
    .subrow.ind1 { padding-left:44px !important; } .subrow.ind2 { padding-left:60px !important; }
    .subrow b { font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .stime { font-size:12px; color:var(--dim); font-variant-numeric:tabular-nums; }
    .sic { display:inline-grid; place-items:center; width:12px; height:12px; font-size:11px; font-weight:700; }
    .sic.running::before { content:''; width:8px; height:8px; border:1.8px solid #ff9f0a; border-right-color:transparent; border-radius:50%; animation:spin .9s linear infinite; }
    .sic.done::before { content:'✓'; color:#30d158; } .sic.stopped::before { content:'!'; color:#ff9f0a; }
    @keyframes spin { to { transform:rotate(360deg); } }
    #subbtn { display:inline-flex; gap:6px; align-items:center; } #subbtn[hidden] { display:none; }
    #subbtn.on { box-shadow:inset 0 0 0 1px #ff9f0a; background:rgba(255,159,10,.18); }
    #subp { position:absolute; right:12px; top:92px; bottom:120px; width:400px; max-width:calc(100% - 24px); display:flex; flex-direction:column; background:var(--side); border:1px solid var(--line); border-radius:12px; box-shadow:0 8px 28px rgba(0,0,0,.35); z-index:5; overflow:hidden; }
    #subp[hidden] { display:none; }
    #subp header b { flex:1; } #subcount { color:var(--dim); font-size:12px; }
    #sublist { max-height:210px; overflow-y:auto; border-bottom:1px solid var(--line); flex:none; }
    .srow { display:grid; grid-template-columns:14px 1fr auto; gap:2px 8px; align-items:center; width:100%; text-align:left; background:none; padding:7px 12px; border-radius:0; }
    .srow.sel { background:var(--sel); box-shadow:inset 3px 0 #ff9f0a; }
    .srow b { font-weight:600; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .srow small { grid-column:2 / 4; color:var(--dim); font:12px ui-monospace, monospace; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    #subfeed { flex:1; overflow-y:auto; padding:8px 12px 12px; display:flex; flex-direction:column; gap:8px; font-size:14px; overscroll-behavior:contain; }
    .se { white-space:pre-wrap; word-break:break-word; }
    .se.task, .se.report { background:var(--box); border-left:3px solid #0a84ff; border-radius:8px; padding:8px; } .se.report { border-left-color:#30d158; }
    .se .lbl { display:block; font-size:11px; color:var(--dim); margin-bottom:3px; }
    .se.tool { font:12px ui-monospace, monospace; } .se.tool::before { content:'⏺ '; color:#ff9f0a; }
    .se.result { font:12px ui-monospace, monospace; color:var(--dim); padding-left:18px; max-height:4.2em; overflow:hidden; cursor:pointer; } .se.result.open { max-height:none; }
    #none { display:grid; place-items:center; color:var(--dim); }
    .term #work { display:flex; } .open #none { display:none; }
    #work header { display:flex; gap:6px; align-items:center; padding:6px 10px; border-bottom:1px solid var(--line); }
    #work header button { padding:6px 10px; font-size:13px; white-space:nowrap; }
    #title { flex:1; font-weight:600; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    #term { flex:1; overflow:auto; padding:8px; background:#1c1c1f; color:#e6e6e8; color-scheme:dark; overscroll-behavior:contain; -webkit-overflow-scrolling:touch; }
    #lists, #blist, .conv, #grepos, #gbody { overscroll-behavior:contain; }
    #chips, #keys, #stat-items { touch-action:pan-x pinch-zoom; }
    #term.alt { touch-action:pan-x pinch-zoom; }  /* 세로로 끄는 것은 직접 처리한다 */
    /* 설치한 앱(PWA)은 두 손가락 확대를 막는다 (브라우저 탭은 그대로 확대할 수 있다) */
    html.app, html.app * { touch-action:pan-x pan-y; }
    html.app #chips, html.app #keys, html.app #stat-items, html.app #term.alt { touch-action:pan-x; }
    #screen { font-family:"SF Mono", Menlo, "Roboto Mono", "Noto Sans Mono", ui-monospace, monospace; line-height:1.25; width:max-content; min-width:100%; font-variant-ligatures:none; }
    #screen > div { white-space:pre; height:1.25em; overflow:hidden; }
    #screen i { font-style:normal; display:inline-block; height:1.25em; vertical-align:top; text-align:center; overflow:visible; }
    #screen .n { width:1ch; } #screen .w { width:2ch; }
    #screen .g::before { content:''; display:inline-block; vertical-align:middle; margin-top:-.15em; background:currentColor; }
    #screen .g-dot::before { width:.55em; height:.55em; border-radius:50%; }
    #screen .g-sq::before { width:.5em; height:.5em; }
    #screen .g-pa::before { width:.5em; height:.55em; background:linear-gradient(90deg, currentColor 35%, transparent 35% 65%, currentColor 65%); }
    #screen .g-r::before, #screen .g-l::before { width:.5em; height:.6em; }
    #screen .g-u::before, #screen .g-d::before { width:.6em; height:.5em; }
    #screen .g-r::before { clip-path:polygon(0 0, 100% 50%, 0 100%); } #screen .g-l::before { clip-path:polygon(100% 0, 0 50%, 100% 100%); }
    #screen .g-u::before { clip-path:polygon(50% 0, 100% 100%, 0 100%); } #screen .g-d::before { clip-path:polygon(0 0, 100% 0, 50% 100%); }
    #screen .cur { position:relative; }
    #cursor { position:absolute; top:0; width:1ch; height:1.25em; background:#e6e6e8; opacity:.45; pointer-events:none; }
    #ended { display:flex; gap:12px; align-items:center; justify-content:space-between; padding:10px 14px; background:var(--btn); }
    #keys { display:flex; gap:6px; overflow-x:auto; padding:6px 10px; border-top:1px solid var(--line); scrollbar-width:none; }
    #keys button { padding:7px 12px; font-size:14px; flex:none; min-width:42px; }
    #form { display:flex; gap:8px; padding:2px 10px 10px; align-items:flex-end; }
    #input { flex:1; resize:none; font-size:16px; line-height:1.35; max-height:calc(3 * 1.35em + 16px); overflow-y:auto; min-width:0; }
    /* 최근·전체 세션 화면: 왼쪽 목록, 오른쪽 대화 (앱과 같은 배치) */
    #browse { display:none; grid-template-columns:minmax(240px, 30%) 1fr; min-width:0; min-height:0; }
    .browsing #browse { display:grid; } .browsing #none { display:none; }
    #blist-pane { display:flex; flex-direction:column; min-height:0; border-right:1px solid var(--line); }
    #blist-pane header, #conv-head { display:flex; gap:8px; align-items:center; padding:8px 12px; border-bottom:1px solid var(--line); min-height:45px; }
    #bcount { color:var(--dim); font-size:12px; flex:1; }
    #bsort { padding:4px 10px; font-size:12px; }
    #blist { overflow-y:auto; flex:1; padding:4px 6px 16px; }
    .prow { display:grid; grid-template-columns:auto 1fr auto; gap:1px 8px; align-items:center; width:100%; background:none; text-align:left; padding:6px 8px; border-radius:6px; }
    .prow.sel { background:#0a5fcc; color:#fff; } .prow.sel small { color:#d7e6ff; }
    .prow b { font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .prow small { color:var(--dim); font-size:12px; white-space:nowrap; }
    .prow .sub { grid-column:2 / 4; overflow:hidden; text-overflow:ellipsis; }
    .frow { display:grid; grid-template-columns:12px 18px 1fr auto; gap:5px; align-items:center; width:100%; background:none; text-align:left; padding:5px 8px; border-radius:6px; }
    .frow b { font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; direction:rtl; text-align:left; }
    .frow.own b { font-weight:600; } .frow .fi { color:var(--dim); } .frow.own .fi { color:var(--blue); }
    .frow small { color:#6e6e73; font-size:11px; }
    #conv-pane { display:flex; flex-direction:column; min-width:0; min-height:0; }
    #conv-head { display:none; }
    .conv { flex:1; overflow:auto; padding:16px; background:#1e1e1e; color-scheme:dark; font:13px/1.45 "SF Mono", Menlo, "Roboto Mono", ui-monospace, monospace; color:#e6e6e6; }
    .conv .msg { margin:0 0 12px; }
    .conv .u { background:rgba(255,255,255,.08); padding:4px 8px; white-space:pre-wrap; word-break:break-word; }
    .conv .u::before { content:'> '; color:#8c8c8c; }
    .conv .b { display:grid; grid-template-columns:auto minmax(0, 1fr); gap:8px; }
    .conv .b > .m { min-width:0; }
    .conv .bul { line-height:inherit; }
    .conv .dim { color:#8c8c8c; }
    .conv .err { color:#ff6b62; }
    .conv .tt b { font-weight:700; }
    .conv .tt { word-break:break-all; }
    .conv .out { display:grid; grid-template-columns:auto minmax(0, 1fr); gap:8px; color:#8c8c8c; }
    .conv .out .ln { white-space:pre; overflow:hidden; text-overflow:ellipsis; }
    .conv .diff { white-space:pre; overflow:hidden; text-overflow:ellipsis; color:#e6e6e6; }
    .conv .diff.add { background:rgb(33,92,41); } .conv .diff.del { background:rgb(115,31,31); }
    .conv .diff .no { color:#8c8c8c; }
    .conv a { color:#5aa9ff; }
    .conv .md > * { margin:0 0 8px; } .conv .md > :last-child { margin-bottom:0; }
    .conv .md p { white-space:pre-wrap; word-break:break-word; }
    .conv .md h1, .conv .md h2, .conv .md h3, .conv .md h4, .conv .md h5, .conv .md h6 { font-weight:700; margin:12px 0 8px; }
    .conv .md h1 { font-size:20px; } .conv .md h2 { font-size:17px; } .conv .md h3 { font-size:15px; } .conv .md h4, .conv .md h5, .conv .md h6 { font-size:14px; margin-top:8px; }
    .conv .md h1, .conv .md h2 { border-bottom:1px solid rgba(255,255,255,.15); padding-bottom:5px; }
    .conv .md code { color:#b0baf9; }
    .conv .md pre { background:rgba(255,255,255,.06); border-radius:6px; padding:10px; overflow-x:auto; margin:0 0 8px; }
    .conv .md pre code { color:inherit; }
    .conv .md ul { list-style:none; padding:0; margin:0 0 8px; }
    .conv .md li { display:grid; grid-template-columns:auto minmax(0, 1fr); gap:6px; margin-bottom:3px; }
    .conv .md li .mk { color:#8c8c8c; }
    .conv .md li .tx { white-space:pre-wrap; word-break:break-word; }
    .conv .md blockquote { margin:0 0 8px; padding-left:10px; border-left:3px solid rgba(255,255,255,.25); color:#a8a8a8; white-space:pre-wrap; }
    .conv .md hr { border:0; border-top:1px solid rgba(255,255,255,.15); }
    .conv .md .tbl { overflow-x:auto; margin:0 0 4px; }
    .conv .md table { border-collapse:separate; border-spacing:0; border:1px solid rgba(255,255,255,.15); border-radius:6px; overflow:hidden; }
    .conv .md th, .conv .md td { padding:6px 10px; text-align:left; vertical-align:top; border-top:1px solid rgba(255,255,255,.12); }
    .conv .md th { background:rgba(255,255,255,.08); font-weight:600; border-top:0; }
    .conv .md .box { border:1px solid rgba(255,255,255,.15); border-radius:6px; padding:10px; margin-bottom:4px; }
    .conv .copy { background:none; padding:0; color:#5aa9ff; font-size:12px; }
    .conv .sum { border-top:1px solid rgba(140,140,140,.4); padding-top:6px; color:#8c8c8c; }
    .conv .sum button { background:none; padding:0; color:#8c8c8c; }
    .conv .omit { color:#8c8c8c; text-align:center; margin-bottom:14px; }
    .conv .note { color:var(--dim); text-align:center; margin-top:30vh; font-family:-apple-system, system-ui, sans-serif; }
    /* 열린 세션: 터미널 / 대화 / Git */
    .seg { display:flex; gap:2px; background:var(--seg); border-radius:8px; padding:2px; }
    .seg button { background:none; padding:4px 14px; font-size:13px; border-radius:6px; }
    .seg button.on { background:var(--segon); }
    #panes { margin:6px auto; flex:none; }
    #wconv-wrap { flex:1; display:flex; flex-direction:column; min-height:0; }
    #wconv { flex:1; }
    /* 상태 막대: 항목은 좁으면 옆으로 밀어 보고, 아티팩트 메뉴는 잘리지 않게 따로 둔다 */
    #stat { display:flex; align-items:center; gap:12px; padding:0 12px; min-height:32px; border-top:1px solid var(--line); background:var(--side); font-size:13px; flex:none; }
    #stat[hidden] { display:none; }
    #stat-items { flex:1; min-width:0; display:flex; align-items:center; gap:16px; overflow-x:auto; white-space:nowrap; scrollbar-width:none; font-variant-numeric:tabular-nums; }
    #stat-items::-webkit-scrollbar { display:none; }
    #stat-items > * { flex:none; } #stat-items .dim { color:var(--dim); }
    #stat-items button { background:none; padding:4px 0; font-size:13px; }
    #stat-items .ch { color:#ff9f0a; } #stat-items .add { color:#30d158; } #stat-items .del { color:#ff453a; }
    #stat-items .ctx { display:inline-flex; align-items:center; gap:6px; }
    #stat-items .cbar { width:60px; height:6px; border-radius:3px; background:var(--track); overflow:hidden; }
    #stat-items .cbar i { display:block; height:100%; background:#0a84ff; }
    #stat-items .cbar i.mid { background:#ff9f0a; } #stat-items .cbar i.hi { background:#ff453a; }
    #stat-arts { flex:none; }
    /* 아티팩트 N ▾ */
    details.arts { position:relative; } details.arts summary { cursor:pointer; color:var(--dim); list-style:none; white-space:nowrap; }
    details.arts summary::-webkit-details-marker { display:none; }
    details.arts .menu { position:absolute; z-index:5; background:var(--menu); border:1px solid var(--line); border-radius:8px; padding:6px; min-width:240px; max-width:80vw; box-shadow:0 6px 20px rgba(0,0,0,.4); }
    details.arts .menu { bottom:26px; right:0; max-height:50vh; overflow-y:auto; }
    details.arts a { display:block; padding:6px 8px; color:var(--text); text-decoration:none; border-radius:5px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    details.arts a small { color:var(--dim); margin-left:6px; }
    details.arts button { width:100%; margin-top:4px; font-size:12px; padding:5px; }
    .prow .art { color:var(--dim); font-size:11px; margin-right:4px; white-space:nowrap; }
    .prow.sel .art { color:#d7e6ff; }
    #wgit { flex:1; display:grid; grid-template-columns:minmax(200px, 22%) 1fr; min-height:0; }
    #wgit[hidden], #wconv-wrap[hidden] { display:none !important; }
    #grepos-pane { display:flex; flex-direction:column; min-height:0; border-right:1px solid var(--line); }
    #grepos-pane header, #ghead { display:flex; gap:8px; align-items:center; padding:6px 10px; border-bottom:1px solid var(--line); min-height:40px; }
    #gcount { color:var(--dim); flex:1; font-size:12px; }
    #grescan, #grefresh, #gback { padding:3px 9px; font-size:13px; }
    #gback { display:none; }
    #grepos { overflow-y:auto; flex:1; padding:6px; }
    .grow { display:grid; grid-template-columns:16px 1fr auto; gap:1px 6px; align-items:center; width:100%; background:none; text-align:left; padding:5px 8px; border-radius:6px; }
    .grow.sel { background:rgba(10,132,255,.25); }
    .grow.dir { color:var(--dim); }
    .grow b { font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .grow small { grid-column:2 / 4; color:var(--dim); font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .grow .ch { color:#ff9f0a; font-size:12px; }
    #gmain { display:flex; flex-direction:column; min-width:0; min-height:0; }
    #gtitle { flex:1; min-width:0; display:flex; flex-direction:column; }
    #gtitle b, #gtitle small { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    #gtitle small { color:var(--dim); font-size:12px; }
    #gbody { flex:1; overflow:auto; padding:6px 10px 20px; }
    #gbody h3 { font-size:12px; color:var(--dim); margin:12px 4px 4px; font-weight:600; }
    .gitem { display:grid; grid-template-columns:18px 1fr auto; gap:1px 8px; align-items:center; width:100%; background:none; text-align:left; padding:6px 6px; border-radius:6px; }
    .gitem b { font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .gitem small { color:var(--dim); font-size:12px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .gitem .sub { grid-column:2 / 4; }
    .code { font:600 12px ui-monospace, monospace; text-align:center; }
    .code.M { color:#ff9f0a; } .code.A, .code.Q { color:#30d158; } .code.D, .code.U { color:#ff453a; } .code.R, .code.C { color:#4da3ff; }
    .glog { display:grid; grid-template-columns:auto 1fr auto; column-gap:8px; align-items:center; width:100%; height:44px; background:none; text-align:left; padding:0 6px 0 0; border-radius:0; }
    .glog svg { display:block; height:44px; grid-row:1 / 3; } .glog > div { min-width:0; }
    .glog b, .glog small { display:block; font-weight:400; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
    .glog.head b { font-weight:600; } .glog small { color:var(--dim); font-size:12px; }
    .ref { display:inline-block; font-size:11px; padding:0 6px; border-radius:8px; background:#2f4f7a; color:#cfe3ff; margin-right:4px; }
    .ref.head { background:#2f6b3c; color:#d9f7df; } .ref.tag { background:#6b5a2f; color:#fbefcf; }
    .hash { font:12px ui-monospace, monospace; color:var(--dim); }
    .gback2 { background:none; color:var(--link); padding:4px 2px; margin:4px 0; }
    .gmsg { white-space:pre-wrap; background:var(--box); border-radius:8px; padding:10px; margin:6px 0; font:13px ui-monospace, monospace; }
    .gempty { color:var(--dim); padding:20px; text-align:center; }
    .dtab { font:12px/1.4 "SF Mono", Menlo, ui-monospace, monospace; border-collapse:collapse; min-width:100%; background:#1e1e1e; color:#e6e6e6; }
    .dtab td { white-space:pre; padding:0 6px; vertical-align:top; }
    .dtab td.n { color:#7c7c82; text-align:right; user-select:none; }
    .dtab tr.add { background:rgb(33,92,41); } .dtab tr.del { background:rgb(115,31,31); }
    .dtab tr.h td { color:#7fb1ff; background:#252a35; padding-top:3px; padding-bottom:3px; } .dtab tr.m td { color:var(--dim); }
    #conv-bar { display:flex; gap:14px; align-items:center; padding:8px 14px; border-top:1px solid var(--line); color:var(--dim); font-size:13px; min-width:0; }
    #conv-bar span, #conv-bar code { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; min-width:0; }
    #conv-bar code { flex:1; font-size:12px; }
    #conv-bar #conv-arts { overflow:visible; flex:none; }  /* 메뉴가 잘리지 않게 */
    #conv-resume { flex:none; }
    .single #blist-pane { display:none; } .single #browse { grid-template-columns:1fr; }
    #toast { position:fixed; left:50%; bottom:130px; transform:translateX(-50%); background:var(--toast); padding:10px 16px; border-radius:10px; max-width:90vw; }
    .offscreen { position:fixed; left:-9999px; top:0; font-size:16px; }
    .back { display:none; }
    /* 사이드 메뉴 접기 (넓은 화면만. 좁은 화면은 목록과 세션을 한 화면씩 보여 준다) */
    .sidet { display:none; align-items:center; padding:4px 7px; background:none; color:var(--dim); flex:none; }
    .sidet .doc { width:18px; height:18px; }
    @media (min-width:761px) {
      #side header .sidet { display:inline-flex; margin-right:6px; }
      #side header { justify-content:flex-start; }
      .side-off.open #app { grid-template-columns:1fr; }
      .side-off.open #side { display:none; }
      .side-off #work .sidet, .side-off #blist-pane .sidet, .side-off #conv-head .sidet { display:inline-flex; }
      .side-off.single #conv-head { display:flex; } .side-off.single #conv-back { display:none; }
    }
    @media (max-width:760px) {
      #subp { left:8px; right:8px; width:auto; top:88px; bottom:8px; }
      #subbtn .sl { display:none; } #subbtn { padding:6px 8px; }
      #app { grid-template-columns:1fr; } #none { display:none; }
      .back, #back { display:block; font-size:18px !important; padding:4px 10px !important; }
      .open #side { display:none; }
      #browse { grid-template-columns:1fr !important; }
      .reading #blist-pane { display:none; }
      body:not(.reading) #conv-pane { display:none; }
      .reading #conv-head { display:flex; }
      #wgit { grid-template-columns:1fr; }
      #wgit:not(.gpick) #grepos-pane { display:none; } #wgit.gpick #gmain { display:none; }
      #gback { display:block; }
      #gtabs button { padding:4px 9px; }
      #conv-bar { flex-wrap:wrap; gap:4px 12px; } #conv-bar code { display:none; }
    }
    """#

    static let js = #"""
    'use strict';
    const $ = id => document.getElementById(id);
    // 주소의 경로 앞부분 ("" 또는 "/claude-hub")
    const BASE = $('appjs').dataset.base;
    // http 주소(Tailscale)에서는 브라우저가 clipboard 를 막아 예전 방식으로 복사한다
    async function copy(text) {
      if (navigator.clipboard) return navigator.clipboard.writeText(text);
      const t = document.createElement('textarea'); t.value = text; t.readOnly = true; t.className = 'offscreen';
      document.body.append(t); t.select(); t.setSelectionRange(0, text.length);
      const ok = document.execCommand('copy'); t.remove(); if (!ok) throw new Error('copy');
    }
    // 아이콘 (앱이 쓰는 SF Symbols 와 비슷한 모양). 글꼴에 없는 기호는 기기마다 다르게 보이거나 안 보여 SVG 로 그린다
    const ICONS = {
      doc: ['M4 1.5h5.5L13 5v9.5H4z', 'M9.5 1.5V5H13', 'M6 8h5M6 10h5M6 12h3'],
      person: ['M8 1.2a6.8 6.8 0 1 0 0 13.6A6.8 6.8 0 1 0 8 1.2z', 'M8 4a2.3 2.3 0 1 0 0 4.6A2.3 2.3 0 1 0 8 4z', 'M3.6 13.1c.7-1.9 2.4-2.9 4.4-2.9s3.7 1 4.4 2.9'],
      clock: ['M2.6 5.2a6.2 6.2 0 1 1-.7 3.6', 'M2.2 2.2v3.2h3.2', 'M8 4.8V8l2.3 1.6'],
      tray: ['M1.8 9.2 3.6 3h8.8l1.8 6.2v3.6H1.8z', 'M1.8 9.2h3.6c.2 1.3 1.2 2 2.6 2s2.4-.7 2.6-2h3.6', 'M5 5.2h6M4.5 7.2h7'],
      chat: ['M2 3h12v8.2H7.4L4.4 14v-2.8H2z'],
      lock: ['M4 7.2h8v6.6H4z', 'M5.6 7.2V5a2.4 2.4 0 0 1 4.8 0v2.2'],
      sidebar: ['M1.5 2.5h13v11h-13z', 'M6 2.5v11', 'M2.8 5h1.8M2.8 7h1.8'],
      folder: ['M1.6 3.4h4.6l1.4 1.8h6.8v7.6H1.6z'],
      branch: ['M4.5 5.4v5.2', 'M4.5 2.2a1.6 1.6 0 1 0 0 3.2 1.6 1.6 0 1 0 0-3.2zM4.5 10.6a1.6 1.6 0 1 0 0 3.2 1.6 1.6 0 1 0 0-3.2zM11.5 2.2a1.6 1.6 0 1 0 0 3.2 1.6 1.6 0 1 0 0-3.2z', 'M11.5 5.4c0 3-3 2.6-7 5'],
    };
    function icon(name, title) {
      const NS = 'http://www.w3.org/2000/svg', svg = document.createElementNS(NS, 'svg');
      svg.setAttribute('viewBox', '0 0 16 16'); svg.setAttribute('class', 'doc'); svg.setAttribute('aria-hidden', 'true');
      for (const d of ICONS[name]) {
        const p = document.createElementNS(NS, 'path'); p.setAttribute('d', d); svg.append(p);
      }
      const w = document.createElement('span'); w.className = 'docw'; if (title) w.title = title; w.append(svg); return w;
    }
    const docIcon = title => icon('doc', title);
    const icons = (cls, name) => { const w = icon(name); w.className = cls; return w; };
    const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
    // ── 사이드 메뉴 접기·펴기 (넓은 화면. 세션이나 목록을 연 동안만 접힌다). 이 기기에 기억한다
    function setSide(off) {
      document.body.classList.toggle('side-off', off);
      if (off) localStorage.setItem('sideOff', '1'); else localStorage.removeItem('sideOff');
      // 터미널 폭이 바뀌었으니 글자 크기와 맞춘 크기를 다시 정한다
      setTimeout(() => { scale(); if (own) sendFit(false); }, 60);
    }
    document.querySelectorAll('.sidet').forEach(b => { b.append(icons('pic', 'sidebar')); b.onclick = () => setSide(!document.body.classList.contains('side-off')); });
    if (localStorage.getItem('sideOff') === '1') document.body.classList.add('side-off');
    // iPad 의 사이드바 단축키와 같은 ⌃⌘S
    document.addEventListener('keydown', e => { if (e.ctrlKey && e.metaKey && e.code === 'KeyS') { e.preventDefault(); setSide(!document.body.classList.contains('side-off')); } });
    let ws = null, tabs = [], view = null, opening = null, retry = 0, own = false, zoom = 1;
    // '여기에 맞추기' 를 켜 둔 상태. 켜 두면 세션을 옮겨도 보고 있는 세션을 이 화면에 맞춘다
    // (맞춤 해제를 누르거나, 보고 있는 세션에 Mac 에서 입력하거나, 다른 기기가 가져가면 꺼진다)
    let fitOn = sessionStorage.getItem('fitOn') === '1';
    const setFitOn = on => { fitOn = on; on ? sessionStorage.setItem('fitOn', '1') : sessionStorage.removeItem('fitOn'); };
    // 사이드바 (앱과 같은 내용): 프로필·사용량·열린 세션·다른 터미널 세션·최근/전체 세션 개수
    let side = { profiles: [], tabs: [], ext: [], loaded: false, remaining: false, recentDays: 7 };
    let filter = localStorage.getItem('filter') || '';
    const store = k => new Set(JSON.parse(localStorage.getItem(k) || '[]'));
    const keep = (k, set) => localStorage.setItem(k, JSON.stringify([...set]));
    let closed = store('closed'), folders = new Set();
    // 최근·전체 세션 화면: { key, profile, all, recent(최근순), rows, sel, single }
    let browse = null, found = null, findTimer;
    // 열린 세션 화면: 터미널 / 대화 / Git (세션마다 마지막으로 본 탭을 기억)
    const panes = JSON.parse(localStorage.getItem('panes') || '{}');
    let pane = 'term', git = null;
    let subOpen = false, subSel = null, subWatch = '';
    let font = +localStorage.getItem('font') || (innerWidth <= 760 ? 12 : 13);
    let lines = new Map(), meta = null;

    const post = async (url, body) => {
      const r = await fetch(BASE + url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
      const j = await r.json().catch(() => ({}));
      if (!r.ok) throw new Error(j.error || '연결하지 못했어요.');
      return j;
    };
    const send = o => { if (ws && ws.readyState === 1) { ws.send(JSON.stringify(o)); return true; } toast('연결이 끊겼어요. 다시 연결하는 중이에요.'); return false; };
    let toastTimer;
    function toast(s) { $('toast').textContent = s; $('toast').hidden = false; clearTimeout(toastTimer); toastTimer = setTimeout(() => $('toast').hidden = true, 2500); }

    // ── 기기 등록
    function showPair(code) {
      $('app').hidden = true; $('pair').hidden = false;
      $('pair-code').hidden = !!code; $('pair-name').hidden = $('pair-go').hidden = false; $('pair-go').disabled = false;
      $('pair-text').textContent = code ? '이 기기를 등록하면 Mac 의 세션을 보고 조작할 수 있어요.'
        : '등록하지 않은 기기예요. Mac 의 Claude Hub → 원격 접속 → 등록하기를 누르고, 거기 나온 8자리 코드를 입력하세요.';
      if (!code) $('pair-code').focus();
      const ua = navigator.userAgent;
      $('pair-name').value = /iPad|Macintosh/.test(ua) && navigator.maxTouchPoints > 1 ? 'iPad' : /iPhone/.test(ua) ? 'iPhone' : /Android/.test(ua) ? 'Android' : /Macintosh/.test(ua) ? 'Mac' : /Windows/.test(ua) ? 'Windows' : '브라우저';
      // 코드 다음에는 이름을 고칠 수 있게 이름 칸으로 간다. 한글 조합을 끝내는 Enter(Safari 는 keyCode 229)로는 등록하지 않는다
      $('pair-code').onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); $('pair-name').focus(); $('pair-name').select(); } };
      $('pair-name').onkeydown = e => { if (e.key === 'Enter' && !e.isComposing && e.keyCode !== 229) $('pair-go').click(); };
      $('pair-go').onclick = async () => {
        $('pair-go').disabled = true;
        try {
          const p = await post('/api/pair', code ? { code, name: $('pair-name').value } : { typed: $('pair-code').value, name: $('pair-name').value });
          $('pair-code').hidden = $('pair-name').hidden = $('pair-go').hidden = true;
          $('pair-number').textContent = p.number;
          $('pair-text').textContent = 'Mac 에 같은 숫자가 보이면 허용을 눌러 주세요.';
          for (;;) {
            await new Promise(r => setTimeout(r, 1500));
            if ((await post('/api/pair/status', { request: p.request })).state === 'ok') break;
          }
          $('pair').hidden = true; start();
        } catch (e) { $('pair-number').textContent = ''; $('pair-text').textContent = e.message;
          // 주소로 연 등록은 한 번뿐이니, 안 되면 코드를 입력하게 한다
          code = null; $('pair-code').hidden = $('pair-name').hidden = $('pair-go').hidden = false; $('pair-go').disabled = false; $('pair-code').select(); }
      };
    }

    // ── 연결
    async function start() {
      let r;
      try { r = await fetch(BASE + '/api/me'); } catch { return again(); }
      if (r.status === 401) return showPair(null);
      if (!r.ok) return again();
      $('app').hidden = false;
      pushState();
      ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + BASE + '/ws');
      ws.onopen = () => {
        retry = 0; $('conn').textContent = '연결됨';
        ws.send(JSON.stringify({ t: 'vis', on: !document.hidden }));
        if (view) open(view, false);
        else if (browse && browse.single) send({ t: 'conv', id: browse.sel });
        else if (browse) { requestList(); if (browse.sel) send({ t: 'conv', id: browse.sel }); }
      };
      ws.onmessage = e => receive(JSON.parse(e.data));
      ws.onclose = again;
    }
    function again() { ws = null; $('conn').textContent = '다시 연결 중…'; setTimeout(start, Math.min(1000 * 2 ** retry++, 15000)); }

    function receive(m) {
      if (m.t === 'side') { sideChanged(m); }
      else if (m.t === 'list') {
        if (browse && m.key === browse.key) {
          // 전체 세션 폴더는 처음 열 때 앱에서 접어 둔 모양으로 (웹에서 바꾼 것은 저장하지 않는다)
          if (!browse.rows) folders = new Set(m.collapsed || []);
          browse.rows = m.rows; drawBrowse(); if (!browse.sel) pickFirst();
        }
      }
      else if (m.t === 'conv') { if (browse && m.id === browse.sel) conv(m); }
      else if (m.t === 'wconv') { if (m.id === view && pane === 'conv') { renderConv($('wconv'), m, true); } }
      else if (m.t === 'stat') { if (m.id === view) drawStat(m); }
      else if (m.t === 'git') gitReceived(m);
      else if (m.t === 'found') { if (m.q === $('find').value.trim()) { found = m.rows; drawSide(); } }
      else if (m.t === 'opened') { opening = null; open(m.id); }
      else if (m.t === 'error') toast(m.message);
      else if (m.t === 'term') term(m);
      else if (m.t === 'fit') fitted(m);
      else if (m.t === 'sub') subFeed(m);
    }

    // ── 사이드바
    const STATE = { working: '작업 중', waiting: '입력 필요', done: '완료', ended: '종료됨', idle: '' };
    function ago(t) { const s = Date.now() / 1000 - t; return s < 3600 ? Math.max(1, Math.floor(s / 60)) + '분 전' : s < 86400 ? Math.floor(s / 3600) + '시간 전' : Math.floor(s / 86400) + '일 전'; }
    function left(t) {
      const m = Math.max(0, Math.floor((t - Date.now() / 1000) / 60));
      if (m < 60) return m + '분 후';
      const h = Math.floor(m / 60);
      return h < 24 ? (m % 60 ? h + '시간 ' + (m % 60) + '분' : h + '시간 후') : Math.floor(h / 24) + '일 ' + (h % 24) + '시간';
    }
    const prof = id => side.profiles.find(p => p.id === id);
    function sideChanged(m) {
      const before = browse && prof(browse.profile);
      side = m; tabs = m.tabs;
      if (filter && !prof(filter)) filter = '';
      drawSide(); state();
      // 알림을 눌러 열었으면 그 세션으로 간다
      if (goto && tabs.length) { const id = goto; goto = null; goSession(id); }
      // 열어 둔 최근·전체 목록은 개수가 바뀌면 다시 받는다
      const now = browse && prof(browse.profile);
      if (browse && !browse.single && before && now && (before.recent !== now.recent || before.all !== now.all)) requestList();
    }
    function account(p) {
      if (p.login === false) return el('div', 'acct out', '로그인 안 됨');
      return p.account ? el('div', 'acct', p.account) : null;
    }
    function usage(p) {
      const u = p.usage || [];
      if (!u.length) return el('div', 'usage none', '사용량 정보 없음');
      const box = el('div', 'usage');
      for (const w of u) {
        const reset = w.resets <= Date.now() / 1000, used = reset ? 0 : Math.min(100, Math.max(0, w.used));
        const pct = side.remaining ? 100 - used : used;
        const bar = el('span', 'bar'), fill = el('i', used >= 90 ? 'high' : used >= 70 ? 'mid' : '');
        fill.style.width = pct + '%'; bar.append(fill);
        box.append(el('span', '', w.label), bar, el('span', 'pct', (side.remaining ? '남음 ' : '') + Math.round(pct) + '%'),
          el('span', 'when', reset ? '리셋됨' : left(w.resets)));
      }
      return box;
    }
    // 연주 세션은 지휘 세션의 프로필 아래에 모은다 (앱 사이드바와 같다)
    const tabOf = id => tabs.find(t => t.id === id);
    const groupProfile = t => (t.parent && tabOf(t.parent) || t).profile;
    // 연주 세션을 지휘 세션 바로 아래로 (지휘 세션이 목록에 없으면 제자리)
    function ordered(list) {
      const ids = new Set(list.map(t => t.id)), out = [];
      for (const t of list) if (!t.parent || !ids.has(t.parent)) { out.push(t); out.push(...list.filter(c => c.parent === t.id)); }
      return out;
    }
    function tabRow(t, cls, list) {
      const parent = t.parent && tabOf(t.parent), nested = !!(parent && list && list.includes(parent));
      if (nested) cls = cls === 'ind1' ? 'ind2' : 'ind1';
      const b = el('button', 'row ' + t.state + (t.id === view ? ' sel' : '') + (cls ? ' ' + cls : ''));
      const name = el('span', 'nmw');
      if (t.parent) { const l = icon('lock', t.locked ? '지휘 세션이 조종 중이라 읽기 전용이에요' : '지휘 세션이 연 연주 세션'); if (!t.locked) l.style.opacity = '.4'; name.append(l); }
      if (t.conductor) { const c = el('span', 'cchip', '지휘'); c.title = '지휘 세션: 연주 세션을 열어 일을 맡길 수 있어요'; name.append(c); }
      if (parent && parent.profile !== t.profile) { const pr = prof(t.profile); if (pr) name.append(el('span', 'pchip', pr.name)); }
      name.append(el('b', '', t.name));
      if (t.remote) name.append(el('span', 'rc', '((·))'));
      if (t.art) name.append(docIcon('아티팩트 ' + t.art + '개를 올린 세션'));
      b.append(el('span', 'dot'), name, el('small', 'state', STATE[t.state]), el('small', 'sub', t.cwd));
      if (parent && !nested) b.append(el('div', 'par', '↳ 지휘: ' + parent.name));
      if (t.waiting) b.append(el('div', 'wait', t.waiting));
      b.onclick = () => open(t.id); return b;
    }
    // 세션 줄과 그 아래 서브에이전트 줄 (누르면 세션을 열고 서브에이전트 패널에서 보여 준다)
    function tabRows(t, cls, list) {
      const row = tabRow(t, cls, list), out = [row];
      const ind = row.classList.contains('ind2') ? 'ind2' : row.classList.contains('ind1') ? 'ind1' : '';
      for (const a of t.subs || []) {
        const r = el('button', 'subrow' + (ind ? ' ' + ind : ''));
        r.append(el('span', 'sic ' + a.state), el('b', '', a.title), subClock(a));
        r.onclick = () => { if (view !== t.id) open(t.id); setPane('term'); subOpen = true; subSel = a.id; drawSub(); };
        out.push(r);
      }
      return out;
    }
    // 서브에이전트 걸린 시간: 진행 중이면 지금까지, 끝났으면 마지막 기록까지
    function subTime(a) {
      const s = Math.max(0, Math.floor((a.state === 'running' ? Date.now() / 1000 : a.updated) - a.started)), p = n => String(n).padStart(2, '0');
      return s >= 3600 ? Math.floor(s / 3600) + ':' + p(Math.floor(s % 3600 / 60)) + ':' + p(s % 60) : Math.floor(s / 60) + ':' + p(s % 60);
    }
    function subClock(a) {
      const e = el('span', 'stime', subTime(a));
      if (a.state === 'running') { e.dataset.start = a.started; }
      return e;
    }
    setInterval(() => document.querySelectorAll('.stime[data-start]').forEach(e => {
      e.textContent = subTime({ state: 'running', started: +e.dataset.start });
    }), 1000);
    function extRows(list, pid, cls) {
      const out = [];
      if (!list.length) return out;
      const key = 'ext:' + pid, isOpen = !closed.has(key);
      const g = el('button', 'group' + (cls ? ' ' + cls : ''));
      g.append(el('span', 'chev' + (isOpen ? ' open' : ''), '›'), el('span', '', '다른 터미널에서 실행 중'), el('small', '', String(list.length)));
      g.onclick = () => { isOpen ? closed.add(key) : closed.delete(key); keep('closed', closed); drawSide(); };
      out.push(g);
      if (isOpen) for (const x of list) {
        const b = el('button', 'row' + (cls ? ' ind2' : ''));
        b.append(el('span', 'ic', '›_'), el('b', '', x.name), el('small', 'state', x.busy ? '작업 중' : ''), el('small', 'sub', x.cwd));
        if (x.busy) b.classList.add('working');
        b.onclick = () => toast('다른 터미널에서 실행 중인 세션이에요. Mac 에서 앱으로 가져오면 열 수 있어요.');
        out.push(b);
      }
      return out;
    }
    function histRow(p, all, cls) {
      const key = (all ? 'all:' : 'recent:') + p.id;
      const b = el('button', 'hist' + (browse && !browse.single && browse.key === key ? ' sel' : '') + (cls ? ' ' + cls : ''));
      b.append(icons('ic', all ? 'tray' : 'clock'), el('span', '', all ? '전체 세션' : '최근 세션'),
        el('small', '', side.loaded ? String(all ? p.all : p.recent) : '…'));
      b.onclick = () => openBrowse(p.id, all);
      return b;
    }
    function drawChips() {
      const c = $('chips'); c.replaceChildren();
      if (side.profiles.length < 2) return;
      for (const [id, name] of [['', '전체'], ...side.profiles.map(p => [p.id, p.name])]) {
        const b = el('button', id === filter ? 'on' : '', name);
        b.onclick = () => { filter = id; localStorage.setItem('filter', id); drawSide(); };
        c.append(b);
      }
    }
    function drawSide() {
      drawChips();
      const L = $('lists'), top = $('top'), out = [];
      top.replaceChildren();
      const q = $('find').value.trim().toLowerCase();
      if (q) {
        // 찾기: 열린 세션과 지난 세션에서
        const hit = tabs.filter(t => (t.name + ' ' + t.cwd).toLowerCase().includes(q));
        out.push(el('h2', '', '열린 세션'), ...hit.map(t => tabRow(t)));
        if (!hit.length) out.push(el('div', 'empty', '없어요'));
        out.push(el('h2', '', '지난 세션'));
        if (!found) out.push(el('div', 'empty', '찾는 중…'));
        else if (!found.length) out.push(el('div', 'empty', '없어요'));
        else for (const r of found) {
          const b = el('button', 'row' + (browse && browse.single && browse.sel === r.id ? ' sel' : ''));
          b.append(icons('ic', 'chat'), el('b', '', r.name), el('small', 'state', ago(r.at)), el('small', 'sub', (r.profile ? r.profile + ' · ' : '') + r.cwd));
          b.onclick = () => openSingle(r.id);
          out.push(b);
        }
        L.replaceChildren(...out); return;
      }
      const tree = !filter && side.profiles.length > 1;
      if (tree) {
        for (const p of side.profiles) {
          const key = 'p:' + p.id, isOpen = !closed.has(key);
          const mine = ordered(tabs.filter(t => groupProfile(t) === p.id)), running = mine.filter(t => t.state !== 'ended').length;
          const h = el('button', 'prof');
          h.append(el('span', 'chev' + (isOpen ? ' open' : ''), '›'), icons('pic', 'person'), el('b', '', p.name), el('span', 'n', running ? String(running) : ''));
          const a = account(p); if (a) h.append(a);
          h.onclick = () => { isOpen ? closed.add(key) : closed.delete(key); keep('closed', closed); drawSide(); };
          const u = el('div', 'prof-usage'); u.append(usage(p));
          out.push(h, u);
          if (!isOpen) continue;
          out.push(...mine.flatMap(t => tabRows(t, 'ind1', mine)));
          out.push(...extRows(side.ext.filter(x => x.profile === p.id), p.id, 'ind1'));
          out.push(histRow(p, false, 'ind1'), histRow(p, true, 'ind1'));
        }
      } else {
        const p = prof(filter) || side.profiles.find(p => p.default) || side.profiles[0];
        if (p) { const a = account(p); if (a) top.append(a); top.append(usage(p)); }
        const mine = ordered(filter ? tabs.filter(t => groupProfile(t) === filter || t.profile === filter) : tabs);
        out.push(el('h2', '', '세션'), ...mine.flatMap(t => tabRows(t, '', mine)));
        if (!mine.length) out.push(el('div', 'empty', '열린 세션이 없어요'));
        const ext = filter ? side.ext.filter(x => x.profile === filter) : side.ext;
        if (ext.length) { out.push(el('h2', '', '다른 터미널에서 실행 중')); out.push(...extRows(ext, p ? p.id : '', '').slice(1)); }
        if (p) out.push(el('h2', '', '지난 세션'), histRow(p, false), histRow(p, true));
      }
      L.replaceChildren(...out);
    }
    $('find').oninput = () => {
      found = null; drawSide(); clearTimeout(findTimer);
      const q = $('find').value.trim();
      if (q) findTimer = setTimeout(() => send({ t: 'search', q }), 250);
    };

    // ── 최근·전체 세션 화면 (왼쪽 목록, 오른쪽 대화)
    function mode(m) {
      document.body.classList.toggle('open', !!m);
      document.body.classList.toggle('term', m === 'term');
      document.body.classList.toggle('browsing', m === 'browse');
    }
    function openBrowse(pid, all) {
      if (view) { view = null; send({ t: 'view', id: '' }); send({ t: 'follow', id: '' }); }
      const key = (all ? 'all:' : 'recent:') + pid;
      browse = { key, profile: pid, all, recent: localStorage.getItem('sortRecent') === '1', rows: null, sel: null, single: false };
      document.body.classList.remove('single', 'reading');
      mode('browse'); drawBrowse(); drawSide(); clearConv('읽는 중…'); requestList();
    }
    function openSingle(id) {
      if (view) { view = null; send({ t: 'view', id: '' }); send({ t: 'follow', id: '' }); }
      browse = { key: 'one:' + id, single: true, rows: [], sel: id };
      document.body.classList.add('single', 'reading');
      mode('browse'); drawSide(); clearConv('읽는 중…'); send({ t: 'conv', id });
    }
    function requestList() { if (browse && !browse.single) send({ t: 'list', key: browse.key, profile: browse.profile, all: browse.all, recent: browse.recent }); }
    function pickFirst() { const r = (browse.rows || []).find(r => r.id); if (r && innerWidth > 760) select(r.id); else if (!r) clearConv(side.loaded ? '지난 세션이 없어요' : '지난 세션을 읽는 중…'); }
    function select(id) { browse.sel = id; drawBrowse(); clearConv('읽는 중…'); document.body.classList.add('reading'); send({ t: 'conv', id }); }
    function drawBrowse() {
      if (!browse || browse.single) return;
      const p = prof(browse.profile);
      $('btitle').textContent = (browse.all ? '전체 세션' : '최근 ' + side.recentDays + '일') + (side.profiles.length > 1 && p ? ' · ' + p.name : '');
      $('bcount').textContent = browse.rows ? String(browse.rows.filter(r => r.id).length) : '';
      $('bsort').hidden = !browse.all; $('bsort').textContent = browse.recent ? '최근순 ⇅' : '경로순 ⇅';
      const out = [];
      let skip = -1;
      for (const r of browse.rows || []) {
        if (skip >= 0 && r.d > skip) continue;
        skip = -1;
        if (r.f) {
          const isOpen = !folders.has(r.path);
          const b = el('button', 'frow' + (r.own ? ' own' : ''));
          b.style.paddingLeft = (8 + r.d * 14) + 'px';
          b.append(el('span', 'chev' + (isOpen ? ' open' : ''), '›'), icons('fi', 'folder'), el('b', '', '‎' + r.name + '‎'), el('small', '', String(r.n)));
          b.title = r.path;
          b.onclick = () => { isOpen ? folders.add(r.path) : folders.delete(r.path); drawBrowse(); };
          out.push(b);
          if (!isOpen) skip = r.d;
        } else {
          const b = el('button', 'prow' + (r.id === browse.sel ? ' sel' : ''));
          b.style.paddingLeft = (8 + r.d * 14) + 'px';
          const right = el('small', '');
          if (r.art) { const a = el('span', 'art'); a.title = '아티팩트 ' + r.art + '개를 올린 세션'; a.append(docIcon(), ' ' + r.art); right.append(a); }
          right.append(ago(r.at));
          b.append(browse.all ? icons('ic', 'chat') : el('span', 'ic'), el('b', '', r.name), right);
          if (r.cwd) b.append(el('small', 'sub', r.cwd));
          b.onclick = () => select(r.id);
          out.push(b);
        }
      }
      if (browse.rows && !out.length) out.push(el('div', 'empty', side.loaded ? '지난 세션이 없어요' : '지난 세션을 읽는 중…'));
      if (!browse.rows) out.push(el('div', 'empty', '불러오는 중…'));
      $('blist').replaceChildren(...out);
    }
    $('bsort').onclick = () => { browse.recent = !browse.recent; localStorage.setItem('sortRecent', browse.recent ? '1' : '0'); requestList(); };
    $('conv-back').onclick = () => { if (browse && browse.single) return leave(); document.body.classList.remove('reading'); };
    document.querySelectorAll('#blist-pane .back').forEach(b => b.onclick = leave);

    // 대화 내용: 앱의 대화 화면과 같은 모양 (서버가 앱과 같은 방식으로 Markdown 을 해석해 보낸다)
    function clearConv(note) {
      $('conv').replaceChildren(el('div', 'note', note));
      $('conv-bar').hidden = true; $('conv-title').textContent = '';
    }
    function runs(list) {
      const f = document.createDocumentFragment();
      for (const [text, flags, link] of list) {
        let n = document.createTextNode(text);
        if (flags & 4) { const c = el('code'); c.append(n); n = c; }
        if (flags & 1) { const c = el('b'); c.append(n); n = c; }
        if (flags & 2) { const c = el('em'); c.append(n); n = c; }
        if (flags & 8) { const c = el('s'); c.append(n); n = c; }
        if (link) { const a = el('a'); a.href = link; a.target = '_blank'; a.rel = 'noopener noreferrer'; a.append(n); n = a; }
        f.append(n);
      }
      return f;
    }
    function copyButton(title, source) {
      const b = el('button', 'copy', title);
      b.onclick = async () => { try { await copy(source); b.textContent = '복사했어요'; setTimeout(() => b.textContent = title, 1500); } catch { toast('복사하지 못했어요.'); } };
      return b;
    }
    function md(blocks) {
      const box = el('div', 'md');
      for (const b of blocks) {
        const k = b[0];
        if (k === 'h') { const h = el('h' + Math.min(6, b[1])); h.append(runs(b[2])); box.append(h); }
        else if (k === 'p') { const p = el('p'); p.append(runs(b[1])); box.append(p); }
        else if (k === 'l') {
          const ul = el('ul');
          for (const [level, marker, text] of b[1]) { const li = el('li'); li.style.paddingLeft = level * 16 + 'px'; const t = el('span', 'tx'); t.append(runs(text)); li.append(el('span', 'mk', marker), t); ul.append(li); }
          box.append(ul);
        }
        else if (k === 'c') { const pre = el('pre'); pre.append(el('code', '', b[1])); box.append(pre); }
        else if (k === 'm') { const w = el('div'); const inner = md(b[1]); inner.classList.add('box'); w.append(inner, copyButton('원문 복사', b[2])); box.append(w); }
        else if (k === 't') {
          const w = el('div'), sc = el('div', 'tbl'), t = el('table'), hr = el('tr');
          for (const c of b[1]) { const th = el('th'); th.append(runs(c)); hr.append(th); }
          t.append(hr);
          for (const r of b[2]) { const tr = el('tr'); for (let i = 0; i < b[1].length; i++) { const td = el('td'); if (r[i]) td.append(runs(r[i])); tr.append(td); } t.append(tr); }
          sc.append(t); w.append(sc, copyButton('표 복사', b[3])); box.append(w);
        }
        else if (k === 'q') { const q = el('blockquote'); q.append(runs(b[1])); box.append(q); }
        else if (k === 'r') box.append(el('hr'));
      }
      return box;
    }
    function bullet(color, body) {
      const d = el('div', 'msg b'), dot = el('span', 'bul', '⏺'); dot.style.color = color;
      d.append(dot, body); return d;
    }
    // 대화 줄을 그린다. follow 면 맨 아래를 보고 있을 때만 맨 아래로 붙인다 (위로 올려 읽는 중이면 그대로)
    function renderConv(box, m, follow) {
      const out = [], bottom = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
      if (m.omitted) out.push(el('div', 'omit', '앞의 대화 ' + m.omitted + '개는 줄였어요'));
      for (const it of m.items) {
        if (it.k === 'u') out.push(el('div', 'msg u', it.s));
        else if (it.k === 'a') { const c = el('div', 'm'); c.append(md(it.b)); out.push(bullet('#ffffff', c)); }
        else if (it.k === 't') {
          const c = el('div', 'm'), i = it.s.indexOf('('), tt = el('div', 'tt');
          tt.append(el('b', '', i < 0 ? it.s : it.s.slice(0, i)), document.createTextNode(i < 0 ? '' : it.s.slice(i)));
          c.append(tt);
          const o = it.o;
          if (o) {
            const w = el('div', 'out'), body = el('div');
            w.append(el('span', '', '⎿'), body);
            if (o.sum) body.append(el('div', 'ln' + (o.err ? ' err' : ''), o.sum));
            for (const l of o.lines) {
              if (l[0] === 'x') body.append(el('div', 'ln' + (o.err ? ' err' : ''), l[1]));
              else if (l[0] === 'l') { const d = el('div', 'ln'), a = el('a', '', l[1]); if (/^https?:/i.test(l[2])) { a.href = l[2]; a.target = '_blank'; a.rel = 'noopener noreferrer'; } d.append('Published ', a); body.append(d); }
              else { const d = el('div', 'diff' + (l[0] === '+' ? ' add' : l[0] === '-' ? ' del' : '')); d.append(el('span', 'no', String(l[1]).padStart(4) + ' '), document.createTextNode(l[0] + ' ' + l[2])); body.append(d); }
            }
            if (o.hidden) body.append(el('div', 'ln', '… +' + o.hidden + ' line' + (o.hidden === 1 ? '' : 's')));
            c.append(w);
          }
          out.push(bullet(o ? (o.err ? '#ff453a' : '#30d158') : '#8c8c8c', c));
        }
        else if (it.k === 's') {
          const d = el('div', 'msg sum'), t = el('button', '', '› 이전 대화 요약 — 컨텍스트가 넘쳐 대화를 압축한 지점'), body = md(it.b);
          body.hidden = true; t.onclick = () => body.hidden = !body.hidden; d.append(t, body); out.push(d);
        }
      }
      if (!m.items.length) out.push(el('div', 'note', m.none ? '아직 대화가 없어요' : '보여 줄 대화가 없어요'));
      box.replaceChildren(...out);
      if (!follow || bottom) box.scrollTop = box.scrollHeight;
    }
    // 아티팩트 N ▾ : 제목을 누르면 새 탭으로 연다
    function artsMenu(list) {
      if (!list || !list.length) return [];
      const d = el('details', 'arts'), menu = el('div', 'menu');
      const sum = el('summary'); sum.append(docIcon(), ' 아티팩트 ' + list.length + ' ▾');
      d.append(sum, menu);
      // 화면 왼쪽으로 넘어가면 그만큼 오른쪽으로 당긴다
      d.ontoggle = () => { menu.style.right = ''; if (d.open) { const x = menu.getBoundingClientRect().left; if (x < 8) menu.style.right = (x - 8) + 'px'; } };
      for (const x of list) {
        const a = el('a', '', x.title); a.href = x.url; a.target = '_blank'; a.rel = 'noopener noreferrer'; a.title = x.url;
        if (x.at) a.append(el('small', '', new Date(x.at * 1000).toLocaleString('ko-KR', { dateStyle: 'short', timeStyle: 'short' })));
        menu.append(a);
      }
      menu.append(copyButton('링크 모두 복사', list.map(x => x.title + '\n' + x.url).join('\n\n')));
      return [d];
    }
    // 메뉴 밖을 누르면 닫는다
    document.addEventListener('click', e => document.querySelectorAll('details.arts[open]').forEach(d => { if (!d.contains(e.target)) d.open = false; }));

    // 상태 막대 (앱 터미널 아래 막대와 같은 값)
    let statArts = '';
    const tokens = n => n >= 1e6 ? (n % 1e6 ? (n / 1e6).toFixed(1) : n / 1e6) + 'M' : n >= 1000 ? Math.floor(n / 1000) + 'K' : String(n);
    const span = ms => { const m = Math.floor(ms / 60000), h = Math.floor(m / 60); return m < 1 ? '1분 미만' : m < 60 ? m + '분' : h + '시간' + (m % 60 ? ' ' + m % 60 + '분' : ''); };
    function drawStat(m) {
      const out = [], add = (text, title, cls) => { const e = el('span', cls || '', text); e.title = title; out.push(e); return e; };
      add(m.dir, '지금 작업 폴더', 'dim');
      if (m.git) {
        const b = el('button', '', m.git.b); b.title = 'git 브랜치 · ● 커밋하지 않은 변경 · ↑ 원격보다 앞선 커밋 · ↓ 받지 않은 커밋';
        if (m.git.n) b.append(el('span', 'ch', ' ●' + m.git.n));
        if (m.git.up) b.append(el('span', 'dim', ' ↑' + m.git.up));
        if (m.git.down) b.append(el('span', 'dim', ' ↓' + m.git.down));
        b.onclick = () => setPane('git'); out.push(b);
      }
      if (!m.has) add('모델·컨텍스트는 Claude 가 첫 응답을 하면 표시돼요', '', 'dim');
      if (m.model) add(m.model, '이 세션이 쓰는 모델');
      if (m.pct != null) {
        const c = add('', '컨텍스트: 지금 대화가 모델이 한 번에 기억할 수 있는 양을 얼마나 채웠는지', 'ctx'), bar = el('span', 'cbar'), i = el('i', m.pct >= 80 ? 'hi' : m.pct >= 60 ? 'mid' : '');
        i.style.width = Math.min(Math.max(m.pct, 0), 100) + '%'; bar.append(i); c.append(bar, m.pct + '%');
        if (m.used != null && m.size != null) c.append(el('span', 'dim', tokens(m.used) + ' / ' + tokens(m.size)));
      }
      if (m.cost != null) add('$' + m.cost.toFixed(2), '이 세션을 API 요금으로 환산한 금액 (구독이면 참고값)');
      if (m.ms != null) add(span(m.ms) + (m.api != null ? ' · 응답 ' + span(m.api) : ''), '세션을 연 뒤 지난 시간 · Claude 가 응답을 만드는 데 쓴 시간');
      if (m.add != null && m.del != null && m.add + m.del > 0) { const d = add('', '이 세션에서 Claude 가 더하고 지운 줄 수'); d.append(el('span', 'add', '+' + m.add), ' ', el('span', 'del', '−' + m.del)); }
      if (m.style && m.style !== 'default') add(m.style, '출력 스타일 (/output-style)');
      if (m.ver) add('Claude Code v' + m.ver, '이 세션의 Claude Code CLI 버전', 'dim');
      $('stat-items').replaceChildren(...out); $('stat').hidden = false;
      // 열어 둔 메뉴가 닫히지 않게 목록이 바뀌었을 때만 다시 그린다
      const key = JSON.stringify(m.arts); if (key !== statArts) { statArts = key; $('stat-arts').replaceChildren(...artsMenu(m.arts)); }
    }
    function conv(m) {
      renderConv($('conv'), m, false);
      $('conv-title').textContent = m.name;
      $('conv-arts').replaceChildren(...artsMenu(m.arts));
      $('conv-cwd').textContent = '📁 ' + m.cwd;
      $('conv-at').textContent = '🕘 ' + new Date(m.at * 1000).toLocaleString('ko-KR', { dateStyle: 'short', timeStyle: 'short' });
      $('conv-id').textContent = m.id;
      $('conv-bar').hidden = false;
      $('conv-resume').disabled = false; $('conv-resume').textContent = '이어서 열기';
      $('conv-resume').onclick = () => {
        if (opening) return;
        if (send({ t: 'resume', id: m.id })) { opening = m.id; $('conv-resume').disabled = true; $('conv-resume').textContent = '여는 중…'; setTimeout(() => { opening = null; $('conv-resume').disabled = false; $('conv-resume').textContent = '이어서 열기'; }, 5000); }
      };
    }

    // fresh: 직접 연 것인지. 끊겼다 다시 이어진 것이면 맞춰 둔 크기를 이어 간다
    function open(id, fresh = true) {
      // 세션을 옮기면 서버가 이전 세션을 원래 크기로 돌려 놓는다. 맞춤을 켜 뒀으면 새 세션을 맞춘다
      if (fresh) { own = false; zoom = 1; fitButton(); }
      if (view !== id) git = null;
      if (view !== id) { subOpen = false; subSel = null; }
      view = id; browse = null; lines = new Map(); meta = null; $('screen').replaceChildren(); keepAwake();
      document.body.classList.remove('single', 'reading');
      mode('term'); drawSide(); state();
      $('stat').hidden = true; statArts = ''; $('stat-arts').replaceChildren();
      send({ t: 'view', id });
      setPane(panes[id] || 'term');
    }
    function setPane(p) {
      pane = p; if (view) { panes[view] = p; localStorage.setItem('panes', JSON.stringify(panes)); }
      document.querySelectorAll('#panes button').forEach(b => b.classList.toggle('on', b.dataset.p === p));
      $('term').hidden = p !== 'term'; $('wconv-wrap').hidden = p !== 'conv'; $('wgit').hidden = p !== 'git';
      inputs();
      for (const id of ['fit', 'smaller', 'bigger']) $(id).hidden = p !== 'term';
      send({ t: 'follow', id: p === 'conv' ? view : '' });
      if (p === 'conv') { $('wconv').replaceChildren(el('div', 'note', '읽는 중…')); }
      if (p === 'git') gitOpen();
      if (p === 'term') { scale(); if (fitOn || own) sendFit(fitOn && !own); }
      drawSub();
    }
    document.querySelectorAll('#panes button').forEach(b => b.onclick = () => setPane(b.dataset.p));
    // 읽기 전용 연주 세션은 입력창·키 줄을 숨긴다 (서버도 입력을 받지 않는다)
    function inputs() {
      const t = tabOf(view), locked = !!(t && t.locked);
      $('keys').hidden = pane !== 'term' || locked; $('form').hidden = pane === 'git' || locked;
    }
    // 연주 세션 배너 (앱 터미널 위 배너와 같은 문구)
    function drawChild(t) {
      const parent = t && t.parent && tabOf(t.parent);
      $('child').hidden = !(t && t.parent);
      if (!t || !t.parent) return;
      const pn = '‘' + (parent ? parent.name : '') + '’';
      let msg = t.manual ? '직접 조작 중이에요. 지휘 세션 ' + pn + ' 의 지시와 겹치지 않게 조심하세요.'
        : t.state === 'waiting' ? (t.waiting || '확인 요청') + ' · 지휘 세션 ' + pn + ' 에서 답을 기다리는 중이에요.'
        : '지휘 세션 ' + pn + ' 이 조종 중이라 읽기 전용이에요.';
      if (t.queue) msg += ' · 대기 지시 ' + t.queue + '개';
      $('child-msg').textContent = msg;
      $('child-parent').hidden = !parent;
      $('child-parent').onclick = () => parent && open(parent.id);
      $('child-manual').textContent = t.manual ? '읽기 전용으로' : '직접 조작';
      $('child-manual').onclick = () => send({ t: 'manual', id: t.id, on: !t.manual });
    }
    // ── 서브에이전트 패널 (터미널 위 오른쪽에 뜬다)
    function drawSub() {
      const t = tabOf(view), subs = (t && t.subs) || [];
      const run = subs.filter(a => a.state === 'running').length;
      const btn = $('subbtn');
      btn.hidden = !subs.length;
      btn.replaceChildren(el('span', 'sic ' + (run ? 'running' : 'done')), el('span', 'sl', '서브에이전트'), el('span', '', run ? String(run) : ''));
      if (!subs.length) subOpen = false;
      const on = subOpen && pane === 'term';
      btn.classList.toggle('on', on);
      $('subp').hidden = !on;
      if (!on) { if (subWatch) { subWatch = ''; send({ t: 'sub', id: '', agent: '' }); } return; }
      if (!subs.some(a => a.id === subSel)) {
        const live = subs.filter(a => a.state === 'running').sort((a, b) => b.updated - a.updated)[0];
        subSel = (live || subs[subs.length - 1]).id;
      }
      const rest = subs.length - run;
      $('subcount').textContent = [run ? '진행 ' + run : '', rest ? '끝남 ' + rest : ''].filter(Boolean).join(' · ');
      $('sublist').replaceChildren(...subs.map(a => {
        const r = el('button', 'srow' + (a.id === subSel ? ' sel' : ''));
        r.append(el('span', 'sic ' + a.state), el('b', '', a.title), subClock(a), el('small', '', (a.state === 'stopped' ? '멈춤 · ' : '') + (a.last || '')));
        r.onclick = () => { subSel = a.id; drawSub(); };
        return r;
      }));
      const key = view + '/' + subSel;
      if (subWatch !== key) { subWatch = key; $('subfeed').replaceChildren(el('div', 'note', '읽는 중…')); send({ t: 'sub', id: view, agent: subSel }); }
    }
    function subFeed(m) {
      if (m.id !== view || m.agent !== subSel) return;
      const box = $('subfeed'), atBottom = box.scrollHeight - box.scrollTop - box.clientHeight < 30 || box.querySelector('.note');
      const LBL = { task: '받은 지시', report: '결과 보고' };
      box.replaceChildren(...m.items.map(e => {
        const d = el('div', 'se ' + e.k);
        if (LBL[e.k]) d.append(el('span', 'lbl', LBL[e.k]));
        d.append(document.createTextNode(e.s));
        if (e.k === 'result') d.onclick = () => d.classList.toggle('open');
        return d;
      }));
      if (!m.items.length) box.append(el('div', 'note', '아직 기록이 없어요'));
      if (atBottom) box.scrollTop = box.scrollHeight;
    }
    $('subbtn').onclick = () => { if (pane !== 'term') setPane('term'); subOpen = !subOpen; drawSub(); };
    $('subx').onclick = () => { subOpen = false; drawSub(); };
    function state() {
      const t = tabs.find(t => t.id === view);
      $('title').textContent = t ? t.name : '';
      drawChild(t); inputs(); drawSub();
      $('ended').hidden = !t || t.state !== 'ended';
      if (view && !t && tabs.length && !opening) setTimeout(() => { if (view && !tabs.some(t => t.id === view)) { toast('세션이 닫혔어요.'); leave(); } }, 1500);
    }
    function leave() {
      if (view && ws) { send({ t: 'view', id: '' }); send({ t: 'follow', id: '' }); }
      view = null; browse = null; document.body.classList.remove('single', 'reading'); mode(null); drawSide();
    }
    $('back').onclick = leave;
    $('reopen').onclick = () => send({ t: 'reopen', id: view });

    // ── Git (보기 전용: 저장소 → 변경 / 브랜치 / 로그 → diff)
    function gitOpen() {
      if (!git || git.id !== view) git = { id: view, rows: null, sel: null, data: null, tab: 'changes', detail: null, pick: false };
      drawGit(); send({ t: 'git', id: view, op: 'scan' });
      if (git.sel) send({ t: 'git', id: view, op: 'repo', path: git.sel });
    }
    function gitReceived(m) {
      if (!git || m.id !== git.id) return;
      if (m.op === 'scan') {
        git.rows = m.rows; git.base = m.base;
        if (!git.sel || !m.rows.some(r => r.path === git.sel)) { const r = m.rows.find(r => r.path); git.sel = r ? r.path : null; git.data = null; if (r) send({ t: 'git', id: git.id, op: 'repo', path: r.path }); }
      }
      else if (m.op === 'repo') { if (m.path === git.sel) git.data = m; }
      else if (m.op === 'commit') { if (git.detail && git.detail.kind === 'commit' && git.detail.hash === m.hash) git.detail.info = m; }
      else if (m.op === 'diff') { if (git.detail && git.detail.kind === 'diff' && git.detail.file === m.file && git.detail.a === m.a) git.detail.diff = m; }
      drawGit();
    }
    const gsend = o => send(Object.assign({ t: 'git', id: git.id, path: git.sel }, o));
    function pickRepo(path) { git.sel = path; git.data = null; git.detail = null; git.pick = false; drawGit(); gsend({ op: 'repo' }); }
    function openDiff(c, hash, back, parent) { git.detail = { kind: 'diff', file: c.p, a: c.a, code: c.c, hash, back, parent }; drawGit(); $('gbody').scrollTop = 0; gsend({ op: 'diff', file: c.p, a: c.a, hash }); }
    const codeClass = c => 'code ' + (c === '?' ? 'Q' : c);
    function gitem(icon, iconCls, name, right, sub, click) {
      const b = el('button', 'gitem'); b.append(el('span', iconCls, icon), el('b', '', name), el('small', '', right || ''));
      if (sub) b.append(el('small', 'sub', sub)); if (click) b.onclick = click; return b;
    }
    function changeRow(c, click) {
      const slash = c.p.lastIndexOf('/'), name = c.p.slice(slash + 1), dir = slash < 0 ? '' : c.p.slice(0, slash);
      return gitem(c.c, codeClass(c.c), name, '', (c.o ? c.o + ' → ' : '') + dir, click);
    }
    function diffTable(lines) {
      const t = el('table', 'dtab');
      for (const [k, o, n, text] of lines) {
        const tr = el('tr', k === '+' ? 'add' : k === '-' ? 'del' : k === 'h' ? 'h' : k === 'm' ? 'm' : '');
        if (k === 'h' || k === 'm') { const td = el('td', '', text); td.colSpan = 3; tr.append(td); }
        else tr.append(el('td', 'n', o ? String(o) : ''), el('td', 'n', n ? String(n) : ''), el('td', '', text));
        t.append(tr);
      }
      return t;
    }
    // 로그 그래프: 앱이 계산한 선을 줄마다 SVG 로 그린다 (색·열 너비는 앱과 같게)
    const LANES = ['#0a84ff', '#30d158', '#ff9f0a', '#bf5af2', '#ff375f', '#40c8e0', '#ff453a', '#ffd60a', '#5e5ce6', '#63e6e2', '#64d2ff', '#ac8e68'];
    function graphSvg(c, lanes, head) {
      const NS = 'http://www.w3.org/2000/svg', H = 44, W = 14, max = innerWidth <= 760 ? 6 : 12, x = i => 4 + W / 2 + i * W;
      const svg = document.createElementNS(NS, 'svg'), w = Math.min(lanes, max) * W + 6;
      svg.setAttribute('width', w); svg.setAttribute('height', H); svg.setAttribute('viewBox', '0 0 ' + w + ' ' + H); svg.setAttribute('aria-hidden', 'true');
      const put = (tag, o) => { const e = document.createElementNS(NS, tag); for (const k in o) e.setAttribute(k, o[k]); svg.append(e); };
      for (const [x1, y1, x2, y2, color] of c.segs || []) {
        if (x1 >= max || x2 >= max) continue;
        const a = y1 * H, b = y2 * H, m = (a + b) / 2;
        put('path', { d: 'M' + x(x1) + ' ' + a + (x1 === x2 ? 'V' + b : 'C' + x(x1) + ' ' + m + ' ' + x(x2) + ' ' + m + ' ' + x(x2) + ' ' + b), fill: 'none', stroke: LANES[color % LANES.length], 'stroke-width': 2 });
      }
      if (c.col != null && c.col < max) put('circle', Object.assign({ cx: x(c.col), cy: H / 2, r: head ? 5 : 4, fill: LANES[c.col % LANES.length] }, head ? { stroke: '#fff', 'stroke-width': 1.5 } : {}));
      return svg;
    }
    function drawGit() {
      if (!git) return;
      $('wgit').classList.toggle('gpick', git.pick || !git.sel);
      const R = [];
      if (!git.rows) R.push(el('div', 'gempty', '저장소를 찾는 중…'));
      else if (!git.rows.some(r => r.path)) R.push(el('div', 'gempty', (git.base || '') + ' 아래에 git 저장소가 없어요'));
      else for (const r of git.rows) {
        const b = el('button', 'grow' + (r.path ? '' : ' dir') + (r.path && r.path === git.sel ? ' sel' : ''));
        b.style.paddingLeft = (8 + r.l * 14) + 'px';
        b.append(icons('ic', r.path ? 'branch' : 'folder'), el('b', '', r.name), el('span', 'ch', r.changed ? '●' + r.changed : ''));
        if (r.branch) b.append(el('small', '', r.branch));
        if (r.path) b.onclick = () => pickRepo(r.path);
        R.push(b);
      }
      $('grepos').replaceChildren(...R);
      $('gcount').textContent = git.rows ? String(git.rows.filter(r => r.path).length) : '';
      const d = git.data, B = [];
      $('gname').textContent = d ? d.name : ''; $('gbranch').textContent = d ? d.branch : '';
      document.querySelectorAll('#gtabs button').forEach(b => {
        b.classList.toggle('on', b.dataset.g === git.tab);
        b.textContent = b.dataset.g === 'changes' ? '변경' + (d && d.changes.length ? ' ' + d.changes.length : '') : b.dataset.g === 'branches' ? '브랜치' : '로그';
      });
      if (!git.sel) B.push(el('div', 'gempty', git.rows ? '저장소를 고르세요' : ''));
      else if (!d) B.push(el('div', 'gempty', '읽는 중…'));
      else if (!d.ok) B.push(el('div', 'gempty', 'git 저장소를 읽지 못했어요'));
      else if (git.detail) {
        const x = git.detail, back = el('button', 'gback2', '‹ ' + x.back);
        back.onclick = () => { git.detail = x.parent || null; drawGit(); };
        B.push(back);
        if (x.kind === 'diff') {
          B.push(gitem(x.code, codeClass(x.code), x.file, '', null));
          if (!x.diff) B.push(el('div', 'gempty', '읽는 중…'));
          else if (!x.diff.lines.length) B.push(el('div', 'gempty', '보여 줄 변경이 없어요 (바이너리이거나 빈 파일)'));
          else { const w = el('div'); w.style.overflowX = 'auto'; w.append(diffTable(x.diff.lines)); B.push(w); if (x.diff.truncated) B.push(el('div', 'gempty', '너무 길어 앞부분만 보여 줘요')); }
        } else {
          const c = x.commit;
          B.push(el('div', 'hash', c.h + ' · ' + c.au + ' · ' + new Date(c.at * 1000).toLocaleString('ko-KR')));
          if (!x.info) B.push(el('div', 'gempty', '읽는 중…'));
          else {
            B.push(el('div', 'gmsg', x.info.message), el('h3', '', '바뀐 파일 ' + x.info.files.length));
            for (const f of x.info.files) B.push(changeRow(f, () => openDiff(f, c.h, '커밋', x)));
          }
        }
      } else if (git.tab === 'changes') {
        for (const [a, title] of [['staged', '스테이지됨'], ['unstaged', '변경됨'], ['untracked', '추적 안 함']]) {
          const list = d.changes.filter(c => c.a === a); if (!list.length) continue;
          B.push(el('h3', '', title + ' ' + list.length), ...list.map(c => changeRow(c, () => openDiff(c, null, '변경 목록'))));
        }
        if (!d.changes.length) B.push(el('div', 'gempty', '바뀐 파일이 없어요'));
      } else if (git.tab === 'branches') {
        for (const [remote, title] of [[false, '로컬'], [true, '원격']]) {
          const list = d.branches.filter(b => b.remote === remote); if (!list.length) continue;
          B.push(el('h3', '', title + ' ' + list.length));
          for (const b of list) {
            const track = (b.ahead ? '↑' + b.ahead + ' ' : '') + (b.behind ? '↓' + b.behind : '') + (b.gone ? '원격 삭제됨' : '');
            B.push(gitem(b.cur ? '●' : '', 'code A', b.name, track || ago(b.at), (b.up ? b.up + ' · ' : '') + b.subj));
          }
        }
      } else {
        for (const c of d.commits) {
          const head = c.h === d.head, b = el('button', 'glog' + (head ? ' head' : '')), name = el('b'), text = el('div');
          for (const r of c.refs) name.append(el('span', 'ref' + (r.startsWith('HEAD') ? ' head' : r.startsWith('tag:') ? ' tag' : ''), r.replace(/^HEAD -> /, '→ ')));
          name.append(document.createTextNode(c.subj));
          text.append(name, el('small', '', c.s + ' · ' + c.au));
          b.append(graphSvg(c, d.lanes, head), text, el('small', '', ago(c.at)));
          b.onclick = () => { git.detail = { kind: 'commit', hash: c.h, commit: c, back: '로그' }; drawGit(); $('gbody').scrollTop = 0; gsend({ op: 'commit', hash: c.h }); };
          B.push(b);
        }
        if (!d.commits.length) B.push(el('div', 'gempty', '커밋이 없어요'));
      }
      $('gbody').replaceChildren(...B);
    }
    document.querySelectorAll('#gtabs button').forEach(b => b.onclick = () => { git.tab = b.dataset.g; git.detail = null; drawGit(); $('gbody').scrollTop = 0; });
    $('grefresh').onclick = () => { if (git && git.sel) { gsend({ op: 'repo' }); const x = git.detail; if (x && x.kind === 'diff') gsend({ op: 'diff', file: x.file, a: x.a, hash: x.hash }); } };
    $('grescan').onclick = () => { if (git) { git.rows = null; drawGit(); send({ t: 'git', id: git.id, op: 'scan' }); } };
    $('gback').onclick = () => { git.pick = true; drawGit(); };

    // ── 화면 모드: 시스템(기기 설정) · 라이트 · 다크. 고른 것은 이 기기에만 저장한다
    const THEMES = [['system', '시스템'], ['light', '라이트'], ['dark', '다크']];
    const dark = matchMedia('(prefers-color-scheme: dark)');
    function applyTheme() {
      const t = localStorage.getItem('theme') || 'system', root = document.documentElement;
      if (t === 'system') delete root.dataset.theme; else root.dataset.theme = t;
      const isDark = t === 'dark' || (t === 'system' && dark.matches);
      document.querySelector('meta[name=theme-color]').content = isDark ? '#1c1c1f' : '#f2f2f5';
      const name = THEMES.find(x => x[0] === t)[1]; $('theme').textContent = name; $('theme').title = '화면 모드: ' + name + ' (누르면 바뀌어요)';
    }
    $('theme').onclick = () => {
      const t = localStorage.getItem('theme') || 'system', next = THEMES[(THEMES.findIndex(x => x[0] === t) + 1) % THEMES.length][0];
      if (next === 'system') localStorage.removeItem('theme'); else localStorage.setItem('theme', next);
      applyTheme(); toast('화면 모드: ' + THEMES.find(x => x[0] === next)[1]);
      if (own) sendFit(false);  // 맞춰 둔 터미널도 이 모드로 바꾼다
    };
    // 이 화면이 다크로 보이는지 ('여기에 맞추기' 하면 터미널도 이 모드로 그린다)
    function webDark() { const t = localStorage.getItem('theme'); return t === 'dark' || (t !== 'light' && dark.matches); }
    dark.addEventListener('change', () => { applyTheme(); if (own) sendFit(false); });
    applyTheme();

    // ── 터미널
    // Claude 가 쓰는 기호 중 안드로이드·iPad 글꼴에 없거나 이모지로 그려지는 것은 직접 그린다
    const GLYPHS = { '⏺': 'g-dot', '⏵': 'g-r', '⏴': 'g-l', '⏶': 'g-u', '⏷': 'g-d', '⏹': 'g-sq', '⏸': 'g-pa' };
    function line(runs) {
      const d = el('div');
      for (const [text, fg, bg, f, kind] of runs) {
        const s = el('span');
        if (kind) for (const c of text.split('\x1f')) s.append(GLYPHS[c] ? el('i', 'n g ' + GLYPHS[c]) : el('i', kind === 2 ? 'w' : 'n', c)); else s.textContent = text;
        if (fg) s.style.color = fg; if (bg) s.style.background = bg;
        if (f & 1) s.style.fontWeight = '700'; if (f & 4) s.style.fontStyle = 'italic'; if (f & 8) s.style.opacity = '.6';
        if (f & 18) s.style.textDecoration = ((f & 2) ? 'underline ' : '') + ((f & 16) ? 'line-through' : '');
        d.append(s);
      }
      return d;
    }
    const cursor = el('span'); cursor.id = 'cursor';
    function term(m) {
      const box = $('term'), screen = $('screen'), bottom = box.scrollHeight - box.scrollTop - box.clientHeight < 40;
      if (m.reset) { lines = new Map(); screen.replaceChildren(); }
      const resized = !meta || meta.cols !== m.cols; meta = m;
      // Mac 터미널의 기본 색 (Mac 화면 모드를 따른다)
      if (m.bg) { box.style.background = m.bg; box.style.colorScheme = isLight(m.bg) ? 'light' : 'dark'; }
      if (m.fg) { box.style.color = m.fg; cursor.style.background = m.fg; }
      if (resized) scale();
      box.classList.toggle('alt', !!m.alt);
      for (const [n, runs] of m.lines) {
        const d = line(runs), old = lines.get(n);
        if (old) old.replaceWith(d);
        else {
          let after = null; for (let i = n - 1; i >= n - 3 && !after; i--) after = lines.get(i);
          after ? after.after(d) : screen.append(d);
        }
        lines.set(n, d);
      }
      for (const [n, d] of lines) { if (n >= m.top + m.rows || n < m.top - 2000) { d.remove(); lines.delete(n); } }
      // 커서와 글이 있는 곳 아래의 빈 줄은 감춘다 (터미널이 크면 빈 곳으로 스크롤돼 화면이 비어 보인다)
      let blank = true;
      for (let n = m.top + m.rows - 1; n >= m.top; n--) { const d = lines.get(n); if (!d) continue; if (n === m.cur[0] || d.querySelector(':scope > :not(#cursor)')) blank = false; d.hidden = blank; }
      document.querySelector('.cur')?.classList.remove('cur');
      const at = lines.get(m.cur[0]);
      if (at) { at.classList.add('cur'); cursor.style.left = m.cur[1] + 'ch'; at.append(cursor); }
      if (bottom || m.reset) box.scrollTop = box.scrollHeight;
    }
    function isLight(hex) { const n = parseInt(hex.slice(1), 16); return ((n >> 16) * 299 + ((n >> 8) & 255) * 587 + (n & 255) * 114) / 1000 > 140; }
    function applyFont() { localStorage.setItem('font', font); scale(); if (own) sendFit(false); }
    function charWidth() {
      const p = el('span', '', '0'.repeat(100)); p.style.cssText = `position:absolute;visibility:hidden;font-size:${font}px`; $('screen').append(p);
      const w = p.getBoundingClientRect().width / 100; p.remove(); return w;
    }
    // 터미널 크기는 그대로 두고 글자만 줄여 이 화면 폭에 들어오게 한다
    function scale() {
      const room = $('term').clientWidth - 16;
      const s = !own && meta && room > 0 ? Math.min(28, Math.max(4, zoom * Math.min(font, Math.max(6, font * room / (charWidth() * meta.cols))))) : font;
      $('screen').style.fontSize = Math.floor(s * 10) / 10 + 'px';
      // 터미널 폭만큼만 그린다. 폭을 줄이기 전에 그린 줄은 예전 길이로 남아 화면을 옆으로 밀어낸다
      $('screen').style.width = meta ? meta.cols + 'ch' : '';
    }
    function fitted(m) {
      const lost = own && !m.own;
      own = m.own; scale(); fitButton();
      // Mac 에서 입력했거나 다른 기기가 가져가면 맞춤을 끈다 (세션을 옮겨도 다시 맞추지 않음)
      if (lost && m.by) { setFitOn(false); toast(m.by === 'Mac' ? 'Mac 에서 입력해 Mac 크기로 돌아갔어요.' : `‘${m.by}’ 화면에 맞춰졌어요.`); }
    }
    function fitButton() { $('fit').classList.toggle('on', own); $('fit').textContent = own ? '맞춤 해제' : '여기에 맞추기'; }
    // 이 화면에 맞춰 둔 터미널은 칸 높이가 바뀌면(화면 키보드, 입력칸이 늘고 줆) 줄 수를 다시 맞춘다
    let fitH = 0, fitTimer;
    if (window.ResizeObserver) new ResizeObserver(() => {
      const h = $('term').clientHeight;
      if (!own || !h || Math.abs(h - fitH) < font * 1.25) return;
      clearTimeout(fitTimer); fitTimer = setTimeout(() => sendFit(false), 300);
    }).observe($('term'));
    function sendFit(take) {
      // 터미널이 가려져 있으면(대화·Git 화면) 크기를 잴 수 없어, 터미널로 돌아올 때 맞춘다
      if (!view || !ws || ws.readyState !== 1 || $('term').hidden || !$('term').clientWidth) return;
      fitH = $('term').clientHeight;
      send({ t: 'fit', take, dark: webDark(), cols: Math.floor(($('term').clientWidth - 16) / charWidth()), rows: Math.floor((fitH - 16) / (font * 1.25)) });
    }
    $('fit').onclick = () => { if (own) { setFitOn(false); send({ t: 'fit' }); } else { setFitOn(true); sendFit(true); } };
    const bigger = d => {
      if (own) { font = Math.min(22, Math.max(8, font + d)); return applyFont(); }
      zoom = Math.min(4, Math.max(.5, zoom * (d > 0 ? 1.15 : 1 / 1.15))); scale();
    };
    $('smaller').onclick = () => bigger(-1);
    $('bigger').onclick = () => bigger(1);

    // ── 스크롤. 전체 화면으로 그리는 Claude 는 지난 내용을 터미널에 남기지 않아, 이 화면에서 움직이고 남은 만큼은 휠 신호로 보낸다
    function pan(dy) { const b = $('term'), from = b.scrollTop; b.scrollTop = from + dy; const rest = dy - (b.scrollTop - from); if (Math.abs(rest) >= 1) roll(rest); }
    let rolled = 0, rollTimer = null;
    function roll(dy) {  // dy > 0: 아래로 (픽셀)
      rolled += dy;
      if (!rollTimer) rollTimer = setTimeout(() => {
        rollTimer = null;
        const n = Math.trunc(rolled / (parseFloat($('screen').style.fontSize) * 1.25));
        rolled -= n * parseFloat($('screen').style.fontSize) * 1.25;
        if (n && ws && ws.readyState === 1) send({ t: 'wheel', n: Math.max(-20, Math.min(20, -n)) });
      }, 40);
    }
    $('term').addEventListener('wheel', e => {
      if (!meta || !meta.alt || e.ctrlKey || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
      e.preventDefault(); pan(e.deltaY * (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? $('term').clientHeight : 1));
    }, { passive: false });
    let drag = null, glide = 0;
    $('term').addEventListener('touchstart', e => {
      cancelAnimationFrame(glide); rolled = 0;
      drag = meta && meta.alt && e.touches.length === 1 ? { x: e.touches[0].clientX, y: e.touches[0].clientY, at: e.timeStamp, v: 0, on: null } : null;
      if (!drag) return;
      // 스크롤로 화면이 바뀌면 손가락을 댄 줄이 새 줄로 바뀌는데, 이후 이벤트는 떼어 낸 옛 줄로만 온다. 그래서 그 줄에 직접 건다
      const t = e.target, end = e => {
        t.removeEventListener('touchmove', dragged); t.removeEventListener('touchend', end); t.removeEventListener('touchcancel', end);
        if (e.type === 'touchend' && drag && drag.on && e.timeStamp - drag.at < 60) {
          let v = drag.v * 16;
          const step = () => { if (Math.abs(v) < .5) return; pan(v); v *= .95; glide = requestAnimationFrame(step); };
          step();
        }
        drag = null;
      };
      t.addEventListener('touchmove', dragged, { passive: false }); t.addEventListener('touchend', end); t.addEventListener('touchcancel', end);
    }, { passive: true });
    function dragged(e) {
      if (!drag || e.touches.length !== 1) { drag = null; return; }
      const p = e.touches[0], dy = drag.y - p.clientY, dx = drag.x - p.clientX;
      if (drag.on === null) {
        if (Math.abs(dx) + Math.abs(dy) < 4) return;
        drag.on = Math.abs(dy) > Math.abs(dx);
      }
      if (!drag.on) return;  // 가로로 끄는 것은 브라우저에 맡긴다
      if (e.cancelable) e.preventDefault();
      drag.v = dy / Math.max(1, e.timeStamp - drag.at); drag.at = e.timeStamp; drag.y = p.clientY; pan(dy);
    }

    // 화면 키보드가 오르내릴 때마다 터미널을 다시 그리지 않게, 폭이 바뀔 때만 다시 맞춘다
    let width = innerWidth, sizing;
    addEventListener('resize', () => { if (innerWidth !== width) { width = innerWidth; clearTimeout(sizing); sizing = setTimeout(() => { scale(); if (own) sendFit(false); }, 300); } });

    // ── 입력
    const key = k => send({ t: 'key', k });
    for (const [label, k, name] of [['Esc', 'esc'], ['⏎', 'enter', '엔터'], ['Ctrl+⏎', 'ctrl-enter', '지금 보내기'], ['↑', 'up', '위'], ['↓', 'down', '아래'], ['←', 'left', '왼쪽'], ['→', 'right', '오른쪽'],
      ['1', '1'], ['2', '2'], ['3', '3'], ['Tab', 'tab'], ['⇧Tab', 'shift-tab'], ['⌫', 'backspace', '지우기'], ['Ctrl+C', 'ctrl-c'], ['PgUp', 'pageup'], ['PgDn', 'pagedown']]) {
      const b = el('button', '', label); b.type = 'button'; if (name) b.setAttribute('aria-label', name);
      if (k === 'ctrl-enter') b.title = '기다리지 않고 지금 보내기';
      b.onpointerdown = e => e.preventDefault();  // 화면 키보드가 닫히지 않게
      b.onclick = () => k === 'ctrl-enter' ? sendNow() : key(k); $('keys').append(b);
    }
    const input = $('input');
    // 입력칸이 늘거나 줄면 터미널 칸이 그만큼 바뀐다. 맨 아래를 보고 있었으면 계속 맨 아래를 보인다 (줄 수는 위에서 다시 맞춘다)
    const grow = () => {
      const before = input.offsetHeight, panes = [$('term'), $('wconv')].filter(b => b.scrollHeight - b.scrollTop - b.clientHeight < 40);
      input.style.height = 'auto'; input.style.height = input.scrollHeight + 'px';
      if (input.offsetHeight === before) return;
      panes.forEach(b => b.scrollTop = b.scrollHeight);
    };
    input.oninput = grow;
    // 입력칸에 쓴 글이 있으면 그 글을, 없으면 줄 서 있는 메시지를 지금 보낸다
    const sendNow = () => input.value ? submit(true) : key('ctrl-enter');
    function submit(now = false) { if (send({ t: 'text', s: input.value, enter: true, now })) { input.value = ''; grow(); $('term').scrollTop = $('term').scrollHeight; $('wconv').scrollTop = $('wconv').scrollHeight; } }
    $('form').onsubmit = e => { e.preventDefault(); submit(); };
    const DIRECT = { Escape: 'esc', ArrowUp: 'up', ArrowDown: 'down', ArrowLeft: 'left', ArrowRight: 'right', Backspace: 'backspace', PageUp: 'pageup', PageDown: 'pagedown' };
    input.onkeydown = e => {
      if (e.isComposing || e.keyCode === 229) return;
      if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); e.ctrlKey || e.metaKey ? sendNow() : submit(); return; }
      if (e.key === 'Tab') { e.preventDefault(); key(e.shiftKey ? 'shift-tab' : 'tab'); return; }
      if (e.ctrlKey && !e.metaKey && !e.altKey && /^[a-z]$/.test(e.key) && !input.value) { e.preventDefault(); key('ctrl-' + e.key); return; }
      // 입력칸이 비어 있으면 방향키·Esc 같은 키는 터미널로 바로 보낸다
      if (DIRECT[e.key] && (!input.value || e.key === 'Escape')) { e.preventDefault(); key(DIRECT[e.key]); }
    };

    // ── 페이지 고정. 화면 키보드가 열리면 남은 높이에 맞추고, 페이지가 밀려 있으면 제자리로 돌린다
    const vv = window.visualViewport;
    function seat() {
      if (vv && vv.scale > 1.01) return;  // 두 손가락으로 확대해 보는 중
      if (scrollX || scrollY || (vv && vv.offsetTop > 0)) scrollTo(0, 0);
      if (!vv) return;
      // 키보드가 닫힌 뒤 iPad 는 줄어든 높이를 늦게 되돌리거나 그대로 두기도 해서, 입력 중이 아니면 창 높이를 쓴다
      const typing = document.activeElement && document.activeElement.matches('input, textarea');
      document.documentElement.style.setProperty('--vh', (typing ? vv.height : Math.max(vv.height, innerHeight)) + 'px');
      document.documentElement.style.setProperty('--top', Math.max(0, vv.offsetTop) + 'px');
    }
    if (vv) { vv.addEventListener('resize', seat); vv.addEventListener('scroll', seat); }
    addEventListener('scroll', seat);
    addEventListener('orientationchange', () => setTimeout(seat, 300));
    // 키보드가 닫히는 동안 높이가 몇 번 바뀌므로 조금씩 늦춰 다시 맞춘다
    document.addEventListener('focusout', () => { for (const ms of [150, 400, 900]) setTimeout(seat, ms); });
    addEventListener('resize', seat);
    seat();
    // 스크롤할 것이 없는 곳(위쪽 막대·버튼 줄)을 끌면 페이지가 대신 밀린다
    document.addEventListener('touchmove', e => {
      if (e.touches.length !== 1 || !e.cancelable || (vv && vv.scale > 1.01)) return;
      for (let n = e.target; n && n !== document.body; n = n.parentElement) {
        if (n === input) return;
        const c = getComputedStyle(n);
        if (/auto|scroll/.test(c.overflowY) && n.scrollHeight > n.clientHeight + 1 || /auto|scroll/.test(c.overflowX) && n.scrollWidth > n.clientWidth + 1) return;
      }
      e.preventDefault();
    }, { passive: false });

    // ── 알림 (푸시). 모바일은 홈 화면에 추가한 앱에서만 켠다 (브라우저 탭에서는 설치 안내만)
    const UA = navigator.userAgent;
    const IOS = /iPhone|iPad|iPod/.test(UA) || (/Macintosh/.test(UA) && navigator.maxTouchPoints > 1);
    const MOBILE = IOS || /Android/.test(UA) || !!(navigator.userAgentData && navigator.userAgentData.mobile);
    const STANDALONE = matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
    // 설치한 앱(PWA)에서 세션을 보는 동안 화면을 켜 둔다. 화면이 가려지면 브라우저가 풀어서, 다시 보일 때 다시 건다
    let wake = null;
    async function keepAwake() {
      if (!STANDALONE || !('wakeLock' in navigator)) return;
      const want = !!view && !document.hidden;
      if (want && !wake) {
        try { wake = await navigator.wakeLock.request('screen'); wake.addEventListener('release', () => { wake = null; }); } catch { wake = null; }
      } else if (!want && wake) { const w = wake; wake = null; w.release().catch(() => {}); }
    }
    document.addEventListener('visibilitychange', keepAwake);
    setInterval(keepAwake, 5000);
    // 설치한 앱(PWA)은 앱처럼 핀치 줌을 막는다. 브라우저 탭에서는 그대로 확대할 수 있다
    if (STANDALONE) {
      document.documentElement.classList.add('app');
      const vp = document.querySelector('meta[name=viewport]');
      if (vp) vp.content += ', maximum-scale=1, user-scalable=no';
      // iOS 는 user-scalable=no 를 무시해서 제스처를 직접 막는다
      for (const t of ['gesturestart', 'gesturechange']) document.addEventListener(t, e => e.preventDefault());
      document.addEventListener('touchmove', e => { if (e.touches.length > 1) e.preventDefault(); }, { passive: false });
    }
    const SAMSUNG = /SamsungBrowser/.test(UA);
    // 카카오톡·네이버·인스타그램 같은 앱 안 브라우저는 설치할 수 없다
    const INAPP = /KAKAOTALK|NAVER\(inapp|Instagram|FBAN|FBAV|Line\/|DaumApps|; wv\)/.test(UA);
    // 모바일은 설치한 앱에서만 쓴다. 설치·알림이 안 되는 http 주소(Tailscale)만 브라우저에서 그대로 쓴다
    // 삼성 인터넷은 브라우저로만 쓴다: 웹앱 알림에 설정이 두 군데 필요하고 허용 창도 뜨지 않아서, 설치를 권하지 않는다 (알림은 Chrome 앱으로)
    const APP_ONLY = MOBILE && !STANDALONE && !SAMSUNG && isSecureContext && 'serviceWorker' in navigator;
    // Android 의 Chrome·삼성 인터넷은 설치 창을 페이지에서 띄울 수 있다 (설치할 수 있을 때 이 이벤트가 온다)
    let installPrompt = null;
    addEventListener('beforeinstallprompt', e => { e.preventDefault(); installPrompt = e; if (APP_ONLY) showInstall(); });
    addEventListener('appinstalled', () => { installPrompt = null; if (APP_ONLY) showInstall(true); });
    // 모바일 브라우저 탭: 등록·세션 대신 설치 안내만 보여 준다 (등록도 설치한 앱에서 한다)
    function showInstall(done) {
      $('app').hidden = $('pair').hidden = true; $('install').hidden = false;
      const go = $('install-go');
      go.hidden = !installPrompt || done;
      go.onclick = async () => {
        const p = installPrompt; installPrompt = null;
        p.prompt();
        const { outcome } = await p.userChoice.catch(() => ({}));
        showInstall(outcome === 'accepted');
      };
      $('install-text').textContent = done ? '설치했어요. 앱 서랍이나 홈 화면의 Claude Hub 를 열어 주세요.'
        : INAPP ? '이 앱 안의 브라우저에서는 설치할 수 없어요. 메뉴에서 "다른 브라우저로 열기"를 눌러 Safari·Chrome·삼성 인터넷으로 열어 주세요.'
        : installPrompt ? '아래 버튼으로 설치한 뒤, 설치한 앱을 열어 주세요.'
        : IOS ? '공유 버튼 → "홈 화면에 추가" 로 설치한 뒤, 홈 화면의 Claude Hub 를 열어 주세요.'
        : SAMSUNG ? '주소창의 설치 버튼, 또는 메뉴(≡) → "현재 페이지 추가" → "웹 앱으로 설치" 로 설치한 뒤, 설치한 앱을 열어 주세요.'
        : '브라우저 메뉴(⋮) → "앱 설치" 로 설치한 뒤, 설치한 앱을 열어 주세요.';
      $('install-note').textContent = done ? '' : '이미 설치했으면 설치한 앱을 여세요. 이 브라우저로 등록한 기기면 설치한 앱에서도 그대로 열려요. 처음이면 설치한 앱에서 Mac 에 나온 8자리 코드로 등록해요.';
      // Android 는 브라우저와 웹앱이 알림 허용을 같이 쓴다. 웹앱에서 허용 창이 안 뜨는 브라우저를 위해 여기서도 허용할 수 있게 한다
      const canAsk = !IOS && !INAPP && 'Notification' in window && Notification.permission === 'default';
      $('install-perm').hidden = $('install-perm-note').hidden = !canAsk;
      $('install-perm').onclick = async () => {
        const p = await Notification.requestPermission();
        toast(p === 'granted' ? '알림을 허용했어요. 웹앱에서 알림 받기를 누르세요.' : '알림을 허용하지 않았어요.');
        showInstall(done);
      };
    }
    let swReg = null, swError = '', pushOn = false, pushKey = null, pushBusy = '', pushFail = '', pushHint = '';
    // 삼성 인터넷: 서비스 워커를 쓰지 않는다 (주소창에 설치 버튼이 나오지 않게). 예전에 등록한 것과 알림 구독은 지운다
    if (SAMSUNG && 'serviceWorker' in navigator) {
      navigator.serviceWorker.getRegistrations().then(list => list.forEach(async r => {
        try { const s = await r.pushManager.getSubscription(); if (s) await s.unsubscribe(); } catch {}
        r.unregister();
      }), () => {});
    } else if ('serviceWorker' in navigator && isSecureContext) {
      navigator.serviceWorker.register(BASE + '/sw.js', { scope: BASE + '/' })
        .then(r => { swReg = r; pushState(); }, e => { swError = e.message || String(e); pushReport('서비스 워커 등록', swError); drawPush(); });
      // 화면이 열려 있을 때 알림을 누르면 서비스 워커가 알려 준다
      navigator.serviceWorker.addEventListener('message', e => { if (e.data && e.data.open) goSession(e.data.open); });
    }
    document.addEventListener('visibilitychange', () => {
      if (ws && ws.readyState === 1) ws.send(JSON.stringify({ t: 'vis', on: !document.hidden }));
      // 설정에서 알림을 허용하고 돌아오면 버튼을 다시 보여 준다
      if (!document.hidden) { drawPush(); if (APP_ONLY) showInstall(); }
    });
    if (navigator.permissions) navigator.permissions.query({ name: 'notifications' }).then(s => s.onchange = () => { drawPush(); if (APP_ONLY) showInstall(); }, () => {});
    function goSession(id) {
      if (tabs.some(t => t.id === id)) open(id);
      else if (tabs.length) toast('그 세션은 닫혔어요.');
      else goto = id;
    }
    async function pushState() {
      try {
        const r = await fetch(BASE + '/api/push');
        if (r.ok) {
          const j = await r.json(); pushKey = j.key;
          const sub = swReg && swReg.pushManager ? await swReg.pushManager.getSubscription() : null;
          pushOn = j.on && !!sub;
        }
      } catch {}
      drawPush();
    }
    function drawPush() {
      const box = $('push'); box.replaceChildren();
      if (!isSecureContext) { box.append(el('div', null, '알림은 https 주소에서만 받을 수 있어요.')); return; }
      if (SAMSUNG) {
        box.append(el('div', null, '삼성 인터넷에서는 알림을 받을 수 없어요. 알림은 이 주소를 Chrome 으로 열어 앱을 설치하면 받을 수 있어요.'), copyOrigin());
        return;
      }
      if (pushBusy) { box.append(el('div', 'on', '🔔 ' + pushBusy)); if (pushHint) box.append(el('small', null, pushHint), copyOrigin()); return; }
      if (swError) { box.append(el('div', null, '알림을 준비하지 못했어요 (서비스 워커: ' + swError + ')')); return; }
      if (pushFail) box.append(el('div', null, '⚠️ 알림을 켜지 못했어요 — ' + pushFail));
      if (!('serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window)) { box.append(el('div', null, '이 브라우저는 알림을 지원하지 않아요.')); return; }
      if (Notification.permission === 'denied') {
        box.append(el('b', null, '이 주소의 알림이 차단돼 있어요'), el('small', null, SAMSUNG
          ? '휴대폰 앱 설정과 별개로 삼성 인터넷이 사이트마다 따로 막아 둬요. 삼성 인터넷 → 메뉴(≡) → 설정 → 사이트 및 다운로드 → 사이트 알림에서 이 주소를 허용하세요. 허용하면 여기 버튼이 다시 나와요.'
          : IOS ? '설정 → 알림 → Claude Hub 에서 허용하세요.'
          : '브라우저 메뉴 → 설정 → 사이트 설정 → 알림에서 이 주소를 허용하세요. 허용하면 여기 버튼이 다시 나와요.'));
        if (!IOS) box.append(copyOrigin());
        return;
      }
      if (pushOn) {
        const row = el('div', 'row'), test = el('button', null, '시험 알림'), off = el('button', null, '끄기');
        test.onclick = () => post('/api/push/test', {}).then(() => toast('시험 알림을 보냈어요.'), e => toast(e.message));
        off.onclick = pushOff;
        row.append(test, off);
        box.append(el('div', 'on', '🔔 이 기기로 알림을 받고 있어요'), row);
      } else {
        const b = el('button', 'primary', '🔔 이 기기로 알림 받기');
        b.onclick = pushOnClick;
        box.append(b, el('small', null, '입력 필요 · 작업 완료 · 실패를 알려 줘요.'));
      }
    }
    function b64(s) {
      const t = atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4));
      return Uint8Array.from(t, c => c.charCodeAt(0));
    }
    // 알림 켜기 실패를 Mac 에 남긴다 (폰 화면을 볼 수 없을 때 원인을 찾으려고)
    function pushReport(step, error) {
      fetch(BASE + '/api/push/report', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ step, error: String(error).slice(0, 300) }) }).catch(() => {});
    }
    // 단계마다 시간을 재서, 응답이 없으면 어느 단계에서 멈췄는지 알려 준다
    function step(name, p, ms = 20000) {
      pushBusy = name + ' 중…'; pushHint = ''; drawPush();
      return Promise.race([p, new Promise((_, no) => setTimeout(() => no(new Error('응답이 없어요')), ms))])
        .catch(e => { throw Object.assign(new Error(e.message || String(e)), { step: name }); });
    }
    // 브라우저에 알림 허용 창을 띄워 달라고 한다. 웹앱 화면에서 창을 띄우지 못하는 브라우저(삼성 인터넷 등)가 있어,
    // 기다리는 동안 설정에서 직접 허용해도 이어서 진행하도록 상태를 계속 본다
    function askPermission() {
      if (Notification.permission !== 'default') return Promise.resolve(Notification.permission);
      const asked = Notification.requestPermission();
      return new Promise(ok => {
        const poll = setInterval(() => { if (Notification.permission !== 'default') { clearInterval(poll); ok(Notification.permission); } }, 1000);
        const hint = setTimeout(() => { if (pushBusy) { pushHint = permissionHint(); drawPush(); } }, 5000);
        Promise.resolve(asked).then(p => { clearInterval(poll); clearTimeout(hint); ok(p); }, () => {});
      });
    }
    // 다른 브라우저로 열거나 설정에 넣을 수 있게 이 페이지 주소(경로 포함)를 복사한다
    function copyOrigin() {
      const url = location.origin + BASE + '/', b = el('button', null, '주소 복사');
      b.onclick = () => copy(url).then(() => toast('주소를 복사했어요.'), () => toast('복사하지 못했어요: ' + url));
      return b;
    }
    function permissionHint() {
      return SAMSUNG ? '허용 창이 안 뜨면: 삼성 인터넷 → 메뉴(≡) → 설정 → 사이트 및 다운로드 → 사이트 알림에서 이 주소를 허용하세요. 휴대폰 설정 → 애플리케이션 → 삼성 인터넷 → 알림도 켜져 있어야 해요. 허용하면 바로 이어서 진행해요.'
        : IOS ? '허용 창이 안 뜨면: 설정 → 알림 → Claude Hub 에서 알림을 허용하세요.'
        : '허용 창이 안 뜨면: 브라우저 메뉴 → 설정 → 사이트 설정 → 알림에서 이 주소를 허용하세요. 휴대폰 설정에서 브라우저 알림도 켜져 있어야 해요. 허용하면 바로 이어서 진행해요.';
    }
    async function pushOnClick() {
      pushFail = '';
      try {
        // 버튼을 누른 그때에만 알림 허용을 묻는다
        const perm = await step('알림 허용 묻기', askPermission(), 120000);
        if (perm !== 'granted') { pushBusy = ''; drawPush(); return toast('알림을 허용하지 않았어요.'); }
        const reg = swReg || await step('서비스 워커 준비', navigator.serviceWorker.ready);
        const key = pushKey || await step('서버 열쇠 받기', fetch(BASE + '/api/push').then(async r => {
          const j = await r.json().catch(() => ({}));
          if (!r.ok || !j.key) throw new Error(j.error || '열쇠를 받지 못했어요 (' + r.status + ')');
          return j.key;
        }));
        const sub = await step('푸시 구독', reg.pushManager.getSubscription().then(s => s || reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64(key) })));
        const j = sub.toJSON();
        await step('Mac 에 등록', post('/api/push/subscribe', { endpoint: j.endpoint, p256dh: j.keys.p256dh, auth: j.keys.auth }));
        pushOn = true; pushBusy = ''; drawPush(); toast('알림을 켰어요.');
      } catch (e) {
        pushBusy = ''; pushFail = (e.step ? e.step + ': ' : '') + e.message;
        pushReport(e.step || '알림 켜기', e.message);
        drawPush(); toast('알림을 켜지 못했어요');
      }
    }
    async function pushOff() {
      try {
        const sub = swReg && await swReg.pushManager.getSubscription();
        if (sub) await sub.unsubscribe();
        await post('/api/push/unsubscribe', {});
      } catch {}
      pushOn = false; drawPush(); toast('알림을 껐어요.');
    }
    drawPush();

    applyFont();
    // 화면을 계속 켜 둔 기기도 등록 기한이 늘어나게 한다
    setInterval(() => { if (!$('app').hidden) fetch(BASE + '/api/me').then(r => { if (r.status === 401) location.reload(); }, () => {}); }, 6 * 3600e3);
    const code = /^#pair=([0-9a-f]{32})$/.exec(location.hash);
    // 알림을 눌러 연 주소 (#s=세션)
    var goto = (/^#s=([\w-]+)$/.exec(location.hash) || [])[1] || null;
    if (location.hash) history.replaceState(null, '', BASE + '/');
    // 등록 주소로 열었어도 이미 등록된 브라우저면 등록을 건너뛴다
    if (APP_ONLY) showInstall();
    else if (code) fetch(BASE + '/api/me').then(r => r.ok ? start() : showPair(code[1]), () => showPair(code[1]));
    else start();
    """#
}
