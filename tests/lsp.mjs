// Run from any directory with node tests/lsp.mjs <path-to-slopifc-lsp>.
// Drive the native binary directly. All edits remain in the editor's buffers.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync,mkdtempSync,writeFileSync,unlinkSync,rmdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { once } from 'node:events';

const root = fileURLToPath(new URL('../', import.meta.url));
const binary = process.argv[2] || resolve(root, 'zig-out/bin/slopifc-lsp' + (process.platform === 'win32' ? '.exe' : ''));
const server = spawn(resolve(binary), [], { cwd: root, stdio: ['pipe', 'pipe', 'inherit'] });
const closed = once(server, 'close');
const diagnostics = new Map();
let input = Buffer.alloc(0);
let pending;
let nextId = 0;
server.once('close', code => {
  if (pending) pending.reject(new Error('LSP exited during ' + pending.method + ' (status ' + code + ')'));
});
const watchdog = setTimeout(() => {
  server.kill();
  throw new Error('Timed out waiting for ' + (pending?.method ?? 'server shutdown'));
}, 30000);

// UTF-8 byte lengths on the wire, UTF-16 code units inside document positions.
server.stdout.on('data', chunk => {
  input = Buffer.concat([input, chunk]);
  for (;;) {
    const header = input.indexOf('\r\n\r\n');
    if (header < 0) return;
    const length = input.toString('ascii', 0, header).match(/^Content-Length: *(\d+)\s*$/im);
    assert.ok(length, 'Missing LSP Content-Length on stdout');
    const end = header + 4 + Number(length[1]);
    if (input.length < end) return;
    const message = JSON.parse(input.toString('utf8', header + 4, end));
    input = input.subarray(end);
    assert.equal(message.jsonrpc, '2.0');
    if (message.method === 'textDocument/publishDiagnostics') {
      diagnostics.set(normalize(message.params.uri), message.params);
    } else if ('id' in message) {
      assert.equal(message.id, pending?.id, 'Unexpected response');
      const { accept, reject, method } = pending;
      pending = undefined;
      if (message.error) reject(new Error(method + ': ' + message.error.message, { cause: message.error }));
      else accept(message.result);
    }
  }
});

function send(method, params, id) {
  const body = JSON.stringify({ jsonrpc: '2.0', id, method, params });
  server.stdin.write('Content-Length: ' + Buffer.byteLength(body) + '\r\n\r\n' + body);
}
function request(method, params) {
  assert.equal(pending, undefined);
  return new Promise((accept, reject) => {
    pending = { accept, reject, method, id: ++nextId };
    send(method, params, nextId);
  });
}
function normalize(uri) {
  const path = fileURLToPath(uri);
  return process.platform === 'win32' ? path.toLowerCase() : path;
}
function document(path) {
  const uri = pathToFileURL(resolve(root, 'examples', path)).href;
  const original = readFileSync(new URL(uri), 'utf8');
  const textDocument = { uri };
  const doc = {
    uri, original, text: original, version: 1,
    open() {
      send('textDocument/didOpen', { textDocument: { uri, languageId: 'slopifc', version: doc.version, text: doc.text } });
    },
    change(text) {
      doc.text = text;
      send('textDocument/didChange', { textDocument: { uri, version: ++doc.version }, contentChanges: [{ text }] });
    },
    close() { send('textDocument/didClose', { textDocument }); },
    at(method, needle, delta = 0, extra = {}) {
      const start = doc.text.indexOf(needle);
      assert.notEqual(start, -1, 'Missing fixture text ' + needle);
      return request('textDocument/' + method, { textDocument, position: pos(doc.text, start + delta), ...extra });
    },
    symbols() { return request('textDocument/documentSymbol', { textDocument }); },
    issues() { return diagnostics.get(normalize(uri))?.diagnostics; },
  };
  return doc;
}
function pos(text, offset) {
  const lines = text.slice(0, offset).split('\n');
  return { line: lines.length - 1, character: lines.at(-1).length };
}
function offset(text, position) {
  const lines = text.split('\n');
  assert.ok(position.line < lines.length && position.character <= lines[position.line].length);
  return lines.slice(0, position.line).reduce((n, line) => n + line.length + 1, 0) + position.character;
}
function applyEdits(text, edits) {
  let limit = text.length;
  for (const { range, newText } of edits.slice().sort((a, b) => offset(text, b.range.start) - offset(text, a.range.start))) {
    const start = offset(text, range.start);
    const end = offset(text, range.end);
    assert.ok(start <= end && end <= limit, 'Overlapping or reversed edits');
    text = text.slice(0, start) + newText + text.slice(end);
    limit = start;
  }
  return text;
}
function labels(result) { return (result.items ?? result).map(item => item.label); }
async function refused(promise) {
  try {
    assert.equal(await promise, null, 'Unsafe rename returned an edit');
  } catch (error) {
    assert.ok(error.cause?.code < 0 && error.cause.code !== -32603, String(error));
  }
}

