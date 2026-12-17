// 파일 탭 보기의 찾기 (⌘F). Markdown 보기는 페이지에서, HTML 미리보기는 페이지와 따로 떨어진 곳(앱 전용)에서 돈다.
// 찾은 곳을 <mark> 로 감싸 모두 칠하고 지금 곳은 진하게 한다. 대소문자는 가리지 않는다.
// 페이지의 CSP 에 막히지 않게 색은 style 속성 대신 요소에 직접 준다
(() => {
  'use strict';
  const ALL = 'rgba(255, 213, 0, .45)', NOW = '#ff9632';
  let marks = [];
  let at = -1;
  const root = () => document.getElementById('doc') || document.body;

  function clear() {
    for (const m of marks) {
      const p = m.parentNode;
      if (!p) continue;
      p.replaceChild(document.createTextNode(m.textContent), m);
      p.normalize();
    }
    marks = [];
    at = -1;
  }
  function show(scroll) {
    marks.forEach((m, i) => {
      m.style.background = i === at ? NOW : ALL;
      m.style.color = i === at ? '#000' : 'inherit';
    });
    if (scroll && at >= 0) marks[at].scrollIntoView({ block: 'center' });
    return { total: marks.length, index: at + 1 };
  }
  window.hubFind = (q, scroll, keep) => {
    clear();
    const needle = q.toLocaleLowerCase();
    const r = root();
    if (!needle || !r) return { total: 0, index: 0 };
    const walker = document.createTreeWalker(r, NodeFilter.SHOW_TEXT, {
      acceptNode: n => n.nodeValue && !n.parentElement.closest('script, style, noscript, template') ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT,
    });
    const nodes = [];
    for (let n = walker.nextNode(); n; n = walker.nextNode()) nodes.push(n);
    for (const n of nodes) {
      const hay = n.nodeValue.toLocaleLowerCase();
      const len = n.nodeValue.length;
      let from = 0, i, node = n;
      // 글 노드를 앞에서부터 잘라 가며 감싼다
      while ((i = hay.indexOf(needle, from)) >= 0) {
        const hit = node.splitText(i - (len - node.nodeValue.length));
        node = hit.splitText(needle.length);
        const m = document.createElement('mark');
        m.style.borderRadius = '2px';
        hit.parentNode.replaceChild(m, hit);
        m.appendChild(hit);
        marks.push(m);
        from = i + needle.length;
      }
    }
    if (!marks.length) return { total: 0, index: 0 };
    // 다시 그린 뒤에는 보던 번호를 지키고, 새로 찾으면 화면에 보이는 첫 곳부터
    if (keep > 0) at = Math.min(keep, marks.length) - 1;
    else {
      at = marks.findIndex(m => m.getBoundingClientRect().bottom > 0);
      if (at < 0) at = 0;
    }
    return show(scroll);
  };
  window.hubFindStep = d => {
    if (!marks.length) return { total: 0, index: 0 };
    at = (at + d + marks.length) % marks.length;
    return show(true);
  };
  window.hubFindClear = clear;
})();
