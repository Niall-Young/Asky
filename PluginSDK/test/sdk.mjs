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

test("controlled changes, nested preview, invalid field focus and save", t => {
  const root = fixture(t, "bookmarks");
  cpSync(new URL("../../examples/plugins/bookmarks/", import.meta.url), root,
    { recursive:true, filter: p => !p.endsWith("/build") });
  run("build", root);
  const send = load(root);
  const act = (page, values) => send({ type:"action", value:page.actions[0].value, values });
  const form = act(send(), {});
  assert.equal(form.fields[0].type, "columns");
  const values = { name:"Asky", url:"bad", category:"Tools" };
  const change = () => send({type:"change", value:JSON.stringify(["name", "url"]), values});
  const updated = change();
  assert.equal(updated.fields[0].children[1].children[0].text, "Asky\nbad");
  assert.equal(updated.state, undefined);
  assert.equal(act(updated, values).focus, "url");
  values.url = "https://example.org";
  const result = act(change(), values);
  assert.equal(result.items[0].metadata[0].value, "Tools");
  assert.equal(result.state.items[0].url, values.url);
  const indexed = load(root, result.state);
  assert.equal(indexed({recordID:result.state.items[0].id}).items.length, 1);
  assert.equal(indexed({recordID:"absent"}).items.length, 0);
});

test("headless command runs only on explicit run, local writes during render stay blocked", t => {
  const root = fixture(t, "counter");
  run("create", root);
  const file = join(root, "asky-plugin.json");
  const m = JSON.parse(read(file));
  m.commands[0].mode = "no-view";
  writeFileSync(file, JSON.stringify(m));
  writeFileSync(join(root, "src/index.tsx"), `import {h, Storage, Detail, showToast} from "@asky/sdk";
export default function count() {
  const next = Storage.get<number>("count", 0) + 1;
  Storage.set("count", next);
  showToast(String(next));
  return <Detail title="Count" text={String(next)} />;
}`);
  run("build", root);
  assert.throws(() => load(root)(), /in an action/);
  const page = load(root, {count:5})({type:"run"});
  assert.equal(page.toast, "6");
  assert.equal(page.state.count, 6);
  m.id = "asky-snippets";
  m.binding = "snippets";
  writeFileSync(file, JSON.stringify(m));
  assert.throws(() => run("check", root));
});

test("basic form retains cell groups and temporal field precision", t => {
  const root = fixture(t, "schedule");
  run("create", root);
  writeFileSync(join(root, "src/index.tsx"), `
    import { h, Form, Group, Field, Action } from "@asky/sdk";
    export default function main() {
      return <Form title="Schedule">
        <Group id="meeting">
          <Field id="name" type="text" label="Name" />
          <Field id="time" type="datetime_range" label="When" />
          <Field id="timer" type="duration" components={["minute", "second"]} label="Timer" />
        </Group>
        <Action title="Save" onAction={() => {}} />
      </Form>;
    }`);
  run("build", root);
  const form = load(root)();
  assert.equal(form.fields[0].type, "group");
  assert.equal(form.fields[0].children[1].type, "datetime_range");
  assert.deepEqual(form.fields[0].children[2].components, ["minute", "second"]);
});

