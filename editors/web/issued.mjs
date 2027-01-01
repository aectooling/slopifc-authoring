// Only distribute the reviewed public example, never an arbitrary local plot
// (or a replacement with the same filename). A source checkout may omit it.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

const digests = {
  "RB-DC01-P03.pdf":
    "dedef0d8fc16dac6dea372e3b361251a6d906e2b8f4b2dc02dad6f3344646f0f",
  "RB-DC01-A-P03.pdf":
    "34d18ecf0afe8802e6664f5b8345737cbab5321e3cb094da7768ecd778a092ca",
  "RB-DC01-S-P03.pdf":
    "e440f9febf4ce049c370f8543675a06122944d60f8ddd1d0e58fba8f65b9565e",
  "RB-DC01-MEP-P03.pdf":
    "706a4d13c5b14496b7dc235c2cba35875bbdc4189003935f778d16588327aeea",
  "register.csv":
    "7c0e5eb43146ba5345ddeaa7efe1654613067e6e947c383d672b8a9bd80c89a7",
};

export function issuedFiles(root) {
  const files = new Map();
  for (const [name, hash] of Object.entries(digests)) {
    const path = "output/pdf/Reed-Bank-P03/" + name;
    try {
      const bytes = readFileSync(join(root, path));
      if (createHash("sha256").update(bytes).digest("hex") !== hash)
        return new Map();
      files.set(path, bytes);
    } catch {
      return new Map();
    }
  }
  return files;
}
