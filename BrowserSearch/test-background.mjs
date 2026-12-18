import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import vm from "node:vm"
import {createHash} from "node:crypto"

const read = file => readFileSync(new URL(file, import.meta.url), "utf8")
const code = read("DiaExtension/background.js")
const manifest = JSON.parse(read("DiaExtension/manifest.json"))
for (const key of ["name", "description", "version"]) assert.ok(manifest[key]?.trim())
assert.equal(manifest.incognito, "not_allowed")
assert.ok(manifest.permissions.includes("tabs") && manifest.permissions.includes("nativeMessaging"))
assert.equal(manifest.manifest_version, 3)
assert.equal(manifest.background.service_worker, "background.js")
assert.ok(manifest.permissions.includes("alarms"))
const id = Array.from(createHash("sha256").update(Buffer.from(manifest.key, "base64")).digest("hex").slice(0, 32),
  n => String.fromCharCode(97 + parseInt(n, 16))).join("")
assert.ok(read("Dia/main.swift").includes(id))
assert.ok(read("../Packages/KulaCore/Sources/ToolService/BrowserExtension.swift").includes(id))
{
  const calls = []
  let onMessage, reply
  const port = {
    onMessage: {addListener: fn => { onMessage = fn }},
    onDisconnect: {addListener() {}},
    postMessage: msg => { reply = msg }
  }
  const tab = {url: "https://example.org", title: "Example", id: 42, windowId: 10, incognito: false}
  const api = {
    runtime: {
      connectNative: host => {
        assert.equal(host, "app.asky.browser_search")
        return port
      }
    },
    alarms: {onAlarm: {addListener() {}}},
    tabs: {
      query: () => [tab, {...tab, incognito: true}, {...tab, incognito: undefined}, {...tab, url: "file:///secret"}],
      get: () => tab,
      update: id => calls.push(id)
    },
    windows: {update: id => calls.push(id)}
  }
  vm.runInNewContext(code, {chrome: api})
  const request = {token: "request", deadline: Date.now()+2000, action: "list"}
  await onMessage(request)
  assert.equal(reply.items.length, 1)
  assert.equal(reply.items[0].url, tab.url)
  const focus = {...request, action: "focus", windowID: 10, tabID: 42, url: tab.url}
  await onMessage({...focus, url: "https://stale.example"})
  await onMessage({...focus, windowID: 11})
  await onMessage({...focus, deadline: 1})
  tab.incognito = true
  await onMessage(focus)
  assert.equal(calls.length, 0)
  tab.incognito = false
  await onMessage(focus)
  assert.deepEqual(calls, [42,10])
}
console.log("Dia extension tests passed")
