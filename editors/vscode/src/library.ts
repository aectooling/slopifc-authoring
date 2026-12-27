import * as vscode from "vscode";

// The `std:` libraries inside the compiler, as read-only documents. Use Save As
// to take a copy into a project.
const { languages, workspace, Uri } = vscode;
const scheme = "slopifc-std";
export const libraryUri = (name: string) =>
  Uri.from({ scheme, path: "/" + name.replace("std:", "") + ".slopifc" });
export const libraryName = (uri: vscode.Uri) =>
  uri.scheme === scheme
    ? "std:" + uri.path.slice(1).replace(".slopifc", "")
    : undefined;

export function registerLibrary(context: vscode.ExtensionContext) {
  const dir = Uri.joinPath(context.extensionUri, "dist", "std");
  context.subscriptions.push(
    workspace.registerTextDocumentContentProvider(scheme, {
      provideTextDocumentContent: async ({ path }) =>
        new TextDecoder().decode(
          await workspace.fs.readFile(Uri.joinPath(dir, path)),
        ),
    }),
    languages.registerDocumentLinkProvider(
      { language: "slopifc" },
      {
        async provideDocumentLinks(doc) {
          const files = await workspace.fs.readDirectory(dir);
          const known = new Set(files.map(([name]) => name));
          return [...doc.getText().matchAll(/^\s*import\s+"(std:(\w+))"/gm)]
            .filter((m) => known.has(m[2] + ".slopifc"))
            .map((m) => {
              const end = m.index + m[0].length - 1;
              return new vscode.DocumentLink(
                new vscode.Range(
                  doc.positionAt(end - m[1].length),
                  doc.positionAt(end),
                ),
                libraryUri(m[1]),
              );
            });
        },
      },
    ),
  );
}
