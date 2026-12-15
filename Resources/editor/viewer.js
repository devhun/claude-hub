// 파일 탭의 코드 보기·편집. 앱(CodeViewer.swift)이 show(경로, 내용) 을 부르고, ⌘S 로 저장하면 앱에 내용을 넘긴다
const tell = m => webkit.messageHandlers.hub.postMessage(m);
addEventListener('error', e => tell({ error: String(e.message || e.type) }));
addEventListener('unhandledrejection', e => tell({ error: String(e.reason) }));

let editor, model, current = null;
/** TypeScript 분석기 기본 설정: 최신 문법, 번들러 방식 import 찾기 */
const baseOptions = { target: 99, module: 99, moduleResolution: 100, jsx: 4, allowJs: true, allowNonTsExtensions: true, allowImportingTsExtensions: true, noEmit: true, esModuleInterop: true };
/** 파일별로 보던 위치 (다시 열면 그 자리로) */
const states = new Map();
/** 저장하지 않은 채 다른 파일로 넘어간 모델 (경로 → 모델). 고친 내용과 실행 취소 기록을 지킨다 */
const kept = new Map();
const isDirty = m => !!m && !m.isDisposed() && m.getAlternativeVersionId() !== m.hubSavedVersion;
const isKept = m => [...kept.values()].includes(m);

/** 편집 상태를 붙인다. saved 는 마지막으로 디스크에서 읽거나 저장한 내용 */
function track(m, path, saved) {
  m.hubPath = path; m.hubSaved = saved; m.hubSavedVersion = m.getAlternativeVersionId(); m.hubDirty = false;
  let timer;
  m.onDidChangeContent(() => {
    flag(m);
    // 언어 서버에는 잠깐 멈췄을 때 한 번에 알린다
    clearTimeout(timer);
    timer = setTimeout(() => { if (active?.doc === m) active.change(); }, 250);
  });
}
function flag(m) {
  const d = isDirty(m);
  if (d !== m.hubDirty) { m.hubDirty = d; tell({ dirty: m.hubPath, on: d }); }
}
function markSaved(m, text) { m.hubSaved = text; m.hubSavedVersion = m.getAlternativeVersionId(); flag(m); }
const modelOf = path => (model?.hubPath === path ? model : kept.get(path));

/** 앱이 저장할 내용을 가져간다: [내용, 바탕(마지막으로 읽은 디스크 내용)] */
function textOf(path) { const m = modelOf(path); return m ? [m.getValue(), m.hubSaved] : null; }
/** 저장을 마쳤다 */
function saved(path, text) {
  const m = modelOf(path);
  if (!m) return;
  markSaved(m, text);
  if (m !== model && !isDirty(m)) { kept.delete(path); m.dispose(); }
}
/** 디스크 내용으로 바꾼다 (실행 취소로 되돌릴 수 있게 편집으로 넣는다) */
function reload(path, text) {
  const m = modelOf(path);
  if (!m) return;
  // 앞뒤로 경계를 둬 ⌘Z 한 번에 불러오기만 되돌린다 (고친 내용이 돌아온다)
  const edit = [{ range: m.getFullModelRange(), text, forceMoveMarkers: true }];
  if (m === model) { editor.pushUndoStop(); editor.executeEdits('reload', edit); editor.pushUndoStop(); }
  else { m.pushStackElement(); m.pushEditOperations([], edit, () => null); m.pushStackElement(); }
  markSaved(m, text);
}
/** 저장 전에 prettier 로 정리한 결과를 넣는다. 그 사이 더 고쳤으면 넣지 않는다 (false).
 *  바뀐 부분만 바꿔 커서·스크롤을 지키고, ⌘Z 한 번에 정리만 되돌린다 */
function format(path, before, after) {
  const m = modelOf(path);
  if (!m || m.getValue() !== before) return false;
  let a = 0, b = 0;
  while (a < before.length && a < after.length && before[a] === after[a]) a++;
  while (b < before.length - a && b < after.length - a && before[before.length - 1 - b] === after[after.length - 1 - b]) b++;
  const s = m.getPositionAt(a), e = m.getPositionAt(before.length - b);
  const range = { startLineNumber: s.lineNumber, startColumn: s.column, endLineNumber: e.lineNumber, endColumn: e.column };
  const edit = [{ range, text: after.slice(a, after.length - b) }];
  if (m === model) { editor.pushUndoStop(); editor.executeEdits('prettier', edit); editor.pushUndoStop(); }
  else { m.pushStackElement(); m.pushEditOperations([], edit, () => null); m.pushStackElement(); }
  return true;
}
/** 디스크가 바뀌었지만 고친 내용을 지킨다. 저장하면 이 디스크 내용 위에 덮어쓴다 */
function keepMine(path, text) { const m = modelOf(path); if (m) m.hubSaved = text; }
/** 고친 내용을 버린다 */
function discard(path) {
  const m = modelOf(path);
  if (!m) return;
  if (m === model) { m.setValue(m.hubSaved); markSaved(m, m.hubSaved); }
  else { kept.delete(path); m.dispose(); tell({ dirty: path, on: false }); }
}

