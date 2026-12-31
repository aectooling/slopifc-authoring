import { spawn } from "node:child_process";

export interface BufferFile {
  path: string;
  source: string;
}
export function run(
  command: string,
  entry: string,
  files: BufferFile[],
  signal: AbortSignal,
  output?: string,
  baseline?: string,
): Promise<{ data: ArrayBuffer; warnings: string }> {
  return new Promise((resolve, reject) => {
    const args = output
      ? ["build-buffers", entry, "-o", output]
      : baseline
        ? ["impact-buffers", entry, "--from", baseline]
        : ["preview", entry];
    const child = spawn(command, args, {
      windowsHide: true,
      signal,
      stdio: "pipe",
    });
    const chunks: Buffer[] = [];
    let size = 0,
      stderr = "",
      truncated = false;
    child.on("error", reject);
    // A missing binary, a cancelled edit or a rejected request can close stdin early.
    child.stdin.on("error", (e) => {
      if ((e as NodeJS.ErrnoException).code !== "EPIPE") reject(e);
    });
    child.stderr.setEncoding("utf8").on("data", (text: string) => {
      // The identity warning or a fatal error follows all room overlaps.
      stderr += text;
      if (stderr.length > 8192) {
        stderr = stderr.slice(-8192);
        truncated = true;
      }
    });
    child.stdout.on("data", (b: Buffer) => {
      size += b.length;
      if (size > 128 * 1024 * 1024) {
        child.kill();
        reject(Error("Preview exceeds 128 MiB"));
      } else chunks.push(b);
    });
    child.on("close", (code) => {
      stderr = stderr.trim();
      if (truncated) {
        // Drop a partial first line, or a split surrogate in a very long line.
        stderr = stderr
          .slice(stderr.indexOf("\n") + 1)
          .replace(/^[\uDC00-\uDFFF]/, "");
      }
      if (code !== 0) {
        // Keep the failure visible in the notification even after many warnings.
        const reason = output
          ? stderr.replace(/^(?:.*:\d+:\d+: )?warning: .*\r?\n/gm, "")
          : stderr;
        return reject(
          Error(reason || stderr || "IFC worker stopped (" + code + ")"),
        );
      }
      if (truncated) stderr = "… earlier diagnostics omitted …\n" + stderr;
      const b = Buffer.concat(chunks);
      resolve({
        data: b.buffer.slice(
          b.byteOffset,
          b.byteOffset + b.byteLength,
        ) as ArrayBuffer,
        warnings: output ? stderr : "",
      });
    });
    child.stdin.end(JSON.stringify(files));
  });
}

// Increment on input, before the debounce starts. A superseded process may
// already have written a full frame to its pipe when cancellation arrives.
export class Refresh {
  revision = 0;
  private timer?: ReturnType<typeof setTimeout>;
  private active?: AbortController;
  constructor(
    private build: (signal: AbortSignal) => Promise<ArrayBuffer>,
    private publish: (revision: number, data: ArrayBuffer) => void,
    private failure: (revision: number, message: string) => void,
    private delay = 200,
  ) {}
  stop() {
    this.revision++;
    clearTimeout(this.timer);
    this.active?.abort();
  }
  schedule() {
    this.stop();
    const revision = this.revision;
    this.timer = setTimeout(async () => {
      const active = (this.active = new AbortController());
      try {
        const bytes = await this.build(active.signal);
        if (this.revision === revision) this.publish(revision, bytes);
      } catch (e) {
        if (this.revision === revision)
          this.failure(revision, (e as Error).message);
      }
    }, this.delay);
    return revision;
  }
}
