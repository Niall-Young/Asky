// Trusted Asky plugin runner. This is a protocol/lifecycle boundary, not a sandbox.
import { createInterface } from "node:readline";
import { pathToFileURL } from "node:url";
import { inspect } from "node:util";
// PluginArguments validates the request in the host for both native and JS workers.
const emit = (value) => process.stdout.write(JSON.stringify(value) + "\n");
for (const method of ["log", "info", "warn", "error", "debug"]) {
  console[method] = (...args) => process.stderr.write(args.map(a => typeof a === "string" ? a : inspect(a)).join(" ") + "\n");
}
process.stdout.on("error", () => process.exit(1));
process.stderr.on("error", () => {});
const cancellation = new AbortController();
process.on("SIGTERM", () => { cancellation.abort(); setTimeout(() => process.exit(143), 100).unref(); });
const input = createInterface({ input: process.stdin });
let started = false;
let finished = false;
let disconnected = false;
let seq = 0;
const pending = new Map();
function rpc(method, body) {
  if (disconnected) {
    process.exitCode = 1;
    return Promise.reject(new Error("Plugin host disconnected"));
  }
  const id = ++seq;
  return new Promise((resolve, reject) => { pending.set(id, { resolve, reject }); emit({ ...body, type: "rpc", id, method }); });
}
function disconnect() {
  if (disconnected) return;
  disconnected = true;
  if (pending.size) process.exitCode = 1;
  for (const waiter of pending.values()) waiter.reject(new Error("Plugin host disconnected"));
  pending.clear();
  if (!finished) {
    process.exitCode = 1;
    setTimeout(() => process.exit(1), 150).unref();
    cancellation.abort();
  }
}
input.on("close", disconnect);
process.stdin.on("end", disconnect);
process.stdin.on("close", disconnect);
input.on("line", (line) => {
  if (Buffer.byteLength(line) > 1 << 20) { emit({ type: "result", error: "Plugin frame too large" }); process.exit(1); }
  let frame;
  try { frame = JSON.parse(line); } catch { emit({ type: "result", error: "Invalid host frame" }); process.exit(1); }
  if (started) {
    const waiter = pending.get(frame.id); pending.delete(frame.id);
    if (frame.error) waiter?.reject(new Error(frame.error)); else waiter?.resolve(frame.value);
    return;
  }
  started = true;
  void (async () => {
    const plugin = (await import(pathToFileURL(frame.entry).href)).default;
    const tool = plugin?.tools?.[frame.tool];
    if (!tool || typeof tool.execute !== "function") throw new Error("Plugin tool entry missing");
    const context = {
      configuration: frame.configuration, requestID: frame.requestID, signal: cancellation.signal,
      state: frame.state,
      async saveState(value) { await rpc("state", { value }); this.state = value; },
      exec(executable, args, options = {}) {
        if (cancellation.signal.aborted) return Promise.reject(new Error("Plugin call cancelled"));
        return rpc("exec", { cwd: options.cwd, timeoutSeconds: options.timeoutSeconds, executable, arguments: args });
      },
    };
    const value = frame.readback ? (typeof tool.readback === "function" ? await tool.readback(frame.arguments, context, frame.output) : null)
                                : await tool.execute(frame.arguments, context);
    emit({ type: "result", value: value ?? null });
  })().catch(error => emit({ type: "result", error: String(error?.stack ?? error), errorCode: "adapterFailure" })).finally(() => {
    finished = true;
    input.close();
    process.stdout.write("", () => process.exit(process.exitCode ?? 0));
  });
});