test("studio opens every component, updates the invitation and excludes passwords from drafts", t => {
  const root = fixture(t, "studio");
  cpSync(new URL("../../examples/plugins/studio/", import.meta.url), root,
    { recursive:true, filter: p => !p.endsWith("/build") });
  run("build", root);
  const send = load(root);
  const act = (item, values = {}) => send({ type:"action", value:item.actions[0].value, values });
  const fields = page => (page.children ?? page.fields ?? []).flatMap(node => [node, ...fields(node)]);
  const kinds = new Set();
  let home = send();
  const entries = home.items.map(item => item.id);
  assert.equal(entries.length, 10);
  const manifest = JSON.parse(read(join(root, "build/package/asky-plugin.json")));
  assert.deepEqual(manifest.commands.map(c => c.name), ["main", ...entries]);
  const list = manifest.settingsList;
  assert.equal(manifest.commands.find(c => c.name === list.command).indexKey, "projects");
  const edited = { ...list.initialItems[0], id:"custom", title:"新项目", subtitle:"码头" };
  const state = {projects:[edited]};
  assert.deepEqual(load(root, state)({command:"projects"}).items.map(i => i.title), ["新项目"]);
  assert.equal(load(root, state)({command:"board"}).items[0].id, "custom");
  const detail = load(root, state)({command:"projects", recordID:"custom"});
  assert.equal(detail.title, "新项目");
  assert.ok(detail.metadata.some(m => m.value === "码头"));
  assert.deepEqual(load(root, {projects:[]})({command:"projects"}).items, []);
  for (const change of [{command:"board"}, {fields:list.fields.slice(1)}, {initialItems:[edited,edited]}]) {
    writeFileSync(join(root,"asky-plugin.json"), JSON.stringify({...manifest, settingsList:{...list,...change}}));
    assert.throws(() => run("check",root), /Invalid settings list/);
  }
  for (const id of entries) {
    const page = act(home.items.find(item => item.id === id));
    assert.equal(page.depth, 1);
    const direct = load(root)({command:id});
    assert.equal(direct.type, page.type);
    assert.equal(direct.title, page.title);
    assert.equal(direct.depth, 0);
    kinds.add(page.type);
    for (const field of fields(page)) kinds.add(field.type);
    if (id === "letter") {
      const changed = send({ type:"change", value:JSON.stringify(["guest", "sign"]),
        values:{ guest:"小满", sign:"false" } });
      const preview = fields(changed).find(field => field.type === "preview");
      assert.match(preview.text, /小满/);
      assert.doesNotMatch(preview.text, /海盐工作室/);
    }
    if (id === "project") {
      const error = act(page, { count:"0" });
      assert.equal(error.focus, "count");
      home = act(error, { name:"新项目", place:"码头", count:"2", password:"secret" });
      assert.deepEqual(home.state.project, { name:"新项目", place:"码头", count:"2" });
      assert.equal(home.state.projects.at(-1).title, "新项目");
      assert.ok(!JSON.stringify(home.state).includes("secret"));
    } else {
      home = send({ type:"back" });
    }
    assert.equal(home.depth, 0);
  }
  assert.deepEqual(kinds, new Set(["list", "grid", "detail", "form", "columns", "preview", "group",
    "divider", "description", "text", "editor", "toggle", "number", "select", "password", "choices",
    "date", "time", "datetime", "duration", "date_range", "time_range", "datetime_range", "tags", "file", "folder"]));
});

test("plugin logos, command palette and item icons are checked before packaging", async t => {
  const { PNG } = await import("pngjs");
  const root = fixture(t, "bookmarks");
  cpSync(new URL("../../examples/plugins/bookmarks/", import.meta.url), root,
    { recursive:true, filter: p => !p.endsWith("/build") });
  const manifest = join(root, "asky-plugin.json");
  const m = JSON.parse(read(manifest));
  run("pack", root);
  assert.deepEqual(readFileSync(join(root, "build/package", m.icon)), readFileSync(join(root, m.icon)));
  assert.equal(load(root, {items:[{id:"a", name:"A", url:"https://example.org", category:"Tools"}]})().items[0].icon, "link");
  const entry = join(root, "src/index.tsx");
  writeFileSync(entry, read(entry).replace('icon="link"', 'icon="custom-reset"'));
  assert.throws(() => run("check", root), /custom-reset/);

  m.entry = "page.json";
  delete m.commands[0].indexKey;
  const page = icon => writeFileSync(join(root, m.entry), JSON.stringify({type:"grid", items:[{id:"a", title:"A", icon}]}));
  const save = () => writeFileSync(manifest, JSON.stringify(m));
  save();
  page("layout_4_line");
  assert.throws(() => run("pack", root), /icon name/);
  page("folder");
  for (const icon of ["assets/logo.png", "magnifyingglass", "constructor", "custom-reset"]) {
    m.commands[0].icon = icon;
    save();
    assert.throws(() => run("check", root), /icon name/);
  }
  m.commands[0].icon = "bookmark";
  m.commands[0].iconColor = "#123456";
  save();
  assert.throws(() => run("check", root), /iconColor/);
  delete m.commands[0].iconColor;
  m.icon = "../logo.png";
  save();
  assert.throws(() => run("check", root), /logo path/);
  m.icon = "assets/logo.png";
  save();
  const png = (width, height = width) => PNG.sync.write(new PNG({width, height, fill:true}));
  for (const data of [png(39), png(513), png(40, 41), Buffer.alloc(2097153), png(40).subarray(0, 32)]) {
    writeFileSync(join(root, m.icon), data);
    assert.throws(() => run("pack", root));
  }
  for (const side of [40, 512]) {
    writeFileSync(join(root, m.icon), png(side));
    run("check", root);
  }
});