// 한국어 글은 index.html 에서 먼저 읽는다 (로더의 언어 설정으로 읽으면 0.58 에서는 끝나지 않는다)
require.config({ paths: { vs: 'monaco/vs' } });
require(['vs/editor/editor.main'], main => {
  const monaco = self.monaco || main;
  self.monaco = monaco;
  // Monaco 가 모르는 확장자·파일 이름
  for (const [id, extensions, filenames] of [
    ['shell', ['.zsh', '.bash', '.fish', '.command'], ['.zshrc', '.bashrc', '.zprofile', '.bash_profile', '.profile']],
    ['ini', ['.toml', '.env', '.conf', '.cfg', '.properties', '.editorconfig'], ['.env', '.gitconfig', '.npmrc', '.env.local', '.env.example']],
    ['json', ['.jsonl', '.jsonc', '.resolved', '.webmanifest'], ['.prettierrc', '.eslintrc', '.babelrc']],
    ['xml', ['.plist', '.entitlements', '.storyboard', '.xib', '.csproj'], []],
    ['html', ['.vue', '.svelte'], []],
    ['java', ['.gradle', '.groovy'], ['Jenkinsfile']],
    ['ruby', [], ['Podfile', 'Fastfile', 'Gemfile', 'Brewfile']],
  ]) monaco.languages.register({ id, extensions, filenames });

  // 파일 하나만 열어 import 를 찾지 못하므로 오류 표시는 끄고, 힌트·정의 이동만 쓴다
  const ts = monaco.typescript || monaco.languages.typescript;
  for (const d of [ts?.typescriptDefaults, ts?.javascriptDefaults]) {
    d?.setDiagnosticsOptions({ noSemanticValidation: true, noSyntaxValidation: true, noSuggestionDiagnostics: true });
    d?.setCompilerOptions(baseOptions);
  }
  const json = monaco.json || monaco.languages.json;
  json?.jsonDefaults?.setDiagnosticsOptions({ validate: false, allowComments: true, enableSchemaRequest: false });

  // 대화·터미널과 같은 바탕색
  monaco.editor.defineTheme('hub', { base: 'vs-dark', inherit: true, rules: [], colors: {
    'editor.background': '#1c1c1f', 'editorGutter.background': '#1c1c1f', 'minimap.background': '#1c1c1f', 'editorStickyScroll.background': '#1c1c1f',
  } });
  editor = monaco.editor.create(document.getElementById('editor'), {
    model: null, theme: 'hub', readOnly: true, domReadOnly: true, automaticLayout: true,
    readOnlyMessage: { value: '이 파일은 고칠 수 없어요.' },
    fontFamily: 'ui-monospace, Menlo, monospace', fontSize: 13, lineHeight: 20,
    scrollBeyondLastLine: false, smoothScrolling: true, renderLineHighlight: 'all', padding: { top: 8, bottom: 8 },
    unicodeHighlight: { ambiguousCharacters: false, nonBasicASCII: false }, lightbulb: { enabled: 'off' },
  });
  // 정의·참조가 다른 자리에 있으면 앱이 파일을 열고 지나온 자리를 기억한다
  monaco.editor.registerEditorOpener({ openCodeEditor(source, uri, at) {
    // 내장 타입 선언(/lib.dom.d.ts 등)과 Java 라이브러리는 디스크에 없으니 그 자리에서 펼쳐 보여 준다
    if (uri.scheme !== 'file' || /^\/lib\.[^/]*\.ts$/.test(uri.path)) { source.trigger('hub', 'editor.action.peekDefinition'); return true; }
    const p = source.getPosition();
    tell({ open: uri.path, at: [at?.startLineNumber ?? at?.lineNumber ?? 1, at?.startColumn ?? at?.column ?? 1], from: p && [p.lineNumber, p.column] });
    return true;
  } });
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS, () => { if (current) tell({ save: current }); });
  tell({ ready: true });
});