async function projects() {
  const lib = document('alder/lib/datums.slopifc');
  const project = doc => request('slopifc/project',{textDocument:{uri:doc.uri}});
  lib.open();
  const options = await project(lib);
  assert.equal(options.entry,resolve(root,'examples/alder/house.slopifc'));
  assert.ok((await lib.at('references','study =',0,{context:{includeDeclaration:true}})).length>=4);
  lib.close();

  mkdirSync(resolve(root,'.build'),{recursive:true});
  const dir=mkdtempSync(resolve(root,'.build/lsp-test-'));
  const main=resolve(dir,'demo.slopifc'), data=resolve(dir,'data.slopifc');
  const source='Size = record(span: :length, load: :pressure)\nmake = x -> Size(span: 2m, load: x)\nbase = 1GPa\n';
  const app='import "./data.slopifc" as d\nitem = d.make(d.base)\nlimit = item.load / 2\nlimit';
  writeFileSync(main,app); writeFileSync(data,source);
  const file=p=>document('../.build/'+dir.split(/[\\/]/).at(-1)+'/'+p+'.slopifc');
  const d=file('data'),m=file('demo'), unrelated=document('components/bend.slopifc');
  const changed=()=>send('workspace/didChangeWatchedFiles',{changes:[{uri:d.uri,type:2}]});
  try{
    const another=resolve(dir,'alternate.slopifc');
    writeFileSync(another,app);
    try {
      d.open();
      const choices=await project(d);
      assert.equal(choices.entry,null);
      assert.equal(choices.entries.length,2);
      assert.equal(await d.at('prepareRename','base ='),null);
      assert.equal((await request('slopifc/selectEntry',{textDocument:{uri:d.uri},entry:main})).entry,main);
      d.close();
    } finally { unlinkSync(another); }
    d.open();
    assert.equal((await project(d)).entry,main);
    unrelated.open();
    d.change(source.replace('1GPa','2m'));
    const stats=await project(d);
    assert.equal(stats.parsed,1);
    assert.equal(stats.inferred,2);
    assert.equal(stats.evaluated,1);
    assert.ok(d.issues().some(x=>/expects pressure/.test(x.message)));
    writeFileSync(data,source.replace('1GPa','3deg'));changed();
    assert.equal((await project(d)).evaluated,0);
    assert.equal((await project(d)).inferred,0);
    assert.ok(d.issues().some(x=>/got length/.test(x.message)));
    m.open();d.close();await m.symbols();
    assert.ok(d.issues().some(x=>/got angle/.test(x.message)));
    writeFileSync(data,source);changed();
    assert.match((await m.at('hover','limit =')).contents.value,/limit: pressure/);
    assert.deepEqual(d.issues(),[]);
    m.change(app.replace('limit = item.load / 2\nlimit','item.'));
    assert.deepEqual(labels(await m.at('completion','item.',5)),['span','load']);
    m.change(app.replace('item.load','item.laod'));await m.symbols();
    assert.ok(m.issues().some(x=>/Did you mean 'load'/.test(x.message) && x.range.start.character===13));
    m.change('import "./data.slopifc" as d\nd.Size(span: 2m, load: 5M');
    assert.deepEqual(labels(await m.at('completion','5M',2)),['5MPa']);
    m.change(app.replace('item.load / 2','if(true, item.load, 2deg)'));await m.symbols();
    assert.ok(m.issues().some(x=>/branches/.test(x.message) && x.range.start.character===28),JSON.stringify(m.issues()));
    m.change(app);
    const sibling=resolve(dir,'also.slopifc');
    try {
      writeFileSync(sibling,'import "./data.slopifc" as d\nd.base');
      const edits=await m.at('rename','d.base',3,{newName:'stress'});
      assert.equal(edits.documentChanges.length,3);
      assert.ok(edits.documentChanges.some(c=>normalize(c.textDocument.uri)===normalize(pathToFileURL(sibling).href)));
      writeFileSync(data,source+'stress = 3GPa\n');
      await refused(m.at('rename','d.base',3,{newName:'stress'}));
      m.change('import "../somewhere.slopifc" as outside\noutside.value');await m.symbols();
      assert.ok(m.issues().some(x=>/leaves project|cannot resolve/.test(x.message)));
    }finally{unlinkSync(sibling);}
    m.close();unrelated.close();
    await request('workspace/symbol',{query:'limit'});
  }finally{unlinkSync(main);unlinkSync(data);rmdirSync(dir);}
}

