import { test } from "node:test";
import { strict as assert } from "node:assert";
import { mkdtempSync, rmSync, cpSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { runInNewContext } from "node:vm";

const cli = fileURLToPath(new URL("../bin/asky-plugin.mjs", import.meta.url));
const run = (...args) => execFileSync(process.execPath, [cli, ...args], {stdio: "pipe"});
const read = path => readFileSync(path, "utf8");
function fixture(t, name) {
  const tmp = mkdtempSync(join(tmpdir(), "asky-test-"));
  t.after(() => rmSync(tmp, { recursive: true, force: true }));
  return join(tmp, name);
}
function load(root, state = {}) {
  const context = {};
  runInNewContext(read(join(root, "build/package/dist/plugin.js")), context);
  return (event = {}) => JSON.parse(context.askyRender(JSON.stringify({
    command: "main", type: "search", query: "", selection: 0, state, settings: {}, ...event
  })));
}
test("independent template, rebuild, release checksum, invalid manifest", t => {
  const root = fixture(t, "demo");
  run("create", root);
  run("check", root);
  run("pack", root);
  assert.equal(load(root)({query:"Test"}).items[0].actions[0].value, "Test");
  const archive = join(root, "build/demo.zip");
  assert.equal(createHash("sha256").update(readFileSync(archive)).digest("hex"), read(archive + ".sha256").split(" ")[0]);
  const entry = join(root,"src/index.tsx");
  writeFileSync(entry, read(entry).replaceAll("Hello", "Updated"));
  run("build", root);
  assert.equal(load(root)().items[0].title, "Updated");
  const metadata = join(root,"asky-plugin.json");
  writeFileSync(metadata, read(metadata).replace("dist/plugin.js","../program.js"));
  assert.throws(() => run("check", root));
});
test("bookmarks create, validation, navigation, persistence, categories and delete", t => {
  const root = fixture(t, "bookmarks");
  cpSync(new URL("../../examples/plugins/bookmarks/", import.meta.url), root,
    { recursive:true, filter: p => !p.endsWith("/build") });
  run("build", root);
  const send = load(root);
  const act = (action, values = {}) => send({ type:"action", value: action.value, values });
  const form = act(send().actions[0]);
  assert.equal(form.depth, 1);
  const error = act(form.actions[0], {name:"Example",url:"invalid",category:"A"});
  assert.ok(error.error);
  const saved = act(error.actions[0], {name:"Example",url:"https://example.org",category:"A"});
  assert.equal(saved.depth, 0);
  assert.equal(load(root,saved.state)().items.length, 1);
  assert.equal(send({query:"miss"}).items.length, 0);
  const list = send();
  const groups = act(list.actions[1]);
  assert.equal(groups.items[0].title,"A");
  const nested = act(groups.items[0].actions[0]);
  assert.equal(nested.depth, 2);
  assert.ok(nested.items[0].actions[3].confirm);
  assert.equal(act(nested.items[0].actions[3]).items.length,0);
});
