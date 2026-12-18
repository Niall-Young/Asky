#!/usr/bin/env node
import { length, within, shortcut, metadata, validateNodes, validateCatalog } from "./validate-page.mjs";
import * as fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import ts from "typescript";
import { PNG } from "pngjs";
import { build } from "esbuild";

const { icons, colors } = JSON.parse(fs.readFileSync(new URL("../plugin-icons.json", import.meta.url), "utf8"));
const sdk = fileURLToPath(new URL("../src/index.ts", import.meta.url));
const [cmd, directory = "."] = process.argv.slice(2);
const root = path.resolve(directory);
const json = value => JSON.stringify(value, null, 2) + "\n";
const valid = value => typeof value === "string" && /^[a-z][a-z0-9_-]{0,63}$/.test(value);
const manifest = "asky-plugin.json";
if (cmd === "create") {
  const id = path.basename(root);
  if (!valid(id)) throw Error("Invalid plugin ID");
  fs.mkdirSync(root);
  fs.mkdirSync(path.join(root, "src"));
  fs.writeFileSync(path.join(root, manifest), json({
    apiVersion: 4, minimumHostAPI: 4, id, name: id, version: "1.0.0", entry: "dist/plugin.js", tools: [],
    commands: [{ name: "main", title: id, mode: "view", tool: "ui" }]
  }));
  fs.writeFileSync(path.join(root, "src/index.tsx"), `import { h, List, Item, Action, type Context } from "@asky/sdk";
export default function Main({ query }: Context) {
  return <List><Item id="input" title={query || "Hello"}>
    <Action type="copy" value={query || "Hello"} title="Copy" />
  </Item></List>;
}
`);
  process.exit(0);
}
if (!["check","build","dev","pack"].includes(cmd)) throw Error("asky-plugin create|check|build|dev|pack [directory]");
process.chdir(root);

function validateIcon(name) {
  if (name !== undefined && (typeof name !== "string" || !Object.hasOwn(icons, name)))
    throw Error("Invalid plugin icon name: " + JSON.stringify(name));
}

function readLogo(file) {
  if (file === undefined) return;
  if (typeof file !== "string" || !/^assets\/[a-zA-Z0-9_-]+\.png$/.test(file) ||
      !fs.realpathSync(file).startsWith(fs.realpathSync(root) + path.sep))
    throw Error("Invalid plugin logo path");
  const info = fs.statSync(file);
  if (!info.isFile() || info.size > 2097152) throw Error("Expected a plugin logo of at most 2 MiB");
  const data = fs.readFileSync(file);
  // Bound the canvas before allocating the decoded pixels.
  const side = data.length >= 24 ? data.readUInt32BE(16) : 0;
  if (data.length > 2097152 || side < 40 || side > 512 || data.readUInt32BE(20) !== side)
    throw Error("Expected a square PNG logo, 40–512 px");
  PNG.sync.read(data);
  return data;
}