async function alder() {
  const fixture = path => document('alder/' + path + '.slopifc');
  const house = fixture('house');
  const ground = fixture('lib/walls');
  const datums = fixture('lib/datums');
  const affected = [datums, ground, fixture('lib/spaces'), fixture('lib/fitout')];
  house.open();
  ground.open();
  const def = await ground.at('definition', 'd.study', 3);
  const target = Array.isArray(def) ? def[0] : def;
  assert.equal(normalize(target.uri), normalize(datums.uri));
  assert.deepEqual(target.range.start, pos(datums.text, datums.text.indexOf('study =')));
  assert.ok((await ground.symbols()).some(item => item.name === 'down'));
  const found = await request('workspace/symbol', { query: 'study' });
  assert.ok(found.some(item => item.name === 'study' && normalize(item.location.uri) === normalize(datums.uri)));
  assert.ok(labels(await ground.at('completion', 'd.study', 4)).includes('study'));
  const refs = await ground.at('references', 'd.study', 3, { context: { includeDeclaration: true } });
  assert.equal((await ground.at('prepareRename', 'd.study', 3)).placeholder, 'study');
  const rename = await ground.at('rename', 'd.study', 3, { newName: 'study_axis' });
  assert.equal(rename.documentChanges.length, affected.length);
  for (const doc of affected) {
    const locs = refs.filter(location => normalize(location.uri) === normalize(doc.uri));
    const changes = rename.documentChanges.find(edit => normalize(edit.textDocument.uri) === normalize(doc.uri));
    assert.equal(changes.textDocument.version, doc === ground ? 1 : null);
    const expected = doc.text.replace(/(?<=\bd\.)study\b|^study(?= =)/gm, 'study_axis');
    assert.equal(applyEdits(doc.text, changes.edits), expected);
    assert.equal(applyEdits(doc.text, locs.map(({ range }) => ({ range, newText: 'study_axis' }))), expected);
  }
  assert.equal(await ground.at('prepareRename', 'W01:', 1), null);
  await refused(ground.at('rename', 'W01:', 1, { newName: 'W99' }));
  await refused(ground.at('rename', 'd.study', 3, { newName: 'kitchen' }));
  const pipe = '|> walls(';
  const help = await ground.at('signatureHelp', pipe, pipe.length);
  const sig = help.signatures[help.activeSignature ?? 0];
  assert.equal(sig.activeParameter ?? help.activeParameter, 1);
  assert.match(sig.label, /thickness/);
  const projectDefinition = await house.at('definition', './lib/walls.slopifc', 4);
  assert.equal(normalize((Array.isArray(projectDefinition) ? projectDefinition[0] : projectDefinition).uri), normalize(ground.uri));
  const palette = document('components/materials.slopifc');
  palette.open();
  const conversion = await palette.at('hover', '210GPa', 4);
  assert.match(conversion.contents.value, /210GPa = 210000000000 Pa/);
  const partialUnit = palette.original.replace('210GPa', '210G');
  palette.change(partialUnit);
  const units = await palette.at('completion', '210G', 4);
  assert.deepEqual(labels(units), ['210GPa']);
  assert.equal(applyEdits(partialUnit, [units[0].textEdit]), palette.original);
  const partialDensity = palette.original.replace('7850kg/m3', '7850kg/m');
  palette.change(partialDensity);
  const density = await palette.at('completion', '7850kg/m', 8);
  assert.deepEqual(labels(density), ['7850kg/m3']);
  assert.equal(applyEdits(partialDensity, [density[0].textEdit]), palette.original);
  palette.change(palette.original.replace('210GPa', '7.85g/cm3'));
  await palette.symbols();
  const error = palette.issues().find(d => /young_modulus expects pressure/.test(d.message));
  assert.ok(error, JSON.stringify(palette.issues()));
  assert.equal(applyEdits(palette.text, [{ range: error.range, newText: '210GPa' }]), palette.original);
  palette.change(palette.original);
  await palette.symbols();
  assert.deepEqual(palette.issues(), []);
  if (process.env.SLOPIFC_BENCH) {
    const completion = [], edit = [];
    for (let i = 0; i < 40; i++) {
      const start = performance.now();
      await ground.at('completion', 'd.study', 4);
      const changed = performance.now();
      palette.change(i % 2 ? palette.original : palette.original.replace('210GPa', '209GPa'));
      await palette.symbols(); // Full-document refresh plus a synchronized response.
      const done = performance.now();
      assert.deepEqual(palette.issues(), []);
      completion.push(changed - start);
      edit.push(done - changed);
    }
    const p95 = samples => samples.sort((a, b) => a - b)[37].toFixed(2);
    console.log(`Alder Lane, 40 samples, p95 ms: completion ${p95(completion)}, edit through document symbols ${p95(edit)}`);
  }
  const draft = '\nexample = material("Sample")\n  |> thermal(';
  palette.change(draft);
  const choices = labels(await palette.at('completion', draft, draft.length));
  assert.ok(!choices.includes('conductivity_w_mk:') && !choices.includes('specific_heat_j_kgk:'));
  assert.ok(choices.includes('conductivity:') && choices.includes('specific_heat:'));
  assert.ok(!choices.includes('material:'));
  const set = draft + 'conductivity_w_mk: 1)\n  |> properties("Finish", ';
  palette.change(set);
  const stage = await palette.at('signatureHelp', set, set.length);
  assert.equal(stage.signatures[0].activeParameter ?? stage.activeParameter, 2);
  palette.change(set + '{Coated: true})\n');
  const hint = await palette.at('hover', set, draft.length + 3);
  assert.match(JSON.stringify(hint.contents), /W\/\(m·K\)/);
  assert.deepEqual(palette.issues(), []);
  palette.close();

  datums.open();
  datums.change(datums.text.replace('study = 3.1m', 'study = 3.1unknown'));
  await datums.symbols(); // A request following the synchronous change acts as a barrier.
  assert.ok(datums.issues()?.some(d => d.severity === 1 && d.range.start.line === pos(datums.text, datums.text.indexOf('study =')).line));
  datums.close();
  await ground.symbols();
  assert.deepEqual(datums.issues(), []);
  ground.close();
  house.close();
}

