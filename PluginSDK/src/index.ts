import type { PluginIcon, PluginIconColor } from "./plugin-icons";
export type { PluginIcon, PluginIconColor } from "./plugin-icons";
export type CommandIcon = { icon?: PluginIcon; iconColor?: PluginIconColor };

export type Values = Record<string, string>;
export type Context = {
  command: string; background: boolean; recordID?: string; query: string; settings: Record<string, string | boolean | undefined>;
  locale: string; selection: number; values: Values;
};
type HistoryOffset = 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20;
type Callback = (values: Values) => void;
export type ActionProps = { title: string; shortcut?: string; confirm?: string } & (
  | { type: "copy" | "open"; value: string; onAction?: never; offset?: never; cursor?: never }
  | { type: "paste"; value: string; onAction?: never; offset?: never; cursor?: number }
  | { type?: "callback" | "clipboard.read" | "selection.read" | "application.read"; onAction: Callback; value?: never; offset?: never; cursor?: never }
  | { type: "clipboard.history"; offset: HistoryOffset; onAction: Callback; value?: never; cursor?: never }
);
export type Metadata = { label: string; value: string; keycap?: boolean };
type ItemProps = { icon?: PluginIcon; metadata?: Metadata[]; id: string; title: string; subtitle?: string; section?: string; detail?: string };
type FieldProps = {
  id: string; label: string; type: "text" | "editor" | "toggle" | "number" | "select" | "password" | "choices" | "date" | "time" | "datetime" | "duration" | "date_range" | "time_range" | "datetime_range" | "tags" | "file" | "folder";
  components?: ("hour" | "minute" | "second")[];
  prompt?: string; autoFocus?: boolean; value?: string; onChange?: (value: string, values: Values) => void;
  options?: string[]; tokens?: string[]; required?: boolean; initial?: string;
};
type Node = { kind: string; [name: string]: unknown };
type Page = (ctx: Context) => Node;
type Frame = { page: Page; state: unknown[]; query: string; selection: number; values: Values };
const stack: Frame[] = [];
let inAction = false;
let cursor = 0, storage: Record<string,unknown> = {}, changed = false;
let callbacks: Array<(values: Values) => void> = [];
let toast: string | undefined, error: string | undefined, focus: string | undefined;
const changes = new Map<string, NonNullable<FieldProps["onChange"]>>();
const current = () => stack[stack.length - 1];

export function h<P>(component: (props: P, children: Node[]) => Node, props: P, ...children: Node[][]): Node {
  return component(props ?? {} as P, children.flat(8).filter(Boolean));
}
export function Action({ onAction, ...props }: ActionProps): Node {
  const value = onAction ? String(callbacks.push(onAction) - 1) : props.value;
  return { kind: "action", type: "callback", ...props, value };
}
export function ActionPanel({ title }: { title?: string }, children: Node[]): Node {
  return { kind: "panel", actions: actions(children).map(action => ({ ...action, section: action.section ?? title })) };
}
function actions(children: Node[]) {
  return children.flatMap(c => c.kind === "panel" ? c.actions as Node[] : c.kind === "action" ? [c] : []);
}
export function Item(props: ItemProps, children: Node[]): Node {
  return { kind: "item", ...props, actions: actions(children) };
}
export function Field({onChange, ...props}: FieldProps): Node {
  if (onChange) changes.set(props.id, onChange);
  return { kind: "field", ...props, onChange: onChange ? props.id : undefined };
}
type Container = { id: string; label?: string };
export function Group({ id, label = "" }: Container, children: Node[]): Node {
  return { kind: "field", type: "group", id, label, children };
}
export function Columns({ id }: Container, children: Node[]): Node {
  return { kind: "field", type: "columns", id, label: "", children };
}
export function Preview({ id, label = "", text }: Container & { text: string }): Node {
  return { kind: "field", type: "preview", id, label, text };
}
export function Description({ id, text }: { id: string, text: string }): Node {
  return { kind: "field", type: "description", id, label: "", text };
}
export function Divider({ id }: { id: string }): Node {
  return { kind: "field", type: "divider", id, label: "" };
}
export function Grid(props: { title?: string; columns?: number; placeholder?: string; empty?: string }, children: Node[]): Node {
  return { ...List(props, children), type: "grid" };
}
export function List(props: { title?: string; placeholder?: string; empty?: string }, children: Node[]): Node {
  return { kind: "page", type: "list", ...props, items: children.filter(c => c.kind === "item"), actions: actions(children) };
}
export function Detail(props: { title: string; text: string; metadata?: Metadata[] }, children: Node[]): Node {
  return { kind: "page", type: "detail", ...props, actions: actions(children) };
}
export function Form(props: { title: string }, children: Node[]): Node {
  return { kind: "page", type: "form", ...props, fields: children.filter(c => c.kind === "field"), actions: actions(children) };
}
export function useState<T>(initial: T): [T, (value: T) => void] {
  const index = cursor++, frame = current();
  if (!(index in frame.state)) frame.state[index] = initial;
  return [frame.state[index] as T, value => { frame.state[index] = value; }];
}
export const Navigation = {
  push(page: Page) {
    if (stack.length >= 17) throw Error("Navigation too deep");
    stack.push({ page, state: [], query: "", selection: 0, values: {} });
  },
  pop() { if (stack.length > 1) stack.pop(); }
};
export const Storage = {
  get<T>(key: string, fallback: T): T {
    return Object.hasOwn(storage, key) ? storage[key] as T : fallback;
  },
  set(key: string, value: unknown) {
    if (!inAction) throw Error("Write storage in an action callback");
    storage = { ...storage, [key]: value };
    changed = true;
  }
};
export function showToast(message: string) { toast = message; }
export function validationError(message: string, field?: string) { error = message; focus = field; }
export function focusField(id: string) { focus = id; }

export function runtime(root: Page) {
  return (input: string) => {
    const event = JSON.parse(input);
    if (!stack.length) { Navigation.push(root); storage = event.state ?? {}; }
    toast = error = focus = undefined;
    const action = event.type === "action" || event.type === "submit";
    const render = () => {
      const frame = current();
      cursor = 0;
      callbacks = [];
      changes.clear();
      inAction = event.type === "run" || event.type === "refresh";
      try {
        return frame.page({ command: event.command, background: event.type === "refresh",
          recordID: event.recordID ?? undefined, query: frame.query, selection: frame.selection,
          settings: event.settings, locale: event.locale, values: frame.values });
      } finally { inAction = false; }
    };
    if (event.type === "change" || action) current().values = event.values ?? {};
    current().query = event.query;
    current().selection = event.selection;
    // The service may have been reclaimed since the page was displayed.
    if ((action && !callbacks.length) || (event.type === "change" && !changes.size)) render();
    if (event.type === "change") {
      const values = current().values;
      for (const id of JSON.parse(event.value)) changes.get(id)?.(values[id], values);
    }
    if (event.type === "back") Navigation.pop();
    if (action) {
      const fn = /^(0|[1-9]\d*)$/.test(String(event.value)) ? callbacks[Number(event.value)] : undefined;
      if (typeof fn === "function") {
        inAction = true;
        try { fn({ ...current().values, ...event.capability }); }
        finally { inAction = false; }
      }
    }
    const frame = current();
    const page = render();
    const result = JSON.stringify({ ...page, depth: stack.length - 1, query: frame.query,
      selection: frame.selection, toast, error, focus, state: changed ? storage : undefined });
    changed = false;
    return result;
  };
}
