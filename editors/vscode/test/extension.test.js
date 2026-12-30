const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs/promises");
const textmate = require("vscode-textmate");
const oniguruma = require("vscode-oniguruma");
const manifest = require("../package.json");
const { resolveServer } = require("../src/server");

test("the extension ships language metadata and a bundled client", async () => {
  const lang = manifest.contributes.languages[0];
  assert.deepEqual(lang.extensions, [".slopifc"]);
  assert.equal(manifest.contributes.grammars[0].language, lang.id);
  const config = JSON.parse(await fs.readFile(lang.configuration, "utf8"));
  assert.equal(config.comments.lineComment, "#");
  const bundle = await fs.readFile(manifest.main, "utf8");
  assert.match(bundle, /slopifc\.restartServer/);
  assert.doesNotMatch(bundle, /require\("vscode-languageclient\/node"\)/);
  assert.equal(manifest.contributes.configuration.properties["slopifc.serverPath"].scope, "machine");
});

test("only explicit absolute executables override the packaged server", async () => {
  assert.equal(await resolveServer("", process.execPath), process.execPath);
  await assert.rejects(resolveServer("", "./slopifc-lsp"), /absolute/);
  await assert.rejects(resolveServer("", process.cwd()), /Cannot execute/);
  await assert.rejects(resolveServer(path.join(process.cwd(), "missing"), ""), /dist.*slopifc-lsp/);
});

test("TextMate recognizes authoring syntax without coloring comments inside strings", async () => {
  const bytes = await fs.readFile(require.resolve("vscode-oniguruma/release/onig.wasm"));
  await oniguruma.loadWASM(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
  const { path: grammarPath, scopeName } = manifest.contributes.grammars[0];
  const registry = new textmate.Registry({
    onigLib: Promise.resolve({
      createOnigScanner: patterns => new oniguruma.OnigScanner(patterns),
      createOnigString: text => new oniguruma.OnigString(text),
    }),
    loadGrammar: async () => textmate.parseRawGrammar(await fs.readFile(grammarPath, "utf8"), grammarPath),
  });
  const grammar = await registry.loadGrammar(scopeName);
  const scopesFor = line => Object.fromEntries(grammar.tokenizeLine(line).tokens.map(token => [
    line.slice(token.startIndex, token.endIndex), token.scopes.at(-1),
  ]));
  const imports = scopesFor('import "std:profiles#1" as sections # comment');
  assert.equal(imports.import, "keyword.control.slopifc");
  assert.equal(imports["std:profiles#1"], "string.quoted.double.slopifc");
  assert.equal(imports["# comment"], "comment.line.number-sign.slopifc");
  const schema = scopesFor("Post = record(width: :length)");
  assert.equal(schema.Post, "entity.name.type.slopifc");
  assert.equal(schema.width, "variable.parameter.slopifc");
  assert.equal(schema[":length"], "constant.other.symbol.slopifc");
  const tools = scopesFor("x -> x |> walls(120mm, height: 2.7m) |> roof(:hip, pitch: 30deg)");
  for (const op of ["->", "|>"]) assert.equal(tools[op], "keyword.operator.slopifc");
  for (const unit of ["mm", "m", "deg"]) assert.equal(tools[unit], "keyword.other.unit.slopifc");
  assert.equal(tools["2.7"], "constant.numeric.slopifc");
  assert.equal(tools[":hip"], "constant.other.symbol.slopifc");
  assert.equal(tools.walls, "entity.name.function.slopifc");
  for (const unit of ["m2", "mm2", "m3", "mm3", "Pa", "kPa", "MPa", "GPa", "kg/m3", "g/cm3", "J/kgK", "kJ/kgK", "W/mK"]) {
    assert.equal(scopesFor("value = 7.85" + unit)[unit], "keyword.other.unit.slopifc");
  }
  registry.dispose();
});
