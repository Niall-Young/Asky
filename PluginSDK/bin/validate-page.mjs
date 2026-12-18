const segmenter = new Intl.Segmenter("en", { granularity: "grapheme" });
export function length(text) {
  let count = 0;
  for (const _ of segmenter.segment(text)) count++;
  return count;
}
const string = s => typeof s === "string";
const text = s => string(s) && s.length > 0;
const strings = a => Array.isArray(a) && a.every(string);
const unique = a => new Set(a.map(s => s.normalize())).size === a.length;
const subset = (a, allowed) => strings(a) && unique(a) && a.every(s => allowed.includes(s));
export const within = (n, min, max) => Number.isInteger(n) && n >= min && n <= max;
export function shortcut(s) {
  if (!string(s)) return false;
  const parts = s.split("+");
  return unique(parts) && parts.some(k => ["cmd","ctrl"].includes(k)) &&
    parts.slice(0, -1).every(k => ["cmd","ctrl","alt","shift"].includes(k)) &&
    /^(enter|space|backspace|[a-z0-9.,/-])$/.test(parts.at(-1));
}
export function metadata(rows = [], max = 24) {
  return Array.isArray(rows) && rows.length <= max && rows.every(row => string(row.label) &&
    [row.value, row.source, row.visibleWhen].every(v => v == null || string(v)) &&
    (row.keycap == null || typeof row.keycap === "boolean"));
}

// Mirror PluginPage.validFields for both static pages and native snippet bindings.
export function validateNodes(nodes, check = () => {}) {
  const ids = new Set();
  const inputs = [];
  const readOnly = ["preview","description","divider"];
  const types = ["text","number","editor","toggle","select","password","choices","tags","file","folder",
    "date","time","datetime","duration","date_range","time_range","datetime_range", ...readOnly];
  function visit(f, depth) {
    if (depth > 6 || !text(f.id) || length(f.id) > 128 || ids.has(f.id.normalize()) || ids.size >= 64 ||
        !string(f.label) || [f.prompt,f.text,f.value,f.onChange,f.initial,f.visibleWhen].some(v => v != null && !string(v)) ||
        [f.required,f.autoFocus].some(v => v != null && typeof v !== "boolean")) throw Error("Invalid field");
    ids.add(f.id.normalize());
    check(f, readOnly.includes(f.type));
    if (f.components != null) {
      const clocks = ["hour,minute", "hour,minute,second"];
      const units = f.type === "duration" ? [...clocks,"minute,second","hour","minute","second"] :
        ["time","datetime","time_range","datetime_range"].includes(f.type) ? clocks : [];
      if (!strings(f.components) || f.components.some(k => k.includes(",")) || !units.includes(f.components.join(",")))
        throw Error("Invalid time components");
    }
    if (["columns","group"].includes(f.type)) {
      if (!Array.isArray(f.children) || !f.children.length ||
          (f.type === "columns" && (depth || nodes.length !== 1 || f.children.length !== 2))) throw Error("Invalid layout");
      f.children.forEach(c => visit(c, depth + 1));
      return;
    }
    const options = f.options ?? [], tokens = f.tokens ?? [];
    if (f.children != null || !types.includes(f.type) || !strings(tokens) || tokens.length > 200 || !unique(tokens) ||
        !strings(options) || options.length > 500 || (f.type === "tags" && options.some(o => !o || o.includes("\n"))) ||
        (["choices","select","tags"].includes(f.type) && (!options.length || !unique(options)))) throw Error("Invalid field");
    if (!readOnly.includes(f.type)) inputs.push(f);
  }
  nodes.forEach(f => visit(f, 0));
  return inputs;
}

export function validateCatalog({ interface: ui, formats, resultLimit }) {
  const fail = () => { throw Error("Invalid bound catalog"); };
  if (!ui?.form?.length || ui.version !== 4 || !within(resultLimit, 1, 40) || !formats ||
      Object.keys(formats).length !== 3 || !["date","time","datetime"].every(k => text(formats[k]) && length(formats[k]) <= 80) ||
      !ui.commands?.length || !subset(ui.commands, ["snippets","snippet-create","snippet-manage"]) ||
      !subset(ui.actions, ["copy","edit","create","delete"]) || typeof ui.preview !== "boolean" ||
      !subset(ui.settings, ["enabled","commands","expansion","collection"]) || !ui.settings.includes("enabled") ||
      !Array.isArray(ui.placeholders) || ui.placeholders.length > 100 ||
      ui.placeholders.some(p => !text(p.label) || !text(p.token) || !p.token.startsWith("{") || !p.token.endsWith("}")) ||
      !unique(ui.placeholders.map(p => p.token)) || !within(ui.gridColumns ?? 1, 1, 8) ||
      (ui.promptStyle != null && !["choices","select"].includes(ui.promptStyle)) ||
      (ui.subtitle != null && !string(ui.subtitle)) || !strings(ui.searchFields ?? []) ||
      !strings(ui.editor ?? []) || ui.editor?.some(k => !["name","keyword","enabled"].includes(k)) ||
      (ui.shortcuts != null && (typeof ui.shortcuts !== "object" || Array.isArray(ui.shortcuts))) ||
      Object.entries(ui.shortcuts ?? {}).some(([k,v]) => !ui.actions.includes(k) || !shortcut(v))) fail();
  const prefs = ui.settingsFields ?? [];
  validateNodes(prefs);
  const toggles = new Set(prefs.filter(f => f.type === "toggle").map(f => f.id));
  if (prefs.some(f => !["toggle","select","text"].includes(f.type) ||
      (f.visibleWhen != null && !prefs.some(g => g.id === f.visibleWhen && g.type === "toggle" && g.visibleWhen == null))) ||
      !metadata(ui.metadata ?? [], 12) || ui.metadata?.some(m => m.source == null ||
        (m.visibleWhen != null && !toggles.has(m.visibleWhen)))) fail();
  const inputs = validateNodes(ui.form, (f, readOnly) => {
    if ((f.type === "columns" && f.children?.some(c => c.visibleWhen != null)) ||
        (f.visibleWhen != null && (!toggles.has(f.visibleWhen) || (!readOnly && !f.id.startsWith("extra."))))) fail();
  });
  const required = { content:"editor", name:"text", keyword:"text", enabled:"toggle" };
  if (Object.entries(required).some(([id,type]) => !inputs.some(f => f.id === id && f.type === type)) ||
      inputs.some(f => f.type === "password" || f.value != null || f.onChange != null ||
        (!Object.hasOwn(required, f.id) && !f.id.startsWith("extra.")))) fail();
}
