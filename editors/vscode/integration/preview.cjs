// Run via VS Code --extensionDevelopmentPath and --extensionTestsPath.
// Uses unsaved documents exclusively. The test workspace must be examples/.
const vscode = require("vscode");
const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs");
exports.run = async () => {
  const root = vscode.workspace.workspaceFolders[0].uri.fsPath;
  const log = (x) => {
    console.log(x);
    if (process.env.SLOPIFC_TEST_LOG)
      fs.appendFileSync(process.env.SLOPIFC_TEST_LOG, JSON.stringify(x) + "\n");
  };
  const open = async (name) => {
    const doc = await vscode.workspace.openTextDocument(
      vscode.Uri.file(path.join(root, name + ".slopifc")),
    );
    return vscode.window.showTextDocument(doc, vscode.ViewColumn.One);
  };
  const replace = async (editor, text) => {
    const d = editor.document;
    assert.ok(
      await editor.edit((b) =>
        b.replace(
          new vscode.Range(d.positionAt(0), d.positionAt(d.getText().length)),
          text,
        ),
      ),
    );
  };
  let editor, original;
  try {
    await open("alder/house");
    const ext = vscode.extensions.getExtension("aectooling.slopifc");
    const api = await ext.activate();
    log("activated");
    const next = (action) =>
      new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          sub.dispose();
          reject(Error("No webview response"));
        }, 20000);
        const start = performance.now();
        const sub = api.onPreviewStatus((value) => {
          clearTimeout(timer);
          sub.dispose();
          log({ ...value, elapsedMs: performance.now() - start });
          resolve(value);
        });
        action().catch(reject);
      });
    const preview = () => vscode.commands.executeCommand("slopifc.preview");
    const first = await next(preview);
    assert.equal(first.type, "rendered");
    assert.ok(first.products > 100);
    const option = await next(() =>
      vscode.commands.executeCommand(
        "slopifc.compareOption",
        vscode.Uri.file(path.join(root, "alder/compact.option.json")),
      ),
    );
    assert.match(option.comparison, /No garage → Current/);
    assert.match(option.totals, /Doors and windows to order.*26.*28/);
    const base = await next(preview);
    assert.equal(base.comparison, undefined);
    editor = await open("alder/lib/datums");
    original = editor.document.getText();
    const revised = original.replace(
      "storey_height = 2.7m",
      "storey_height = 2.9m",
    );
    assert.notEqual(original, revised);
    const changed = await next(() => replace(editor, revised));
    assert.equal(changed.type, "rendered");
    assert.notDeepEqual(changed.bounds, first.bounds);
    assert.deepEqual(changed.camera, first.camera);
    const bad = await next(() =>
      replace(editor, revised.replace("2.9m", "2.9deg")),
    );
    assert.equal(bad.type, "failed");
    const restored = await next(() => replace(editor, original));
    assert.deepEqual(restored.camera, first.camera);
    assert.deepEqual(restored.bounds, first.bounds);
    assert.equal(fs.readFileSync(editor.document.uri.fsPath, "utf8"), original);
    await vscode.commands.executeCommand("workbench.action.files.revert");
    const importing = await open("house");
    const links = await vscode.commands.executeCommand(
      "vscode.executeLinkProvider",
      importing.document.uri,
    );
    const roofs = links.find((l) => l.target?.path === "/roofs.slopifc");
    const library = await vscode.workspace.openTextDocument(roofs.target);
    assert.match(library.getText(), /^gable =/m);
    assert.equal(library.languageId, "slopifc");
    // The cursor on a call to a library selects what the call made.
    const drawn = await next(preview);
    assert.equal(drawn.selected, undefined);
    const doc = importing.document;
    const at = doc.positionAt(doc.getText().indexOf("roofs.gable("));
    const house = await vscode.window.showTextDocument(
      doc,
      vscode.ViewColumn.One,
    );
    house.selection = new vscode.Selection(at, at);
    await new Promise((done) => setTimeout(done, 300));
    const kept = await next(() =>
      house.edit((b) => b.insert(doc.lineAt(doc.lineCount - 1).range.end, " ")),
    );
    assert.ok(kept.selected);
    await vscode.commands.executeCommand("workbench.action.files.revert");
    await open("components/brace");
    const slanted = await next(preview);
    assert.equal(slanted.products, 3);
    editor = await open("components/survey");
    original = editor.document.getText();
    const frame = await next(preview);
    assert.equal(frame.instances, 11);
    const shorter = original.replace("bay = 4m", "bay = 3m");
    const resized = await next(() => replace(editor, shorter));
    assert.equal(resized.instances, 11);
    assert.deepEqual(resized.camera, frame.camera);
    assert.ok(Math.abs(frame.bounds[3] - resized.bounds[3] - 2) < 0.0001);
    const drift = await next(() =>
      replace(editor, shorter.replace("25deg", "35deg")),
    );
    assert.equal(drift.type, "failed");
    assert.match(
      drift.error,
      /Survey check: 'A2'.*mm away from its surveyed position.*Only 1 mm is allowed/,
    );
    const recovered = await next(() => replace(editor, original));
    assert.deepEqual(recovered.bounds, frame.bounds);
    assert.deepEqual(recovered.camera, frame.camera);
    assert.equal(fs.readFileSync(editor.document.uri.fsPath, "utf8"), original);
    await vscode.commands.executeCommand("workbench.action.files.revert");
    log("PASS");
  } catch (e) {
    log(String(e.stack));
    throw e;
  } finally {
    if (editor?.document.isDirty && editor.document.getText() !== original)
      await replace(editor, original);
  }
};
