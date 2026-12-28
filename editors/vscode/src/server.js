const { access, constants, stat } = require("node:fs/promises");
const path = require("node:path");

async function resolveServer(extensionPath, override) {
  if (override && !path.isAbsolute(override)) {
    throw new Error("Set slopifc.serverPath to an absolute executable path.");
  }
  const executable = process.platform === "win32" ? "slopifc-lsp.exe" : "slopifc-lsp";
  const command = override || path.join(extensionPath, "dist", executable);
  try {
    await access(command, constants.X_OK);
    if ((await stat(command)).isFile()) return command;
  } catch {
    // Give the same actionable message for an absent or inaccessible binary.
  }
  throw new Error("Cannot execute " + command + ". Check slopifc.serverPath.");
}

module.exports = { resolveServer };
