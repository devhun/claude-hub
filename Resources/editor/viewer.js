// 파일 탭의 코드 보기. 앱(CodeViewer.swift)이 show(경로, 내용) 을 부른다. 지금은 보기 전용이다
const tell = m => webkit.messageHandlers.hub.postMessage(m);
addEventListener('error', e => tell({ error: String(e.message || e.type) }));
addEventListener('unhandledrejection', e => tell({ error: String(e.reason) }));

let editor, model, current = null;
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
    d?.setCompilerOptions({ ...d.getCompilerOptions(), allowJs: true, jsx: 2, allowNonTsExtensions: true });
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
  tell({ ready: true });
});

/** 파일을 보여 주고 언어 이름을 돌려준다. 같은 파일이면 보던 자리를 지키고 내용만 바꾼다 */
function show(path, text) {
  if (path === current && model) {
    if (model.getValue() !== text) { const s = editor.saveViewState(); model.setValue(text); editor.restoreViewState(s); }
  } else {
    if (current) states.set(current, editor.saveViewState());
    const old = model;
    model = monaco.editor.createModel(text, undefined, monaco.Uri.file(path));
    editor.setModel(model);
    old?.dispose();
    current = path;
    const s = states.get(path);
    if (s) editor.restoreViewState(s); else editor.setScrollPosition({ scrollTop: 0, scrollLeft: 0 });
  }
  const id = model.getLanguageId();
  return id === 'plaintext' ? '' : monaco.languages.getLanguages().find(l => l.id === id && l.aliases?.length)?.aliases[0] ?? id;
}
