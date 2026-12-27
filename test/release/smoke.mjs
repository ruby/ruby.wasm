// Usage: node smoke.mjs <npm package> <js gem version> [<Ruby version>]
import assert from "node:assert/strict";
import fs from "node:fs/promises";
import { DefaultRubyVM } from "@ruby/wasm-wasi/dist/node";

const [pkg, jsVersion, rubyVersion] = process.argv.slice(2);
const binary = await fs.readFile(`node_modules/${pkg}/dist/ruby+stdlib.wasm`);
const { vm } = await DefaultRubyVM(await WebAssembly.compile(binary));

const version = vm.eval("RUBY_VERSION").toString();
if (rubyVersion) assert.equal(version, rubyVersion);

vm.eval(`require "js"; require "js/version"; require "json"; require "openssl"`);
assert.equal(vm.eval("JS::VERSION").toString(), jsVersion);
assert.equal(vm.eval(`JS.eval("return 6 * 7").to_i.to_s`).toString(), "42");
assert.equal(vm.eval("JSON.generate({ a: 1 })").toString(), `{"a":1}`);
assert.equal(
  vm.eval(`OpenSSL::Digest.new("SHA256").hexdigest("abc")[0, 8]`).toString(),
  "ba7816bf",
);
const awaited = await vm.evalAsync(
  "JS.global[:Promise].resolve(5).await.to_i.to_s",
);
assert.equal(awaited.toString(), "5");

console.log(`${pkg}: Ruby ${version} works`);