async function libraries() {
  const studio = document('components/studio.slopifc');
  const spec = document('components/materials.slopifc');
  studio.open();
  const completions = async () => labels(await studio.at('completion', 'spec.steel', 5));
  assert.ok((await completions()).includes('steel'));
  const def = await studio.at('definition', 'spec.steel', 6);
  assert.equal(normalize((Array.isArray(def) ? def[0] : def).uri), normalize(spec.uri));
  spec.open();
  spec.change(spec.original + '\nbronze = material("Bronze")\n');
  assert.ok((await completions()).includes('bronze'));
  send('textDocument/didChange', {
    textDocument: { uri: spec.uri, version: 1 }, contentChanges: [{ text: 'broken =' }]
  });
  assert.ok((await completions()).includes('bronze'));
  spec.close();
  assert.ok(!(await completions()).includes('bronze'));
  spec.open();
  spec.change(spec.original.replace('7850', '-1'));
  await studio.symbols();
  assert.ok(spec.issues().some(d => d.code === 'E_EVAL' && /density/.test(d.message)));
  spec.change(spec.original);
  await studio.symbols();
  assert.deepEqual(spec.issues(), []);
  assert.ok(labels(await spec.at('completion', 'stock.insulated_wall', 6)).includes('insulated_wall'));
  const hover = await spec.at('hover', 'young_modulus', 4);
  assert.match(JSON.stringify(hover.contents), /210GPa/);
  assert.deepEqual(studio.issues(), []);
  spec.change(spec.original.replace('20mm', '-5mm'));
  await spec.symbols();
  assert.ok(spec.issues().some(d => /positive finite length/.test(d.message)));
  spec.change(spec.original.replace('poisson_ratio: 0.3', 'poisson_ratio: 0.8'));
  await spec.symbols();
  assert.ok(spec.issues().some(d => /poisson_ratio/.test(d.message)));
  spec.change(spec.original);
  await spec.symbols();
  assert.deepEqual(spec.issues(), []);
  assert.deepEqual(studio.issues(), []);
  spec.close();
  studio.close();
}

