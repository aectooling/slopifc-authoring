import { buildSync } from "esbuild";

export function buildClient(metafile = false) {
  return buildSync({
    absWorkingDir: import.meta.dirname,
    entryPoints: { app: "client.js", worker: "worker.js" },
    outdir: ".",
    bundle: true,
    write: false,
    minify: true,
    jsx: "automatic",
    define: { "process.env.NODE_ENV": '"production"' },
    legalComments: "inline",
    metafile,
  });
}
