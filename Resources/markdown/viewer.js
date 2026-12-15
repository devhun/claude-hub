// 파일 탭의 Markdown 보기: GitHub 과 같은 방식(CommonMark·GFM + 섞인 HTML)으로 그린다.
// 앱이 render(본문, 파일이 있는 폴더, 이동할 제목) 을 부르고, 링크를 누르면 앱에 알린다
'use strict';

const md = window.markdownit({
  html: true,          // README 에 섞인 <p align>, <img width>, <table> 등을 그대로 쓴다 (아래에서 걸러 냄)
  linkify: true,
  highlight(code, lang) {
    const l = (lang || '').trim().split(/\s+/)[0].toLowerCase();
    if (l && window.hljs.getLanguage(l)) {
      try { return '<pre><code class="hljs language-' + l + '">' + window.hljs.highlight(code, { language: l, ignoreIllegals: true }).value + '</code></pre>'; } catch (e) {}
    }
    return '';
  },
}).use(window.markdownitFootnote).use(window.markdownitTaskLists, { enabled: false });

let base = '/';
let current = '';
const post = m => window.webkit.messageHandlers.md.postMessage(m);
const doc = () => document.getElementById('doc');

/** 상대 경로를 이 파일 폴더 기준 절대 경로로 */
function resolve(rel) {
  let p = rel;
  try { p = decodeURIComponent(rel); } catch (e) {}
  const parts = (p.startsWith('/') ? [] : base.split('/')).concat(p.split('/'));
  const out = [];
  for (const s of parts) {
    if (!s || s === '.') continue;
    if (s === '..') out.pop(); else out.push(s);
  }
  return '/' + out.join('/');
}
const external = s => /^[a-z][a-z0-9+.-]*:/i.test(s) || s.startsWith('//');
const local = path => 'claudehub-md://file' + path.split('/').map(encodeURIComponent).join('/');

/** GitHub 과 같은 제목 id (영문은 소문자, 문장 부호는 빼고 띄어쓰기는 -) */
function slug(text, seen) {
  const s = text.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, '').replace(/ /g, '-');
  const n = seen.get(s) || 0;
  seen.set(s, n + 1);
  return n ? s + '-' + n : s;
}

const ALERTS = { NOTE: 'Note', TIP: 'Tip', IMPORTANT: 'Important', WARNING: 'Warning', CAUTION: 'Caution' };

function polish(root) {
  // 제목에 GitHub 과 같은 id 를 붙여 #링크로 이동할 수 있게
  const seen = new Map();
  for (const h of root.querySelectorAll('h1, h2, h3, h4, h5, h6')) if (!h.id) h.id = slug(h.textContent, seen);
  // > [!WARNING] 같은 알림 상자
  for (const q of root.querySelectorAll('blockquote')) {
    const p = q.firstElementChild;
    const m = p && p.tagName === 'P' && /^\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/i.exec(p.textContent);
    if (!m) continue;
    const kind = m[1].toUpperCase();
    // 표시 줄([!WARNING])만 지운다
    const first = p.firstChild;
    if (first && first.nodeType === 3) first.textContent = first.textContent.replace(/^\s*\[![A-Za-z]+\]\s*/, '');
    if (p.firstChild && p.firstChild.nodeName === 'BR') p.firstChild.remove();
    if (!p.textContent.trim() && !p.querySelector('img')) p.remove();
    const box = document.createElement('div');
    box.className = 'markdown-alert markdown-alert-' + kind.toLowerCase();
    const title = document.createElement('p');
    title.className = 'markdown-alert-title';
    title.textContent = ALERTS[kind];
    box.append(title, ...q.childNodes);
    q.replaceWith(box);
  }
  // 이 Mac 의 그림은 앱을 거쳐 읽는다 (인터넷 그림은 그대로 받는다)
  for (const img of root.querySelectorAll('img[src]')) {
    const src = img.getAttribute('src');
    if (!external(src)) img.src = local(resolve(src.split(/[?#]/)[0]));
    img.addEventListener('error', () => img.classList.add('broken'), { once: true });
  }
  for (const s of root.querySelectorAll('source[srcset]')) {
    const src = s.getAttribute('srcset').trim().split(/\s+/)[0];
    if (!external(src)) s.srcset = local(resolve(src.split(/[?#]/)[0]));
  }
}

function jump(anchor) {
  if (!anchor) return false;
  let id = anchor;
  try { id = decodeURIComponent(anchor); } catch (e) {}
  const el = document.getElementById(id) || document.getElementById('user-content-' + id)
    || document.getElementById(id.toLowerCase()) || document.querySelector('[name="' + CSS.escape(id) + '"]');
  if (!el) return false;
  el.scrollIntoView({ block: 'start' });
  el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash');
  return true;
}

/** 앱이 부른다. 같은 파일을 다시 그릴 때(내용이 바뀜)는 보던 자리를 지킨다 */
window.render = (text, path, anchor, keep) => {
  current = path;
  base = path.replace(/\/[^/]*$/, '') || '/';
  const y = window.scrollY;
  const html = window.DOMPurify.sanitize(md.render(text), {
    ADD_ATTR: ['align', 'target'],
    FORBID_TAGS: ['style', 'form', 'button', 'textarea', 'select'],
    FORBID_ATTR: ['style'],
  });
  const d = doc();
  d.innerHTML = html;
  polish(d);
  if (!jump(anchor)) window.scrollTo(0, keep ? y : 0);
};
window.jump = jump;

document.addEventListener('click', e => {
  const a = e.target.closest('a[href]');
  if (!a) return;
  e.preventDefault();
  const h = a.getAttribute('href');
  if (h.startsWith('#')) { jump(h.slice(1)); return; }
  if (external(h)) { post({ open: h.startsWith('//') ? 'https:' + h : h }); return; }
  const [path, frag] = h.split('#');
  const file = resolve(path.split('?')[0]);
  if (file === current) { jump(frag); return; }
  post({ file, anchor: frag || '' });
});

addEventListener('DOMContentLoaded', () => post({ ready: true }));
