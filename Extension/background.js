// Relays messages between the page's content script and the Orbit app (native messaging host).
// Only our own content scripts may talk to it, and only these message types exist.
const ALLOWED = new Set(["status", "fill", "save", "forget", "match", "applied", "resume"]);

chrome.runtime.onMessage.addListener((msg, sender, reply) => {
  if (sender.id !== chrome.runtime.id || !msg || !ALLOWED.has(msg.type)) {
    reply({ error: "Not allowed." });
    return false;
  }
  chrome.runtime.sendNativeMessage("com.orbit.jobs", msg, (r) => {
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

// Toolbar button: run on any site, not just the known application sites.
chrome.action.onClicked.addListener(async (tab) => {
  if (!tab.id) return;
  const target = { tabId: tab.id, allFrames: true };
  try {
    await chrome.scripting.executeScript({ target, func: () => { window.__orbitForce = true; } });
    await chrome.scripting.executeScript({ target, files: ["content.js"] });
  } catch (e) { /* pages like chrome:// can't be scripted */ }
});
