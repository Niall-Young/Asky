// No content scripts or host access. Only the signed native companion sends requests.
const safari = typeof browser !== "undefined" && !!browser.runtime?.getURL("").startsWith("safari-web-extension:")
const api = safari ? browser : chrome
const host = safari ? "app.kulahere.KulaHere" : "app.asky.browser_search"

async function handle(request) {
  const { token, deadline, action, tabID, windowID, url } = request
  if (!token || !(Date.now() < deadline)) return
  const regular = t => t.incognito === false && /^https?:\/\//i.test(t.url || "") &&
    Number.isInteger(t.id) && Number.isInteger(t.windowId)
  if (action === "list") {
    const tabs = await api.tabs.query({windowType: "normal"})
    const items = []
    let length = 0
    for (const t of tabs) {
      if (!regular(t)) continue
      const item = { windowID: t.windowId, tabID: t.id, url: t.url, title: (t.title || "").slice(0, 512) }
      length += JSON.stringify(item).length
      if (length > 225000) break
      items.push(item)
    }
    return { token, items }
  }
  if (action === "focus") {
    const current = await api.tabs.get(tabID)
    if (!regular(current) || current.windowId !== windowID || current.url !== url ||
        Date.now() >= deadline) return { token, items: [] }
    await api.tabs.update(tabID, {active: true})
    await api.windows.update(windowID, {focused: true})
    return { token, items: [{windowID, tabID, url, title: current.title || ""}] }
  }
}

function connect() {
  const port = api.runtime.connectNative(host)
  port.onMessage.addListener(async message => {
    const request = message.userInfo || message
    let result
    try { result = await handle(request) } catch { result = { token: request.token, items: [] } }
    if (!result) return
    if (safari) await api.runtime.sendNativeMessage(host, result)
    else port.postMessage(result)
  })
  if (!safari) port.onDisconnect.addListener(() => {
    void api.runtime.lastError
    api.alarms.create("reconnect", { delayInMinutes: 1 })
  })
}
if (!safari) api.alarms.onAlarm.addListener(alarm => { if (alarm.name === "reconnect") connect() })
connect()
