// 언어 서버와 편집기를 잇는다. 메시지는 앱(LanguageServers.swift)이 서버 프로세스와 주고받아 준다
const clients = new Map();
const provided = new Set();

class Client {
  constructor(info) {
    Object.assign(this, info);
    this.pending = new Map(); this.next = 1; this.doc = null; this.tasks = new Map();
    const uri = monaco.Uri.file(info.root).toString();
    const links = { linkSupport: true };
    this.ready = this.request('initialize', {
      processId: info.pid, clientInfo: { name: 'Claude Hub' }, locale: 'ko', rootUri: uri, rootPath: info.root,
      workspaceFolders: [{ uri, name: info.root.split('/').pop() }], initializationOptions: info.options,
      capabilities: {
        textDocument: {
          synchronization: {}, hover: { contentFormat: ['markdown', 'plaintext'] }, definition: links, typeDefinition: links, implementation: links,
          references: {}, documentHighlight: {}, documentSymbol: { hierarchicalDocumentSymbolSupport: true },
        },
        workspace: { configuration: true, workspaceFolders: true, didChangeConfiguration: {}, didChangeWatchedFiles: { dynamicRegistration: true } },
        window: { workDoneProgress: true },
      },
    }).then(r => {
      this.can = r.capabilities;
      this.notify('initialized', {});
      this.notify('workspace/didChangeConfiguration', { settings: info.settings });
      this.say(null);
    });
    this.ready.catch(() => {});
  }
  post(m) { webkit.messageHandlers.lsp.postMessage({ key: this.key, json: JSON.stringify({ jsonrpc: '2.0', ...m }) }); }
  notify(method, params) { this.post({ method, params }); }
  request(method, params, token) {
    const id = this.next++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      token?.onCancellationRequested(() => { if (this.pending.delete(id)) { this.notify('$/cancelRequest', { id }); resolve(null); } });
      this.post({ id, method, params });
    });
  }
  say(text) { webkit.messageHandlers.lsp.postMessage({ key: this.key, activity: text ?? '' }); }

  receive(m) {
    if (m.method && m.id !== undefined) return this.post({ id: m.id, result: this.answer(m.method, m.params) });
    if (m.method === '$/progress') {
      const { token, value } = m.params;
      if (value.kind === 'end') this.tasks.delete(token);
      else this.tasks.set(token, (value.title ?? this.tasks.get(token)?.split(' · ')[0] ?? '') + (value.percentage ? ` · ${Math.round(value.percentage)}%` : ''));
      return this.say([...this.tasks.values()].pop());
    }
    const p = this.pending.get(m.id);
    if (!p || m.method) return;
    this.pending.delete(m.id);
    if (m.error) p.reject(new Error(m.error.message)); else p.resolve(m.result);
  }
  answer(method, params) {
    if (method === 'workspace/configuration') return params.items.map(i => (i.section ?? '').split('.').filter(Boolean).reduce((o, k) => o?.[k], this.settings) ?? null);
    if (method === 'workspace/workspaceFolders') return [{ uri: monaco.Uri.file(this.root).toString(), name: this.root.split('/').pop() }];
    // 보기 전용이라 서버가 파일을 고치게 하지 않는다
    if (method === 'workspace/applyEdit') return { applied: false };
    return null;
  }

  open(m, language) {
    this.doc = m; this.version = 1;
    this.ready.then(() => this.doc === m && !m.isDisposed() && this.notify('textDocument/didOpen', { textDocument: { uri: m.uri.toString(), languageId: language, version: 1, text: m.getValue() } }), () => {});
  }
  change() { const m = this.doc; this.ready.then(() => this.doc === m && this.notify('textDocument/didChange', { textDocument: { uri: m.uri.toString(), version: ++this.version }, contentChanges: [{ text: m.getValue() }] }), () => {}); }
  close() { const m = this.doc; if (!m) return; const uri = m.uri.toString(); this.doc = null; this.ready.then(() => this.notify('textDocument/didClose', { textDocument: { uri } }), () => {}); }
}

/** 지금 보는 파일을 맡은 서버 */
let active = null;

/** 열린 파일을 서버에 알린다. info 가 없으면 맡을 서버가 없다 */
function attach(info) {
  const c = info && (clients.get(info.key) ?? clients.set(info.key, new Client(info)).get(info.key));
  if (c && c === active && c.doc === model) return;
  active?.close();
  active = c || null;
  if (!c) return;
  provide(info.languages);
  c.open(model, info.language);
}
function lspReceive(key, json) { clients.get(key)?.receive(JSON.parse(json)); }
function lspClosed(key) {
  const c = clients.get(key);
  clients.delete(key);
  if (active === c) active = null;
  c?.pending.forEach(p => p.reject(new Error('closed')));
}
/** 디스크에서 바뀐 파일 (2: 바뀜, 3: 지워짐) */
function filesChanged(list) {
  for (const c of clients.values()) {
    const changes = list.filter(f => f.path.startsWith(c.root + '/')).map(f => ({ uri: monaco.Uri.file(f.path).toString(), type: f.type }));
    if (changes.length) c.ready.then(() => c.notify('workspace/didChangeWatchedFiles', { changes }), () => {});
  }
  // 미리보기용으로 읽어 둔 것만 버린다 (고치던 파일은 지킨다)
  for (const m of monaco.editor.getModels()) if (m !== model && !isKept(m) && list.some(f => f.path === m.uri.path)) m.dispose();
}

