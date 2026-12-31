import * as vscode from "vscode";
import * as path from "node:path";
import { randomBytes } from "node:crypto";
import { run, Refresh } from "./worker";
import { madeAt, placeOf, type Product } from "./scene";
import { libraryName, libraryUri, registerLibrary } from "./library";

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
    | {
        panel: vscode.WebviewPanel;
        entry: string;
        refresh: Refresh;
        baseline?: string;
      }
    | undefined;
  const status = new vscode.EventEmitter<unknown>();
  const exportLog = window.createOutputChannel("slopifc Export");
  context.subscriptions.push(status, exportLog, {
    dispose: () => current?.panel.dispose(),
  });
  function command(
    id: string,
    action: (file?: vscode.Uri) => Promise<unknown>,
  ) {
    context.subscriptions.push(
      commands.registerCommand("slopifc." + id, async (file?: vscode.Uri) => {
        try {
          return await action(file);
        } catch (e) {
          void window.showErrorMessage((e as Error).message);
        }
      }),
    );
  }
  async function exportIfc(entry: string) {
    const uri = await window.showSaveDialog({
      title: "Export IFC, plan, schedules and manifest to a new directory",
      saveLabel: "Create export folder",
      defaultUri: Uri.file(
        path.join(path.dirname(entry), path.parse(entry).name + "-export"),
      ),
    });
    if (!uri || uri.scheme !== "file") return;
    const { warnings } = await window.withProgress(
      {
        location: vscode.ProgressLocation.Notification,
        title: "Exporting IFC",
      },
      () =>
        run(
          exe,
          entry,
          snapshot(entry),
          new AbortController().signal,
          uri.fsPath,
        ),
    );
    const model = path.join(uri.fsPath, "model.ifc");
    if (!warnings) {
      void window.showInformationMessage("Exported " + model);
      return;
    }
    const message = "Exported with warnings · " + model;
    exportLog.appendLine(message + "\n" + warnings);
    void window.showWarningMessage(message, "Show Warnings").then((action) => {
      if (action) exportLog.show(true);
    });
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
  command("compareOption", async (option) => {
    const entry = await choose(ask);
    if (!entry) return;
    if (
      option instanceof Uri &&
      option.scheme === "file" &&
      option.fsPath.endsWith(".option.json")
    )
      return open(entry, option.fsPath);
    const chosen = await window.showOpenDialog({
      title: "Compare an option with current edits",
      defaultUri: Uri.file(path.dirname(entry)),
      filters: { "Design options": ["json"] },
      canSelectMany: false,
    });
    const file = chosen?.[0];
    if (file?.scheme === "file") open(entry, file.fsPath);
  });
  function open(entry: string, baseline?: string) {
    if (current?.entry === entry && current.baseline === baseline) {
      current.panel.reveal(vscode.ViewColumn.Beside, true);
      if (baseline) current.refresh.schedule();
      return;
    }
    current?.panel.dispose();
    const panel = window.createWebviewPanel(
      "slopifc.preview",
      (baseline ? "Impact · " : "IFC · ") + path.basename(entry),
      { viewColumn: vscode.ViewColumn.Beside, preserveFocus: true },
      {
        enableScripts: true,
        retainContextWhenHidden: true,
        localResourceRoots: [dir],
      },
    );
    const web = panel.webview;
    let products: Product[] = [],
      clicked: string | undefined,
      good = 0,
      ready = false;
    const send = (message: object) => void web.postMessage(message);
    let comparison: { impact?: unknown; message?: string } = {};
    const refresh = new Refresh(
      async (signal) => {
        const files = snapshot(entry);
        const { data } = await run(exe, entry, files, signal);
        if (baseline && !signal.aborted) {
          try {
            const { data: bytes } = await run(
              exe,
              entry,
              files,
              signal,
              undefined,
              baseline,
            );
            if (!signal.aborted)
              comparison = {
                impact: JSON.parse(new TextDecoder().decode(bytes)),
              };
          } catch (e) {
            if (!signal.aborted)
              comparison = {
                message: "Could not compare option · " + (e as Error).message,
              };
          }
        }
        return data;
      },
      (revision, data) => {
        products = hostHeader(data).products;
        // Compare with paths as VS Code writes them.
        const own = new Map<string, string>();
        for (const p of products)
          for (const at of [p.source, p.caller]) {
            if (!at || at.path.startsWith("std:")) continue;
            if (!own.has(at.path)) own.set(at.path, Uri.file(at.path).fsPath);
            at.path = own.get(at.path)!;
          }
        good = revision;
        send({ type: "scene", revision, data, ...comparison });
      },
      (revision, message) =>
        send({
          type: "error",
          revision,
          message: message.replaceAll(path.dirname(entry) + path.sep, ""),
        }),
    );
    current = { entry, panel, refresh, baseline };
    function update(uri?: vscode.Uri) {
      if (
        !ready ||
        (uri &&
          (!uri.fsPath.endsWith(".slopifc") || !inside(entry, uri.fsPath)))
      )
        return;
      refresh.schedule();
    }
    // Places hold only for the text that the model was built from.
    const fresh = () => good > 0 && good === refresh.revision;
    const subscriptions = [
      workspace.onDidSaveTextDocument((d) => {
        if (baseline && d.uri.fsPath === baseline) update();
      }),
      window.onDidChangeTextEditorSelection(({ textEditor, selections }) => {
        const { document: doc } = textEditor;
        if (doc.languageId !== "slopifc" || !fresh()) return;
        const { line, character } = selections[0].active;
        const before = doc.lineAt(line).text.slice(0, character);
        const guids = madeAt(
          products,
          {
            path: libraryName(doc.uri) ?? doc.uri.fsPath,
            line: line + 1,
            column: Array.from(before).length + 1,
          },
          clicked,
        );
        send({ type: "select", revision: good, guids });
      }),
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
        if (m.type === "source" && m.revision === good && fresh()) {
          // Trust only the worker's product table. Never open a webview-supplied path.
          const product = products.find((p) => p.guid === m.guid);
          const source =
            product && (m.library ? product.source : placeOf(product));
          if (!source) return;
          clicked = m.guid;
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
