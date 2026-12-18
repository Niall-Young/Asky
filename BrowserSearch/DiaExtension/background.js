// No content scripts or host access. Only the signed native companion sends requests.
async function handle(request) {
  const { token, deadline, action, tabID, windowID, url } = request
  if (!token || !(Date.now() < deadline)) return
  const regular = t => t.incognito === false && /^https?:\/\//i.test(t.url || "") &&
    Number.isInteger(t.id) && Number.isInteger(t.windowId)
  if (action === "list") {
    const tabs = await chrome.tabs.query({windowType: "normal"})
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
    const current = await chrome.tabs.get(tabID)
    if (!regular(current) || current.windowId !== windowID || current.url !== url ||
        Date.now() >= deadline) return { token, items: [] }
    await chrome.tabs.update(tabID, {active: true})
    await chrome.windows.update(windowID, {focused: true})
    return { token, items: [{windowID, tabID, url, title: current.title || ""}] }
  }
}

function connect() {
  const port = chrome.runtime.connectNative("app.asky.browser_search")
  port.onMessage.addListener(async request => {
    let result
    try { result = await handle(request) } catch { result = { token: request.token, items: [] } }
    if (!result) return
    port.postMessage(result)
  })
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError
    chrome.alarms.create("reconnect", { delayInMinutes: 1 })
  })
}
chrome.alarms.onAlarm.addListener(alarm => { if (alarm.name === "reconnect") connect() })
connect()