const toRange = r => new monaco.Range(r.start.line + 1, r.start.character + 1, r.end.line + 1, r.end.character + 1);

/** 서버가 준 주소 원문. 편집기를 거치면 특수문자가 바뀌어 서버가 못 알아본다 */
const original = new Map();

/** 미리보기 창에 띄울 파일을 미리 읽어 둔다 */
async function ensure(uri) {
  if (monaco.editor.getModel(uri)) return true;
  let text, language;
  try {
    if (uri.scheme === 'file') text = await webkit.messageHandlers.read.postMessage(uri.path);
    // 소스가 없는 Java 라이브러리는 서버가 클래스 파일에서 만들어 준다
    else if (uri.scheme === 'jdt') { text = await active?.request('java/classFileContents', { uri: original.get(uri.toString()) }); language = 'java'; }
  } catch { }
  if (typeof text !== 'string') return false;
  if (!monaco.editor.getModel(uri)) monaco.editor.createModel(text, language, uri);
  return true;
}
async function locations(r) {
  const list = (Array.isArray(r) ? r : r ? [r] : []).slice(0, 500).map(l => ({
    uri: monaco.Uri.parse(l.targetUri ?? l.uri), range: toRange(l.targetSelectionRange ?? l.range),
    originSelectionRange: l.originSelectionRange && toRange(l.originSelectionRange),
  }));
  for (const l of Array.isArray(r) ? r : r ? [r] : []) { const u = l.targetUri ?? l.uri; if (!u.startsWith('file:')) original.set(monaco.Uri.parse(u).toString(), u); }
  const ok = new Map();
  for (const u of new Map(list.map(l => [l.uri.toString(), l.uri])).values()) if (ok.size < 100) ok.set(u.toString(), await ensure(u));
  return list.filter(l => ok.get(l.uri.toString()));
}

function provide(languages) {
  const L = monaco.languages;
  const ask = async (m, p, can, method, extra, token) => {
    const c = active;
    if (!c || c.doc !== m) return null;
    try {
      await c.ready;
      if (!c.can[can]) return null;
      return await c.request('textDocument/' + method, { textDocument: { uri: m.uri.toString() }, ...(p && { position: { line: p.lineNumber - 1, character: p.column - 1 } }), ...extra }, token);
    } catch { return null; }
  };
  for (const id of languages) {
    if (provided.has(id)) continue;
    provided.add(id);
    L.registerHoverProvider(id, { async provideHover(m, p, t) {
      const r = await ask(m, p, 'hoverProvider', 'hover', {}, t);
      const parts = r ? [r.contents].flat().map(c => typeof c === 'string' ? c : c.language ? '```' + c.language + '\n' + c.value + '\n```' : c.kind === 'plaintext' ? '```\n' + c.value + '\n```' : c.value).filter(Boolean) : [];
      return parts.length ? { contents: parts.map(value => ({ value })), range: r.range && toRange(r.range) } : null;
    } });
    L.registerDefinitionProvider(id, { provideDefinition: async (m, p, t) => locations(await ask(m, p, 'definitionProvider', 'definition', {}, t)) });
    L.registerTypeDefinitionProvider(id, { provideTypeDefinition: async (m, p, t) => locations(await ask(m, p, 'typeDefinitionProvider', 'typeDefinition', {}, t)) });
    L.registerImplementationProvider(id, { provideImplementation: async (m, p, t) => locations(await ask(m, p, 'implementationProvider', 'implementation', {}, t)) });
    L.registerReferenceProvider(id, { provideReferences: async (m, p, c, t) => locations(await ask(m, p, 'referencesProvider', 'references', { context: { includeDeclaration: c.includeDeclaration } }, t)) });
    L.registerDocumentHighlightProvider(id, { async provideDocumentHighlights(m, p, t) {
      return (await ask(m, p, 'documentHighlightProvider', 'documentHighlight', {}, t))?.map(h => ({ range: toRange(h.range), kind: (h.kind ?? 1) - 1 }));
    } });
    L.registerDocumentSymbolProvider(id, { async provideDocumentSymbols(m, t) {
      const map = s => ({ name: s.name, detail: s.detail ?? '', kind: s.kind - 1, tags: [], range: toRange(s.range ?? s.location.range), selectionRange: toRange(s.selectionRange ?? s.location.range), children: s.children?.map(map) });
      return (await ask(m, null, 'documentSymbolProvider', 'documentSymbol', {}, t))?.map(map);
    } });
  }
}