async function casements() {
  const windows = document('components/windows.slopifc');
  windows.open();
  const hover = await windows.at('hover', 'glazing.Station', 9);
  assert.match(JSON.stringify(hover.contents), /Station/);
  const prefix = 'import "std:windows" as glazing\nunit = glazing.';
  windows.change(prefix);
  const members = labels(await windows.at('completion', 'glazing.', 8));
  for (const name of ['W18', 'Station', 'Casement', 'schedule']) assert.ok(members.includes(name), name);
  assert.ok(!members.includes('_stock'));
  const partial = prefix + 'Station(code: "W18", ';
  windows.change(partial);
  const fields = labels(await windows.at('completion', partial, partial.length));
  assert.ok(fields.includes('centre:') && fields.includes('sill:') && !fields.includes('code:'));
  const help = await windows.at('signatureHelp', partial, partial.length);
  assert.match(help.signatures[0].label, /Station.*centre.*sill/);
  assert.equal(help.signatures[0].activeParameter ?? help.activeParameter, 1);

  windows.change(windows.original.replace('sill: 750mm', 'sill: 30deg'));
  await windows.symbols();
  assert.ok(windows.issues()?.some(d => d.severity === 1 && /length|sill/i.test(d.message)), JSON.stringify(windows.issues()));
  const invalid = 'level("🏠", 12ft)';
  windows.change(invalid);
  await windows.symbols();
  const unknownUnit = windows.issues()?.find(d => d.severity === 1 && /unit/i.test(d.message));
  assert.deepEqual(unknownUnit?.range.start, pos(invalid, invalid.indexOf('12ft')));
  const messy = '# 🏠 keep this comment\r\nx=level("🏠",0m)\r\nx\r\n';
  windows.change(messy);
  const format = () => request('textDocument/formatting', {
    textDocument: { uri: windows.uri }, options: { tabSize: 2, insertSpaces: true },
  });
  const tidy = applyEdits(messy, await format());
  assert.equal(tidy, messy.replace('x=level("🏠",0m)', 'x = level("🏠", 0m)'));
  windows.change(tidy);
  assert.equal(applyEdits(tidy, await format()), tidy);
  windows.close();
  assert.equal(readFileSync(new URL(windows.uri), 'utf8'), windows.original);
}

