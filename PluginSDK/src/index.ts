export type Values = Record<string, string>;
export type Context = {
  command: string; query: string; settings: Record<string, string | boolean>;
  locale: string; selection: number;
};
type ActionProps = {
  title: string; shortcut?: "cmd+n" | "cmd+e" | "cmd+d"; confirm?: string;
  type?: "copy" | "open" | "paste" | "clipboard.read"; value?: string;
  onAction?: (values: Values) => void;
};
type ItemProps = { id: string; title: string; subtitle?: string; section?: string; detail?: string };
type FieldProps = {
  id: string; label: string; type: "text" | "editor" | "toggle" | "number" | "select";
  options?: string[]; tokens?: string[]; required?: boolean; initial?: string;
};
type Node = { kind: string; [name: string]: unknown };
type Page = (ctx: Context) => Node;
type Frame = { page: Page; state: unknown[]; query: string; selection: number };
const stack: Frame[] = [];
let inAction = false;
let cursor = 0, storage: Record<string,unknown> = {}, changed = false;
let callbacks: Array<(values: Values) => void> = [];
let toast: string | undefined, error: string | undefined;
const current = () => stack[stack.length - 1];

export function h<P>(component: (props: P, children: Node[]) => Node, props: P, ...children: Node[][]): Node {
  return component(props ?? {} as P, children.flat(8).filter(Boolean));
}
export function Action({ onAction, ...props }: ActionProps): Node {
  const value = onAction ? String(callbacks.push(onAction) - 1) : props.value;
  return { kind: "action", type: "callback", ...props, value };
}
export function ActionPanel(_: object, children: Node[]): Node { return { kind: "panel", actions: children }; }
function actions(children: Node[]) {
  return children.flatMap(c => c.kind === "panel" ? c.actions as Node[] : c.kind === "action" ? [c] : []);
}
export function Item(props: ItemProps, children: Node[]): Node {
  return { kind: "item", ...props, actions: actions(children) };
}
export function Field(props: FieldProps): Node { return { kind: "field", ...props }; }
export function List(props: { placeholder?: string; empty?: string }, children: Node[]): Node {
  return { kind: "page", type: "list", ...props, items: children.filter(c => c.kind === "item"), actions: actions(children) };
}
export function Detail(props: { title: string; text: string }, children: Node[]): Node {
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
    stack.push({ page, state: [], query: "", selection: 0 });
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
export function validationError(message: string) { error = message; }

export function runtime(root: Page) {
  return (input: string) => {
    const event = JSON.parse(input);
    if (!stack.length) { Navigation.push(root); storage = event.state ?? {}; }
    toast = error = undefined;
    current().query = event.query;
    current().selection = event.selection;
    if (event.type === "back") Navigation.pop();
    if (event.type === "action") {
      inAction = true;
      try { callbacks[Number(event.value)](event.values); }
      finally { inAction = false; }
    }
    const frame = current();
    cursor = 0;
    callbacks = [];
    const page = frame.page({ command: event.command, query: frame.query, selection: frame.selection,
                              settings: event.settings, locale: event.locale });
    const result = JSON.stringify({ ...page, depth: stack.length - 1, query: frame.query,
      selection: frame.selection, toast, error, state: changed ? storage : undefined });
    changed = false;
    return result;
  };
}
