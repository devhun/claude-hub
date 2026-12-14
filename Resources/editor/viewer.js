// 파일 탭의 코드 보기. 앱(CodeViewer.swift)이 show(경로, 내용) 을 부른다. 지금은 보기 전용이다
const tell = m => webkit.messageHandlers.hub.postMessage(m);
addEventListener('error', e => tell({ error: String(e.message || e.type) }));
addEventListener('unhandledrejection', e => tell({ error: String(e.reason) }));

let editor, model, current = null;
/** TypeScript 분석기 기본 설정: 최신 문법, 번들러 방식 import 찾기 */
const baseOptions = { target: 99, module: 99, moduleResolution: 100, jsx: 4, allowJs: true, allowNonTsExtensions: true, allowImportingTsExtensions: true, noEmit: true, esModuleInterop: true };
/** 파일별로 보던 위치 (다시 열면 그 자리로) */
const states = new Map();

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
    readOnlyMessage: { value: '지금은 보기만 할 수 있어요.' },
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
  tell({ ready: true });
});

/** 파일을 보여 주고 언어 이름을 돌려준다. 같은 파일이면 보던 자리를 지키고 내용만 바꾼다 */
function show(path, text, at) {
  if (path === current && model) {
    if (model.getValue() !== text) { const s = editor.saveViewState(); model.setValue(text); editor.restoreViewState(s); active?.doc === model && active.change(); }
  } else {
    attach(null);
    if (current) states.set(current, editor.saveViewState());
    const old = model;
    const uri = monaco.Uri.file(path);
    // 미리보기로 만들어 둔 것이 있으면 버리고 새로 만든다
    for (const m of monaco.editor.getModels()) if (m !== old && m.uri.scheme === 'file' && m.uri.path === uri.path) m.dispose();
    model = monaco.editor.createModel(text, undefined, uri);
    editor.setModel(model);
    old?.dispose();
    current = path;
    const s = states.get(path);
    if (s) editor.restoreViewState(s); else editor.setScrollPosition({ scrollTop: 0, scrollLeft: 0 });
  }
  if (at?.length) {
    const p = { lineNumber: at[0], column: at[1] };
    editor.setPosition(p); editor.revealPositionInCenterIfOutsideViewport(p); editor.focus();
  }
  const id = model.getLanguageId();
  return [id, id === 'plaintext' ? '' : monaco.languages.getLanguages().find(l => l.id === id && l.aliases?.length)?.aliases[0] ?? id];
}

/** 프로젝트 파일: 경로 → 내용 */
const libs = new Map();

/** TypeScript 분석기에 프로젝트의 다른 파일과 tsconfig 설정을 넣는다 (바뀐 것만 받는다) */
function setProject(root, options, changed, removed, fresh) {
  if (fresh) libs.clear();
  for (const p of removed) libs.delete(p);
  for (const [p, t] of Object.entries(changed)) libs.set(p, t);
  for (const m of monaco.editor.getModels()) {
    if (m === model || m.uri.scheme !== 'file') continue;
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