function read(file, max) {
  const info = fs.statSync(file);
  if (!info.isFile() || !info.size || info.size > max ||
      !fs.realpathSync(file).startsWith(fs.realpathSync(root) + path.sep)) throw Error("Invalid file " + file);
  return fs.readFileSync(file);
}
function validate(m) {
  if (![m.name,m.version,m.entry].every(s => typeof s === "string" && s.length) ||
      !Number.isInteger(m.minimumHostAPI ?? 4) || (m.minimumHostAPI ?? 4) > 4 ||
      !Array.isArray(m.tools) || m.tools.length) throw Error("Invalid UI manifest");
  if (m.binding === "snippets" && m.id === "asky-snippets" && m.entry === "rules.json" &&
      m.apiVersion === 4 && [m.commands,m.configuration,m.settingsList,m.capabilities,m.instructions].every(v => v == null)) return;
  if (m.binding != null || !valid(m.id) || ["asky-snippets","asky-window-management","asky-system-actions","asky-chrome","asky-color-picker"].includes(m.id) ||
      m.apiVersion !== 4 || !m.commands?.length || m.commands.length > 64 ||
      new Set(m.commands.map(c => c.name)).size !== m.commands.length ||
      m.commands.some(c => !valid(c.name) || (c.indexKey != null && (c.mode !== "view" || !valid(c.indexKey) || !m.entry.endsWith(".js"))) || typeof c.title !== "string" || !c.title || c.queryArgument != null || !["view","no-view","menu-bar"].includes(c.mode) ||
        c.mode !== "view" && !m.entry.endsWith(".js") ||
        c.interval != null && (c.mode === "view" || !Number.isInteger(c.interval) || c.interval < 60 || c.interval > 86400) || c.tool !== "ui" || c.keyword != null && !valid(c.keyword)) ||
      m.capabilities?.some(c => !["clipboard.read","paste","selection.read","clipboard.history","application.read"].includes(c)) ||
      !(m.entry === "dist/plugin.js" || /^[a-z0-9_-]+\.json$/.test(m.entry))) throw Error("Invalid UI manifest");
  if (m.instructions != null) throw Error("Invalid configuration");
  validateFields(m.configuration ?? []);
  if (m.settingsList != null) {
    const list = m.settingsList;
    const key = m.commands.find(c => c.name === list.command)?.indexKey;
    const items = list.initialItems ?? [];
    validateFields(list.fields);
    if (!key || m.commands.filter(c => c.indexKey === key).length !== 1 ||
        ![list.title, list.createTitle, list.editTitle].every(s => typeof s === "string" && s.length) ||
        list.fields.some(f => f.key === "id") ||
        !list.fields.some(f => f.key === "title" && f.type === "text" && f.visibleWhen == null) ||
        !Array.isArray(items) || items.length > 500 || new Set(items.map(i => i.id)).size !== items.length ||
        items.some(item => typeof item.id !== "string" || !/^[a-zA-Z0-9_-]{1,96}$/.test(item.id) ||
          typeof item.title !== "string" || !item.title.trim() || length(item.title) > 200 ||
          list.fields.some(field => {
            const value = item[field.key];
            const required = field.required && (!field.visibleWhen || item[field.visibleWhen] === true);
            if (value === undefined) return required;
            return !validValue(field, value) || (required && typeof value === "string" && !value.trim());
          }))) throw Error("Invalid settings list");
  }
  for (const c of m.commands) {
    validateIcon(c.icon);
    if (c.iconColor !== undefined && !colors.includes(c.iconColor)) throw Error("Invalid command iconColor");
  }
}
function validValue(field, value) {
  return field.type === "boolean" ? typeof value === "boolean" :
    typeof value === "string" && (field.type !== "enum" || field.options.includes(value));
}
function validateFields(fields) {
  if (!Array.isArray(fields) || fields.length > 64 || new Set(fields.map(f => f.key)).size !== fields.length)
    throw Error("Invalid configuration");
  for (const f of fields) {
    if (f.visibleWhen != null && !fields.some(g => g.key === f.visibleWhen && g.type === "boolean" && g.visibleWhen == null)) throw Error("Invalid conditional field");
    if (!valid(f.key) || typeof f.label !== "string" || !f.label ||
        (f.required != null && typeof f.required !== "boolean") || (f.group != null && typeof f.group !== "string") ||
        (f.options != null && (!Array.isArray(f.options) || f.options.some(o => typeof o !== "string"))) ||
        (f.defaultValue != null && !validValue(f, f.defaultValue)) || !["enum","boolean","text"].includes(f.type) ||
        f.type === "enum" && !f.options?.length) throw Error("Invalid field " + f.key);
  }
}
function typecheck(entry) {
  const program = ts.createProgram([entry], {
    target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.ESNext, moduleResolution: ts.ModuleResolutionKind.Bundler,
    jsx: ts.JsxEmit.React, jsxFactory: "h", strict: true, noEmit: true, types: [], paths: { "@asky/sdk": [sdk] }
  });
  const errors = ts.getPreEmitDiagnostics(program);
  const checker = program.getTypeChecker();
  const module = checker.getSymbolAtLocation(program.getSourceFile(entry));
  if (!module || !checker.getExportsOfModule(module).some(symbol => symbol.name === "default"))
    throw Error("Export a default page from " + entry);
  if (errors.length) throw Error(ts.formatDiagnostics(errors, { ...ts.sys, getCanonicalFileName: f => f, getNewLine: () => "\n" }));
}
async function compile() {
  const source = read(manifest, 131072);
  const m = JSON.parse(source);
  validate(m);
  const logo = readLogo(m.icon);
  let bytes;
  if (m.entry.endsWith(".js")) {
    const entry = "src/index.tsx";
    typecheck(entry);
    const result = await build({
      stdin: { contents: 'import main from "./src/index.tsx"; import {runtime} from "@asky/sdk"; globalThis.askyRender = runtime(main);', resolveDir: root },
      bundle: true, write: false, jsxFactory: "h", alias: { "@asky/sdk": sdk },
      target: "safari17", platform: "neutral", format: "iife"
    });
    bytes = result.outputFiles[0].contents;
  } else if (m.binding === "snippets") {
    bytes = read(m.entry, 131072);
    validateCatalog(JSON.parse(bytes));
  } else {
    bytes = read(m.entry, 1048576);
    const page = JSON.parse(bytes);
    const items = page.items ?? [];
    validateNodes(page.fields ?? []);
    if (!["detail","list","grid"].includes(page.type) || !within(page.columns ?? 4, 1, 8) ||
        !Array.isArray(items) || items.length > 500 ||
        new Set(items.map(row => row.id.normalize())).size !== items.length || items.some(i => !i.id || typeof i.title !== "string" || !i.title) ||
        page.state != null || (page.depth ?? 0) !== 0) throw Error("Invalid static page");
    for (const item of items) validateIcon(item.icon);
    for (const row of [page, ...items]) {
      if (!metadata(row.metadata ?? [])) throw Error("Invalid metadata");
      if (!Array.isArray(row.actions ?? []) || row.actions?.length > 32) throw Error("Too many actions");
      for (const action of row.actions ?? []) {
        if (typeof action.title !== "string" || !action.title || typeof action.value !== "string" ||
            (action.shortcut != null && !shortcut(action.shortcut)) ||
            (action.cursor != null && !within(action.cursor, 0, length(action.value))) ||
            (action.offset != null && !Number.isSafeInteger(action.offset)) ||
            [action.section,action.confirm].some(v => v != null && typeof v !== "string") || !["open","copy","paste"].includes(action.type))
          throw Error("Invalid action");
        if (action.type === "paste" && !m.capabilities?.includes("paste")) throw Error("Missing paste capability");
        if (action.type === "open") {
          const url = new URL(action.value);
          if (!["http:", "https:"].includes(url.protocol) || url.username || url.password) throw Error("Invalid link");
        }
      }
    }
  }
  if (!bytes.length || bytes.length > (m.entry.endsWith(".js") ? 2097152 : 1048576)) throw Error("Package entry too large");
  if (cmd === "check") return;
  const out = path.resolve("build/package");
  // Keep source, dependencies, obsolete entry points and release archives out of the install folder.
  fs.rmSync(out, { recursive: true, force: true });
  fs.mkdirSync(path.dirname(path.join(out, m.entry)), { recursive: true });
  fs.writeFileSync(path.join(out, m.entry), bytes);
  fs.writeFileSync(path.join(out, manifest), source);
  const files = [manifest, m.entry];
  if (logo) {
    fs.mkdirSync(path.join(out, "assets"), { recursive: true });
    fs.writeFileSync(path.join(out, m.icon), logo);
    files.push(m.icon);
  }
  console.log(out);
  if (cmd === "pack") {
    const archive = m.id + ".zip";
    const zip = execFileSync("zip", ["-q", "-", ...files], { cwd: out, maxBuffer: 8388608 });
    fs.writeFileSync("build/" + archive, zip);
    fs.writeFileSync("build/" + archive + ".sha256", createHash("sha256").update(zip).digest("hex") + "  " + archive + "\n");
  }
}
await compile();
if (cmd === "dev") {
  let timer;
  fs.watch(root, { recursive: true }, (_, name) => {
    if (!name || !(name === manifest || /^(src|assets)\//.test(name) || /^[^/]+\.json$/.test(name))) return;
    clearTimeout(timer);
    timer = setTimeout(() => compile().catch(console.error), 120);
  });
}
