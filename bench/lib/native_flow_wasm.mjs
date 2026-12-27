// native_flow_wasm.mjs PROGRAM [SEED]: runs a program of bench/native_code_flow.py --target wasm32 under node. The program calls
// each function through `guarded`, which catches what `throw` threw out of it: C's longjmp, that wasm has none of.
import { readFileSync } from "node:fs";
import { WASI } from "node:wasi";

const wasi = new WASI({ version: "preview1", args: process.argv.slice(2), env: {} });
const thrown = Symbol("thrown");
let exports;
const host = {
  throw() { throw thrown; },
  guarded(f, a, b, c, d, g, m) {
    const stack = exports.__stack_pointer.value;
    try {
      return exports.__indirect_function_table.get(f)(a, b, c, d, g, m);
    } catch (error) {
      if (error !== thrown) throw error;
      exports.__stack_pointer.value = stack;
      return exports.failed_value();
    }
  },
};
const instance = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(process.argv[2])), { ...wasi.getImportObject(), host });
exports = instance.exports;
try {
  process.exitCode = wasi.start(instance);
} catch (error) {
  console.error(String(error));
  process.exitCode = 3;
}
