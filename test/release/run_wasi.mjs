// Usage: node run_wasi.mjs <wasm file> [<argument>...]
import fs from "node:fs/promises";
import { WASI } from "node:wasi";

const [file, ...args] = process.argv.slice(2);
const wasi = new WASI({ version: "preview1", args: [file, ...args] });
const module = await WebAssembly.compile(await fs.readFile(file));
process.exitCode = wasi.start(
  await WebAssembly.instantiate(module, wasi.getImportObject()),
);
