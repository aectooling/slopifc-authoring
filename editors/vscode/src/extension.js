const vscode = require("vscode");
const { LanguageClient } = require("vscode-languageclient/node");
const { resolveServer } = require("./server");

let client;
let pending = Promise.resolve();

async function stop() {
  const previous = client;
  client = undefined;
  if (previous) await previous.dispose();
}

function activate(context) {
  const watcher = vscode.workspace.createFileSystemWatcher("**/*.slopifc");
  context.subscriptions.push(watcher);
  const api = require("./preview").registerPreview(
    context,
    async (method, params) => {
      await pending;
      if (!client) throw Error("Start the slopifc language server first.");
      return client.sendRequest(method, params);
    },
    watcher,
  );
  const output = vscode.window.createOutputChannel("slopifc", { log: true });

  // A settings reload may arrive while the previous handshake is still pending.
  function restart() {
    pending = pending
      .then(async () => {
        await stop();
        const override = vscode.workspace
          .getConfiguration("slopifc")
          .get("serverPath", "");
        const command = await resolveServer(context.extensionPath, override);
        output.info("Starting " + command);
        client = new LanguageClient(
          "slopifc",
          "slopifc",
          // With executable servers the default transport is stdio. Specifying
          // TransportKind.stdio explicitly would append an unwanted --stdio flag.
          { command, args: [], options: { shell: false, windowsHide: true } },
          {
            documentSelector: [{ scheme: "file", language: "slopifc" }],
            synchronize: { fileEvents: watcher },
            outputChannel: output,
          },
        );
        await client.start();
      })
      .catch((error) => {
        output.error(String(error));
        void vscode.window
          .showErrorMessage(
            "slopifc language server could not start. " + error.message,
            "Open Settings",
          )
          .then((action) => {
            if (action)
              return vscode.commands.executeCommand(
                "workbench.action.openSettings",
                "slopifc.serverPath",
              );
          });
      });
    return pending;
  }

  context.subscriptions.push(
    output,
    vscode.commands.registerCommand("slopifc.restartServer", restart),
    vscode.workspace.onDidChangeConfiguration((event) => {
      if (event.affectsConfiguration("slopifc.serverPath")) void restart();
    }),
  );
  return restart().then(() => api);
}

function deactivate() {
  return pending.then(stop);
}

module.exports = { activate, deactivate };
