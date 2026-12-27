import * as vscode from "vscode";
import * as path from "node:path";
import { randomBytes } from "node:crypto";
import { run, Refresh } from "./worker";
import type { Product } from "./scene";
import { libraryUri, registerLibrary } from "./library";

type Project = { entry?: string; entries: string[] };
type Ask = (method: string, params: object) => Promise<Project>;
const { workspace, window, commands, Uri } = vscode;
function inside(entry: string, file: string) {
  const rel = path.relative(path.dirname(entry), file);
  return (
    !path.isAbsolute(rel) && rel !== ".." && !rel.startsWith(".." + path.sep)
  );
}
function snapshot(entry: string) {
  return workspace.textDocuments
    .filter(
      (d) =>
        d.uri.scheme === "file" &&
        d.languageId === "slopifc" &&
        inside(entry, d.uri.fsPath),
    )
    .map((d) => ({ path: d.uri.fsPath, source: d.getText() }));
}
async function choose(ask: Ask, force = false) {
  const doc = window.activeTextEditor?.document;
  if (!doc || doc.languageId !== "slopifc" || doc.uri.scheme !== "file")
    throw Error("Open a local .slopifc source first.");
  const textDocument = { uri: doc.uri.toString() };
  const project = await ask("slopifc/project", { textDocument });
  if (project.entry && !force) return project.entry;
  if (!project.entries.length)
    throw Error("No importing entry found. Open the project entry and retry.");
  const choice = await window.showQuickPick(
    project.entries.map((entry) => ({
      label: path.basename(entry),
      description: entry,
      entry,
    })),
    { title: "Select slopifc project entry" },
  );
  if (!choice) return;
  await ask("slopifc/selectEntry", { textDocument, entry: choice.entry });
  return choice.entry;
}
function hostHeader(data: ArrayBuffer): { products: Product[] } {
  const n = new DataView(data).getUint32(0, true);
  return JSON.parse(new TextDecoder().decode(new Uint8Array(data, 4, n)));
}
export function registerPreview(
  context: vscode.ExtensionContext,
  ask: Ask,
  watch: vscode.FileSystemWatcher,
) {
  const dir = Uri.joinPath(context.extensionUri, "dist");
  registerLibrary(context);
  const exe = Uri.joinPath(
    dir,
    process.platform === "win32"
      ? "slopifc-authoring.exe"
      : "slopifc-authoring",
  ).fsPath;
  let current:
    { panel: vscode.WebviewPanel; entry: string; refresh: Refresh } | undefined;
  const status = new vscode.EventEmitter<unknown>();
  context.subscriptions.push(status, {
    dispose: () => current?.panel.dispose(),
  });
  function command(id: string, action: () => Promise<unknown>) {
    context.subscriptions.push(
      commands.registerCommand("slopifc." + id, async () => {
        try {
          return await action();
        } catch (e) {
          void window.showErrorMessage((e as Error).message);
        }
      }),
    );
  }
  async function exportIfc(entry: string) {
    const uri = await window.showSaveDialog({
      title: "Export IFC, plan and manifest to a new directory",
      saveLabel: "Create export folder",
      defaultUri: Uri.file(
        path.join(path.dirname(entry), path.parse(entry).name + "-export"),
      ),
    });
    if (!uri || uri.scheme !== "file") return;
    await window.withProgress(
      {
        location: vscode.ProgressLocation.Notification,
        title: "Exporting IFC",
      },
      async () => {
        await run(
          exe,
          entry,
          snapshot(entry),
          new AbortController().signal,
          uri.fsPath,
        );
      },
    );
    void window.showInformationMessage(
      "Exported " + path.join(uri.fsPath, "model.ifc"),
    );
  }
  command("exportIfc", async () => {
    const entry = await choose(ask);
    if (entry) await exportIfc(entry);
  });
  command("selectEntry", async () => {
    const entry = await choose(ask, true);
    if (entry && current && current.entry !== entry) open(entry);
  });
  command("preview", async () => {
    const entry = await choose(ask);
    if (entry) open(entry);
  });
  function open(entry: string) {
    if (current?.entry === entry) {
      current.panel.reveal(vscode.ViewColumn.Beside, true);
      return;
    }
    current?.panel.dispose();
    const panel = window.createWebviewPanel(
      "slopifc.preview",
      "IFC · " + path.basename(entry),
      { viewColumn: vscode.ViewColumn.Beside, preserveFocus: true },
      {
        enableScripts: true,
        retainContextWhenHidden: true,
        localResourceRoots: [dir],
      },
    );
    const web = panel.webview;
    let products: Product[] = [],
      good = 0,
      ready = false;
    const send = (message: object) => void web.postMessage(message);
    const refresh = new Refresh(
      (signal) => run(exe, entry, snapshot(entry), signal),
      (revision, data) => {
        products = hostHeader(data).products;
        good = revision;
        send({ type: "scene", revision, data });
      },
      (revision, message) => send({ type: "error", revision, message }),
    );
    current = { entry, panel, refresh };
    function update(uri?: vscode.Uri) {
      if (
        !ready ||
        (uri &&
          (!uri.fsPath.endsWith(".slopifc") || !inside(entry, uri.fsPath)))
      )
        return;
      refresh.schedule();
    }
    const subscriptions = [
      workspace.onDidChangeTextDocument((e) => {
        if (e.contentChanges.length) update(e.document.uri);
      }),
      workspace.onDidOpenTextDocument((d) => update(d.uri)),
      workspace.onDidCloseTextDocument((d) => update(d.uri)),
      watch.onDidCreate(update),
      watch.onDidChange(update),
      watch.onDidDelete(update),
      web.onDidReceiveMessage(async (m) => {
        if (m.type === "ready") {
          ready = true;
          update();
        }
        if (m.type === "rendered" || m.type === "failed") status.fire(m);
        if (
          m.type === "source" &&
          m.revision === good &&
          good === refresh.revision
        ) {
          // Trust only the worker's product table. Never open a webview-supplied path.
          const source = products.find((p) => p.guid === m.guid)?.source;
          if (!source) return;
          const library = source.path.startsWith("std:");
          if (!library && !inside(entry, source.path)) return;
          const doc = await workspace.openTextDocument(
            library ? libraryUri(source.path) : Uri.file(source.path),
          );
          const line = Math.max(
            0,
            Math.min(source.line - 1, doc.lineCount - 1),
          );
          const column = Array.from(doc.lineAt(line).text)
            .slice(0, source.column - 1)
            .join("").length;
          const pos = new vscode.Position(line, column);
          const visible = window.visibleTextEditors.find(
            (t) => t.document === doc,
          );
          await window.showTextDocument(doc, {
            viewColumn: visible?.viewColumn ?? vscode.ViewColumn.One,
            selection: new vscode.Range(pos, pos),
          });
        }
      }),
    ];
    panel.onDidDispose(() => {
      refresh.stop();
      subscriptions.forEach((s) => s.dispose());
      if (current?.panel === panel) current = undefined;
    });
    const nonce = randomBytes(16).toString("hex");
    const script = web.asWebviewUri(Uri.joinPath(dir, "viewer.js"));
    const css = web.asWebviewUri(Uri.joinPath(dir, "viewer.css"));
    web.html = `<!doctype html><html><head><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src ${web.cspSource} 'unsafe-inline'; script-src 'nonce-${nonce}';">
      <link href="${css}" rel="stylesheet"></head><body><main id="root"></main><script nonce="${nonce}" src="${script}"></script></body></html>`;
  }
  return { onPreviewStatus: status.event };
}
