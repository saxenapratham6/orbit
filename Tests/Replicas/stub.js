// Stands in for the browser extension on the replica pages: the content script's messages go to
// the local test server (and from there to a debug Orbit bridge). Also reads answers back for scoring.
window.picked = window.picked || {};
window.chrome = { runtime: {
  id: "orbit-test", getManifest: () => ({ version: "test" }),
  onMessage: { addListener(fn) { window.__orbitListener = fn; } },
  sendMessage(msg, cb) {
    fetch("/msg", { method: "POST", body: JSON.stringify(msg) }).then((r) => r.json()).then(cb, () => cb({ error: "Test server not running." }));
  },
} };
// What's on the form now, keyed like window.EXPECT.
window.readBack = () => {
  const out = {};
  document.querySelectorAll("[data-check]").forEach((el) => {
    const k = el.dataset.check;
    if (el.type === "file") out[k] = el.files && el.files.length ? el.files[0].name : "";
    else if (el.tagName === "SELECT") out[k] = el.value ? el.options[el.selectedIndex].text.trim() : "";
    else if (el.matches("input, textarea")) out[k] = el.value;
    else out[k] = el.dataset.value || "";
  });
  document.querySelectorAll("[data-check-group]").forEach((g) => {
    out[g.dataset.checkGroup] = [...g.querySelectorAll("input:checked")].map((i) => i.value).join(" | ");
  });
  return Object.assign(out, window.picked);
};
window.loadOrbit = (delay) => setTimeout(() => {
  const s = document.createElement("script"); s.src = "/content.js"; document.body.appendChild(s);
}, delay || 300);