try {
  const { capabilities } = await request('initialize', {
    processId: process.pid, rootUri: pathToFileURL(root).href,
    capabilities: { workspace: { workspaceEdit: { documentChanges: true } }, general: { positionEncodings: ['utf-16'] } },
  });
  assert.equal(capabilities.textDocumentSync.change ?? capabilities.textDocumentSync, 1);
  const { tokenModifiers } = capabilities.semanticTokensProvider.legend;
  const extension = JSON.parse(readFileSync(resolve(root, 'editors/vscode/package.json'), 'utf8'));
  assert.deepEqual(extension.contributes.semanticTokenModifiers.map(m => m.id), tokenModifiers.filter(m => !['declaration', 'defaultLibrary'].includes(m)));
  send('initialized', {});
  await projects();
  await alder();
  await libraries();
  await casements();
  const bracket = document('components/bracket.slopifc');
  bracket.open();
  await bracket.symbols();
  assert.deepEqual(bracket.issues(), []);
  // `seat` is a frame because `place` gave one.
  assert.match((await bracket.at('hover', 'seat =')).contents.value, /seat: frame/);
  bracket.change(bracket.original + '\nseat.');
  assert.deepEqual(labels(await bracket.at('completion', '\nseat.', 6)), ['origin', 'x', 'y', 'z']);
  bracket.change(bracket.original.replace('pitch = 25deg', 'pitch = 25deg\nhigh = frame((0m, 0m, 0m), z: :z, x: :x).origin'));
  await bracket.symbols();
  assert.match((await bracket.at('hover', 'high =')).contents.value, /high: point3/);
  const point = '(0m, 0m, 0m)', path = `polyline([${point}, (1m, 0m, 0m)])`;
  for (const [type, value] of [['path', path], ['path', path.replace('polyline', 'curve')],
    ['solid', `loft([${point}, ${point}])`], ['solid', `surface([[${point}]], 1m)`],
    ['solid', 'revolve(circle(1m))'], ['solid', 'subtract(box(1m, 1m, 1m), box(1m, 1m, 1m))']]) {
    bracket.change(bracket.original.replace('pitch = 25deg', 'pitch = 25deg\nmade = ' + value));
    await bracket.symbols();
    assert.match((await bracket.at('hover', 'made =')).contents.value, new RegExp('made: ' + type));
  }
  for (const [value, expected] of [['revolve(circle(1m), angle: 1m)', /angle expects angle, got length/],
    [`surface([[${point}]], 1deg)`, /surface expects length, got angle/]]) {
    bracket.change(bracket.original.replace('pitch = 25deg', 'pitch = 25deg\nmade = ' + value));
    await bracket.symbols();
    assert.ok(bracket.issues().some(d => expected.test(d.message)));
  }
  bracket.close();
  const gridDoc = document('components/survey.slopifc');
  gridDoc.open();
  await gridDoc.symbols();
  assert.deepEqual(gridDoc.issues().filter(d => d.severity === 1), []);
  assert.ok(labels(await gridDoc.at('completion', 'axes.at', 5)).includes('at'));
  gridDoc.change(gridDoc.original.replace('25deg', '25m'));
  await gridDoc.symbols();
  assert.ok(gridDoc.issues().some(d => /angle/.test(d.message)));
  gridDoc.change(gridDoc.original.replace('2003.625231m', '2003.6m'));
  await gridDoc.symbols();
  assert.ok(gridDoc.issues().some(d => /A2.*surveyed position/.test(d.message)));
  const lines = (from, to) => gridDoc.change(gridDoc.original.replace(from, to));
  const doubts = () => gridDoc.issues().filter(d => d.code === 'W_ORDER');
  lines('C: 2 * bay', 'C: 2 * bay, D: bay + 3m');
  await gridDoc.symbols();
  assert.equal(doubts().length, 1);
  assert.match(doubts()[0].message, /^'D' \(7m\) comes after 'C' \(8m\)/);
  assert.deepEqual(doubts()[0].range.start, pos(gridDoc.text, gridDoc.text.indexOf('D: bay')));
  assert.deepEqual(doubts()[0].range.end, pos(gridDoc.text, gridDoc.text.indexOf('D: bay') + 'D: bay + 3m'.length));
  gridDoc.change(gridDoc.text + ' # a comment');
  await gridDoc.symbols();
  assert.equal(doubts().length, 1);
  lines('levels: [ground, head]', 'levels: [head, ground]');
  await gridDoc.symbols();
  assert.deepEqual(doubts(), []);
  lines('levels: [ground, head]', 'levels: [ground, head, level("Cellar", -3m)]');
  await gridDoc.symbols();
  assert.match(doubts()[0].message, /^'Cellar' \(-3m\) comes after 'Head' \(3m\)/);
  gridDoc.change(gridDoc.original);
  await gridDoc.symbols();
  assert.deepEqual(gridDoc.issues().filter(d => d.severity === 1), []);
  gridDoc.close();
  assert.equal(await request('shutdown', null), null);
  send('exit');
  server.stdin.end();
  assert.deepEqual(await closed, [0, null]);
  assert.equal(input.length, 0);
  console.log('LSP stdio passed: Alder Lane navigation, rename, diagnostics, signatures, completion, hover and formatting.');
} finally {
  clearTimeout(watchdog);
  if (server.exitCode === null) server.kill();
}