/** 파일을 보여 주고 [언어 id, 언어 이름, 충돌] 을 돌려준다. 같은 파일이면 보던 자리를 지키고 내용만 바꾼다.
 *  고치던 파일의 디스크 내용이 그 사이 바뀌었으면 고친 내용을 지키고 충돌로 알린다 */
function show(path, text, at, editable) {
  let conflict = false;
  if (path === current && model) {
    if (isDirty(model)) {
      if (model.getValue() === text) markSaved(model, text);
      else conflict = text !== model.hubSaved;
    } else if (model.getValue() !== text) {
      const s = editor.saveViewState(); model.setValue(text); markSaved(model, text); editor.restoreViewState(s);
      active?.doc === model && active.change();
    }
  } else {
    attach(null);
    if (current) states.set(current, editor.saveViewState());
    const old = model;
    if (old && isDirty(old)) kept.set(current, old);
    const uri = monaco.Uri.file(path);
    const k = kept.get(path);
    if (k) {
      kept.delete(path);
      model = k;
      if (k.getValue() === text) markSaved(k, text); else conflict = text !== k.hubSaved;
    } else {
      // 미리보기로 만들어 둔 것이 있으면 버리고 새로 만든다
      for (const m of monaco.editor.getModels()) if (m !== old && !isKept(m) && m.uri.scheme === 'file' && m.uri.path === uri.path) m.dispose();
      model = monaco.editor.createModel(text, undefined, uri);
      track(model, path, text);
    }
    editor.setModel(model);
    if (old && old !== model && !isKept(old)) old.dispose();
    current = path;
    const s = states.get(path);
    if (s) editor.restoreViewState(s); else editor.setScrollPosition({ scrollTop: 0, scrollLeft: 0 });
  }
  editor.updateOptions({ readOnly: !editable, domReadOnly: !editable });
  if (at?.length) {
    const p = { lineNumber: at[0], column: at[1] };
    editor.setPosition(p); editor.revealPositionInCenterIfOutsideViewport(p); editor.focus();
  }
  const id = model.getLanguageId();
  return [id, id === 'plaintext' ? '' : monaco.languages.getLanguages().find(l => l.id === id && l.aliases?.length)?.aliases[0] ?? id, conflict];
}

/** 프로젝트 파일: 경로 → 내용 */
const libs = new Map();

/** TypeScript 분석기에 프로젝트의 다른 파일과 tsconfig 설정을 넣는다 (바뀐 것만 받는다) */
function setProject(root, options, changed, removed, fresh) {
  if (fresh) libs.clear();
  for (const p of removed) libs.delete(p);
  for (const [p, t] of Object.entries(changed)) libs.set(p, t);
  for (const m of monaco.editor.getModels()) {
    if (m === model || isKept(m) || m.uri.scheme !== 'file') continue;
    if (changed[m.uri.path] !== undefined) m.setValue(changed[m.uri.path]); else if (removed.includes(m.uri.path)) m.dispose();
  }
  // 분석기는 파일을 주소 글자로 찾는다. 폴더 이름의 @·[ ] 등이 주소에서는 바뀌므로 두 가지 이름을 모두 알려 준다
  const url = p => monaco.Uri.file(p).toString(), base = url(root);
  const all = [];
  for (const [p, content] of libs) {
    const a = url(p), b = p.startsWith(root + '/') ? base + p.slice(root.length) : 'file://' + p;
    if (a !== b && p.includes('/node_modules/')) all.push({ content, filePath: b });
    else { all.push({ content, filePath: a }); if (a !== b) all.push({ content, filePath: b }); }
  }
  const o = { ...baseOptions, ...options };
  if (o.baseUrl) o.baseUrl = url(o.baseUrl);
  if (o.paths) o.paths = Object.fromEntries(Object.entries(o.paths).map(([k, v]) => [k, v.map(p => base + (p.startsWith(root + '/') ? p.slice(root.length) : '/' + relative(root, p)))]));
  const ts = monaco.typescript || monaco.languages.typescript;
  for (const d of [ts.typescriptDefaults, ts.javascriptDefaults]) { d.setCompilerOptions(o); d.setExtraLibs(all); }
}

function relative(from, to) {
  const a = from.split('/'), b = to.split('/');
  while (a.length && a[0] === b[0]) { a.shift(); b.shift(); }
  return [...a.map(() => '..'), ...b].join('/');
}
