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
): Promise<ArrayBuffer> {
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
      error = "";
    child.on("error", reject);
    // A missing binary, a cancelled edit or a rejected request can close stdin early.
    child.stdin.on("error", (e) => {
      if ((e as NodeJS.ErrnoException).code !== "EPIPE") reject(e);
    });
    child.stderr.on("data", (b) => {
      if (error.length < 8192) error += b.toString();
    });
    child.stdout.on("data", (b: Buffer) => {
      size += b.length;
      if (size > 128 * 1024 * 1024) {
        child.kill();
        reject(Error("Preview exceeds 128 MiB"));
      } else chunks.push(b);
    });
    child.on("close", (code) => {
      if (code !== 0)
        return reject(
          Error(error.trim() || "IFC worker stopped (" + code + ")"),
        );
      const b = Buffer.concat(chunks);
      resolve(
        b.buffer.slice(
          b.byteOffset,
          b.byteOffset + b.byteLength,
        ) as ArrayBuffer,
      );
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
