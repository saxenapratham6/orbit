// Relays messages between the page's content script and the Orbit app (native messaging host).
// Only our own content scripts may talk to it, and only these message types exist.
const HOST = "com.orbit.jobs";
const ALLOWED = new Set(["status", "fill", "save", "forget", "match", "applied", "resume", "page", "quiet", "stats", "report"]);

chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  if (sender.id !== chrome.runtime.id || !msg || !ALLOWED.has(msg.type)) {
    reply({ error: "Not allowed." });
    return false;
  }
  // Which tab and frame the page is in, so the Orbit widget can ask that exact page to autofill.
  if (msg.type === "page" && sender.tab) msg = { ...msg, tabId: sender.tab.id, frameId: sender.frameId || 0 };
  chrome.runtime.sendNativeMessage(HOST, msg, (r) => {
    const err = chrome.runtime.lastError && chrome.runtime.lastError.message;
    // Orbit was updated but the browser is still running the old extension: reload from disk.
    if (r && r.ext && r.ext !== chrome.runtime.getManifest().version) {
      reply({ error: "Orbit Autofill just updated itself. Refresh this page and click Autofill again." });
      setTimeout(() => chrome.runtime.reload(), 150);
      return;
    }
    reply(r || { error: err && err.includes("not found")
      ? "Orbit isn't installed or hasn't been opened since installing. Open Orbit once, then retry."
      : err || "Orbit didn't reply." });
  });
  return true; // async reply
});

// One open connection to Orbit, so clicking "Autofill" in the Orbit widget reaches the page.
// (An open native connection also keeps this background worker alive.)
let retry = 5000;
function listen() {
  let port;
  try { port = chrome.runtime.connectNative(HOST); } catch (e) { return setTimeout(listen, retry); }
  port.onMessage.addListener(async (m) => {
    retry = 5000;
    if (!m || m.type !== "autofill" || typeof m.tabId !== "number" || m.tabId < 0) return;
    try {
      const tab = await chrome.tabs.update(m.tabId, { active: true });
      if (tab) await chrome.windows.update(tab.windowId, { focused: true });
      await chrome.tabs.sendMessage(m.tabId, { type: "orbit-autofill" }, { frameId: m.frameId || 0 });
    } catch (e) { /* the tab was closed */ }
  });
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    retry = Math.min(retry * 2, 120000); // Orbit not running or not installed: back off
    setTimeout(listen, retry);
  });
  port.postMessage({ type: "listen" });
}
listen();

// Toolbar button: run on any site, not just the known application sites.
chrome.action.onClicked.addListener(async (tab) => {
  if (!tab.id) return;
  const target = { tabId: tab.id, allFrames: true };
  try {
    await chrome.scripting.executeScript({ target, func: () => { window.__orbitForce = true; } });
    await chrome.scripting.executeScript({ target, files: ["content.js"] });
  } catch (e) { /* pages like chrome:// can't be scripted */ }
});
