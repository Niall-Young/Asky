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

// Mirror PluginPage.validFields for static pages.
export function validateNodes(nodes) {
  const ids = new Set();
  const readOnly = ["preview","description","divider"];
  const types = ["text","number","editor","toggle","select","password","choices","tags","file","folder",
    "date","time","datetime","duration","date_range","time_range","datetime_range", ...readOnly];
  function visit(f, depth) {
    if (depth > 6 || !text(f.id) || length(f.id) > 128 || ids.has(f.id.normalize()) || ids.size >= 64 ||
        !string(f.label) || [f.prompt,f.text,f.value,f.onChange,f.initial,f.visibleWhen].some(v => v != null && !string(v)) ||
        [f.required,f.autoFocus].some(v => v != null && typeof v !== "boolean")) throw Error("Invalid field");
    ids.add(f.id.normalize());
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
  }
  nodes.forEach(f => visit(f, 0));
}
