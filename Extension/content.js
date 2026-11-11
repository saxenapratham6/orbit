// Orbit Autofill content script.
// Finds the form fields on the page, asks the Orbit app what goes in each, fills them, and asks
// you about anything it doesn't know (then remembers your answer). It never submits a form.
(() => {
  if (window.__orbit) { if (window.__orbitForce) window.__orbit.show(true); return; }

  const send = (msg) => new Promise((resolve) => {
    try {
      chrome.runtime.sendMessage(msg, (r) => resolve(r || { error: (chrome.runtime.lastError || {}).message || "No reply from Orbit." }));
    } catch (e) { resolve({ error: "Reload the page: the Orbit extension was updated." }); }
  });

  // ---------- Reading the form ----------

  const SKIP_TYPES = new Set(["hidden", "submit", "button", "reset", "image", "password", "search"]);
  const clean = (s) => (s || "").replace(/\s+/g, " ").replace(/\s*\*\s*$/, "").trim();
  const visible = (el) => {
    if (el.type === "file") return true; // upload inputs are usually hidden behind a styled button
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    return r.width > 1 && r.height > 1 && cs.visibility !== "hidden" && cs.display !== "none";
  };

  function textOf(node, exclude) {
    if (!node) return "";
    const copy = node.cloneNode(true);
    copy.querySelectorAll("input, select, textarea, button, script, style, [role=listbox], [role=option]").forEach((n) => n.remove());
    let t = clean(copy.textContent);
    for (const x of exclude || []) if (x) t = clean(t.replace(x, " "));
    return t;
  }

  function labelFor(el) {
    if (el.labels && el.labels.length) { const t = textOf(el.labels[0]); if (t) return t; }
    const lb = el.getAttribute("aria-labelledby");
    if (lb) { const t = clean(lb.split(/\s+/).map((id) => (document.getElementById(id) || {}).textContent || "").join(" ")); if (t) return t; }
    const al = clean(el.getAttribute("aria-label")); if (al) return al;
    // Walk up a few levels looking for a label-like element that belongs to this field alone.
    let node = el;
    for (let i = 0; i < 4 && node.parentElement; i++) {
      node = node.parentElement;
      if (node.querySelectorAll("input:not([type=hidden]), select, textarea").length > 1) break;
      const cand = node.querySelector("label, legend, [class*=label i], [class*=question i], h3, h4, h5");
      if (cand && !cand.contains(el)) { const t = textOf(cand); if (t) return t; }
    }
    return clean(el.getAttribute("placeholder")) || clean(el.getAttribute("title")) || clean((el.name || "").replace(/[_\-\[\]]+/g, " "));
  }

  function groupLabel(inputs, optionLabels) {
    const first = inputs[0];
    const fs = first.closest("fieldset");
    if (fs && fs.querySelector("legend")) { const t = textOf(fs.querySelector("legend")); if (t) return t; }
    const grp = first.closest("[role=radiogroup], [role=group]");
    if (grp) {
      const lb = grp.getAttribute("aria-labelledby");
      const t = clean(grp.getAttribute("aria-label")) || (lb && clean((document.getElementById(lb) || {}).textContent));
      if (t) return t;
    }
    // Smallest ancestor holding the whole group; its text minus the option labels is the question.
    let node = first.parentElement;
    while (node && !inputs.every((i) => node.contains(i))) node = node.parentElement;
    for (let i = 0; i < 3 && node; i++, node = node.parentElement) {
      const cand = [...node.querySelectorAll("label, legend, [class*=label i], [class*=question i], h3, h4, h5, p, span, div")]
        .find((c) => !inputs.some((inp) => c.contains(inp) || (inp.labels && [...inp.labels].includes(c))) && textOf(c) && !optionLabels.includes(textOf(c)));
      if (cand) return textOf(cand);
      const t = textOf(node, optionLabels); if (t) return t.slice(0, 300);
    }
    return clean((first.name || "").replace(/[_\-\[\]]+/g, " "));
  }

  let fields = new Map(); // id -> { els, type, label, options, optionEls }

  function collect() {
    fields = new Map();
    const groups = new Map();
    let n = 0;
    for (const el of document.querySelectorAll("input, textarea, select")) {
      const type = el.tagName === "SELECT" ? "select" : el.tagName === "TEXTAREA" ? "textarea" : (el.type || "text").toLowerCase();
      if (SKIP_TYPES.has(type) || el.disabled || el.readOnly || !visible(el)) continue;
      if (el.closest("#orbit-autofill-root")) continue;
      if (type === "radio" || type === "checkbox") {
        const key = type + ":" + (el.name || "solo" + n++) + ":" + ((el.form && [...document.forms].indexOf(el.form)) || 0);
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(el);
        continue;
      }
      const id = "f" + fields.size;
      const f = { els: [el], type, label: labelFor(el), options: [], required: el.required || el.getAttribute("aria-required") === "true" };
      // Format hints the form shows ("MM/DD/YYYY", helper text under the field).
      const help = (el.getAttribute("aria-describedby") || "").split(/\s+/).map((id) => (document.getElementById(id) || {}).textContent || "").join(" ");
      f.placeholder = clean([el.getAttribute("placeholder"), help].filter(Boolean).join(" · ")).slice(0, 200);
      if (f.placeholder === f.label || /^select/i.test(f.placeholder)) f.placeholder = "";
      if (type === "select") f.options = [...el.options].map((o) => clean(o.textContent)).filter((t) => t && !/^(select|choose|please select|--)/i.test(t));
      // Custom dropdowns (react-select and friends): a tiny text input inside a styled "control".
      if (type !== "select" && (el.getAttribute("role") === "combobox" || el.getAttribute("aria-autocomplete") || el.closest('[class*="select__control"]'))) {
        f.combo = true;
        f.control = el.closest('[class*="select__control"], [class*="-control"]') || el.parentElement;
      }
      if (el.maxLength > 0) f.maxLength = el.maxLength;
      fields.set(id, f);
    }
    for (const inputs of groups.values()) {
      const type = inputs[0].type;
      const optionLabels = inputs.map((i) => labelFor(i));
      const id = "f" + fields.size;
      if (inputs.length === 1 && type === "checkbox") {
        fields.set(id, { els: inputs, type, label: optionLabels[0], options: [], required: inputs[0].required });
      } else {
        fields.set(id, { els: inputs, type, label: groupLabel(inputs, optionLabels), options: optionLabels, required: inputs.some((i) => i.required) });
      }
    }
    return fields;
  }

  // ---------- Writing values (in a way React/Vue/Angular forms notice) ----------

  const fire = (el, names) => names.forEach((n) => el.dispatchEvent(new Event(n, { bubbles: true })));
  function setNative(el, value, keepFocus) {
    const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, "value").set;
    el.focus();
    setter.call(el, value);
    fire(el, ["input", "change"]);
    if (!keepFocus) el.blur();
  }

  // ---------- Custom dropdowns ----------

  const key = (el, k, code) => el.dispatchEvent(new KeyboardEvent("keydown", { key: k, code: k, keyCode: code, which: code, bubbles: true, cancelable: true }));
  const press = (el) => ["mousedown", "mouseup", "click"].forEach((t) => el.dispatchEvent(new MouseEvent(t, { bubbles: true, cancelable: true, button: 0 })));
  const shown = (el) => { const r = el.getBoundingClientRect(); return r.width > 1 && r.height > 1; };

  function menuOptions(el) {
    const id = el.getAttribute("aria-controls") || el.getAttribute("aria-owns");
    const scope = (id && document.getElementById(id)) || document;
    return [...scope.querySelectorAll('[role=option], [class*="select__option"]')].filter(shown);
  }

  async function openMenu(f) {
    const el = f.els[0];
    el.focus();
    let opts = menuOptions(el);
    if (!opts.length) { (f.control || el).dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0 })); await sleep(140); opts = menuOptions(el); }
    if (!opts.length) { key(el, "ArrowDown", 40); await sleep(160); opts = menuOptions(el); }
    return opts;
  }

  async function closeMenu(f) {
    const el = f.els[0];
    if (menuOptions(el).length) key(el, "Escape", 27);
    el.blur();
    await sleep(40);
  }

  // Open each custom dropdown once to learn its options, so answers can be matched to real choices.
  async function probeCombos() {
    for (const f of fields.values()) {
      if (!f.combo) continue;
      const opts = await openMenu(f);
      f.options = [...new Set(opts.map((o) => clean(o.textContent)).filter(Boolean))].slice(0, 300);
      f.multi = /all that apply|select all|one or more/i.test(f.label) || !!(f.control && f.control.querySelector('[class*="multi"]'));
      await closeMenu(f);
    }
  }

  function comboValue(f) {
    const c = f.control || f.els[0].parentElement;
    const many = [...c.querySelectorAll('[class*="multi-value__label"], [class*="multiValue"] [class*="abel"]')].map((n) => clean(n.textContent));
    if (many.length) return many.join(" | ");
    const one = c.querySelector('[class*="single-value"], [class*="singleValue"]');
    return one ? clean(one.textContent) : "";
  }

  async function setCombo(f, value) {
    const el = f.els[0];
    const wanted = f.multi ? value.split("|").map(clean).filter(Boolean) : [clean(value)];
    let picked = 0;
    for (const w of wanted) {
      let opts = await openMenu(f);
      let pick = opts.find((o) => same(o.textContent, w));
      if (!pick && opts.length) { // close wording: "Asian" vs "Asian (Not Hispanic or Latino)", but only if unambiguous
        const lw = w.toLowerCase();
        const near = opts.filter((o) => { const t = clean(o.textContent).toLowerCase(); return t.startsWith(lw + " ") || t.startsWith(lw + ",") || lw.startsWith(t + " "); });
        if (near.length === 1) pick = near[0];
      }
      if (!pick) { // search-as-you-type dropdowns (schools, locations) only list options after typing
        setNative(el, w, true);
        await sleep(600);
        opts = menuOptions(el);
        pick = opts.find((o) => same(o.textContent, w)) || opts.find((o) => clean(o.textContent).toLowerCase().includes(w.toLowerCase()));
      }
      if (pick) { press(pick); picked++; await sleep(120); } else { setNative(el, "", true); await closeMenu(f); }
    }
    await closeMenu(f);
    // Only claim success if the dropdown now really shows a selection.
    return picked > 0 && comboValue(f) !== "";
  }
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const same = (a, b) => clean(a).toLowerCase() === clean(b).toLowerCase();

  async function setValue(f, value) {
    const el = f.els[0];
    if (f.combo) return setCombo(f, value);
    if (f.type === "select") {
      const opt = [...el.options].find((o) => same(o.textContent, value));
      if (!opt) return false;
      el.value = opt.value; fire(el, ["input", "change"]);
      return true;
    }
    if (f.type === "radio") {
      const i = f.options.findIndex((o) => same(o, value));
      if (i < 0) return false;
      if (!f.els[i].checked) f.els[i].click();
      return true;
    }
    if (f.type === "checkbox") {
      if (!f.options.length) { // lone checkbox
        const want = /^(yes|true|on|checked|1)$/i.test(clean(value));
        if (el.checked !== want) el.click();
        return true;
      }
      const wanted = value.split("|").map(clean);
      let hit = false;
      f.options.forEach((o, i) => { if (wanted.some((w) => same(w, o))) { hit = true; if (!f.els[i].checked) f.els[i].click(); } });
      return hit;
    }
    if (f.type === "date" && /^\d{4}-\d{2}$/.test(value)) value += "-01";
    if (f.type === "month" && /^\d{4}-\d{2}-\d{2}$/.test(value)) value = value.slice(0, 7);
    setNative(el, value);
    return true;
  }

  async function attachResume(f) {
    const r = await send({ type: "resume" });
    if (!r.base64) return false;
    const bytes = Uint8Array.from(atob(r.base64), (c) => c.charCodeAt(0));
    const mime = /\.pdf$/i.test(r.name) ? "application/pdf" : /\.docx$/i.test(r.name)
      ? "application/vnd.openxmlformats-officedocument.wordprocessingml.document" : "application/octet-stream";
    const dt = new DataTransfer();
    dt.items.add(new File([bytes], r.name, { type: mime }));
    f.els[0].files = dt.files;
    fire(f.els[0], ["input", "change"]);
    return true;
  }

  function currentValue(f) {
    const el = f.els[0];
    if (f.combo) return comboValue(f);
    if (f.type === "select") return el.selectedIndex >= 0 ? clean(el.options[el.selectedIndex].textContent) : "";
    if (f.type === "radio") { const i = f.els.findIndex((e) => e.checked); return i < 0 ? "" : f.options[i]; }
    if (f.type === "checkbox") return f.options.length ? f.options.filter((_, i) => f.els[i].checked).join(" | ") : (el.checked ? "Yes" : "");
    return el.value || "";
  }

  const mark = (f, color, title) => f.els.forEach((e) => {
    const target = f.combo && f.control ? f.control
      : (e.type === "radio" || e.type === "checkbox") ? (e.closest("label") || e.parentElement || e) : e;
    target.style.outline = "2px solid " + color; target.style.outlineOffset = "2px";
    if (title) target.title = title;
  });

  // ---------- Panel ----------

  const host = document.createElement("div");
  host.id = "orbit-autofill-root";
  host.style.cssText = "all:initial;position:fixed;right:18px;bottom:18px;z-index:2147483647;";
  const root = host.attachShadow({ mode: "closed" });
  root.innerHTML = `
    <style>
      * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
      [hidden] { display: none !important; }
      .pill { background:#121214; color:#fff; border:1px solid #ffffff26; border-radius:999px; padding:8px 15px 8px 9px; font-size:13px;
              font-weight:600; cursor:pointer; box-shadow:0 6px 20px #0004; display:flex; gap:8px; align-items:center; }
      .dot { width:22px; height:22px; flex:none; display:block; }
      .card { width:340px; max-height:72vh; overflow:auto; background:#121214; color:#fff; border:1px solid #ffffff1f;
              border-radius:22px; padding:14px; box-shadow:0 12px 36px #00000080; font-size:13px; }
      .head { display:flex; align-items:center; gap:8px; font-weight:700; font-size:14px; margin-bottom:10px; }
      .head span { flex:1; } .x { cursor:pointer; opacity:.6; font-size:15px; padding:0 4px; }
      button.main { width:100%; border:0; border-radius:999px; padding:11px; font-weight:700; font-size:13px; cursor:pointer;
                    background:linear-gradient(#bdf583,#a3ea63); color:#0f140d; }
      button.ghost { border:0; background:#ffffff1c; color:#fff; border-radius:999px; padding:8px 10px;
                     font-size:12px; font-weight:600; cursor:pointer; flex:1; }
      button:disabled { opacity:.5; cursor:default; }
      .status { color:#ffffffa6; margin:10px 0 4px; line-height:1.45; } .err { color:#ffbd52; }
      .q { margin-top:10px; background:#ffffff0f; border-radius:14px; padding:10px; }
      .q label { display:block; color:#fff; font-weight:600; margin-bottom:6px; line-height:1.35; }
      .q input, .q select, .q textarea { width:100%; background:#ffffff1c; color:#fff; border:0; border-radius:10px;
                    padding:7px 8px; font-size:13px; } .q select option { color:#000; }
      .row { display:flex; gap:8px; margin-top:10px; } .legend { color:#ffffff80; font-size:11px; margin-top:10px; line-height:1.5; }
      b.g { color:#8ee05a; } b.y { color:#ffd166; } b.o { color:#ffb86b; }
    </style>
    <div class="pill" id="pill"><svg class="dot" viewBox="0 0 24 24" aria-hidden="true"><defs><linearGradient id="og" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#ffa84d"/><stop offset=".36" stop-color="#f56b8c"/><stop offset=".7" stop-color="#8f6bff"/><stop offset="1" stop-color="#458fff"/></linearGradient></defs><rect width="24" height="24" rx="5.4" fill="#121214"/><g transform="rotate(-25 12 12)" fill="#fff"><circle cx="12" cy="12" r="4.6"/><ellipse cx="12" cy="12" rx="9.4" ry="2.2" fill="none" stroke="#b3f273" stroke-width="1.3"/><circle cx="15.5" cy="5" r="1.2" fill="#b3f273"/></g></svg>Orbit autofill</div>
    <div class="card" id="card" hidden>
      <div class="head"><svg class="dot" viewBox="0 0 24 24" aria-hidden="true"><defs><linearGradient id="og2" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#ffa84d"/><stop offset=".36" stop-color="#f56b8c"/><stop offset=".7" stop-color="#8f6bff"/><stop offset="1" stop-color="#458fff"/></linearGradient></defs><rect width="24" height="24" rx="5.4" fill="#121214"/><g transform="rotate(-25 12 12)" fill="#fff"><circle cx="12" cy="12" r="4.6"/><ellipse cx="12" cy="12" rx="9.4" ry="2.2" fill="none" stroke="#b3f273" stroke-width="1.3"/><circle cx="15.5" cy="5" r="1.2" fill="#b3f273"/></g></svg><span>Orbit</span><div class="x" id="close">✕</div></div>
      <button class="main" id="go">Autofill this page</button>
      <div class="status" id="status"></div>
      <div id="asks"></div>
      <div class="row" id="actions" hidden>
        <button class="ghost" id="save">Remember my answers</button>
        <button class="ghost" id="applied">Mark as applied</button>
      </div>
      <div class="legend" id="legend" hidden><b class="g">Green</b> filled · <b class="y">yellow</b> AI draft, read before sending ·
        <b class="o">orange</b> needs you. Orbit never clicks Submit.</div>
    </div>`;
  const $ = (id) => root.getElementById(id);
  const status = (t, err) => { $("status").textContent = t; $("status").className = "status" + (err ? " err" : ""); };

  function show(open) {
    if (!host.isConnected) document.documentElement.appendChild(host);
    $("card").hidden = !open; $("pill").hidden = open;
  }
  $("pill").onclick = () => show(true);
  $("close").onclick = () => show(false);

  const jobInfo = () => {
    const site = document.querySelector('meta[property="og:site_name"]');
    return {
      url: location.href.split("#")[0],
      title: document.title.slice(0, 200),
      company: (site && site.content) || location.hostname.replace(/^(www|jobs|careers|boards|apply)\./, "").split(".")[0],
      text: (document.body.innerText || "").slice(0, 6000),
    };
  };

  async function autofill() {
    $("go").disabled = true; $("asks").innerHTML = "";
    status("Reading the form…");
    collect();
    await probeCombos();
    // A custom dropdown with known options is a choice question: one answer, or several for "all that apply".
    const kind = (f) => (f.combo && f.options.length ? (f.multi ? "checkbox" : "select") : f.type);
    const payload = [...fields].map(([id, f]) => ({ id, label: f.label, type: kind(f), options: f.options, required: f.required, maxLength: f.maxLength, placeholder: f.placeholder || undefined }));
    if (!payload.length) { status("No form fields found on this page.", true); $("go").disabled = false; return; }
    status(`Filling ${payload.length} fields… (AI answers can take a few seconds)`);
    const r = await send({ type: "fill", fields: payload, job: jobInfo() });
    $("go").disabled = false;
    if (r.error || !r.answers) { status(r.error || "Orbit didn't answer.", true); return; }

    let filled = 0, drafts = 0; const asks = []; let note = "";
    for (const a of r.answers) {
      const f = fields.get(a.id); if (!f) continue;
      if (a.action === "file") { if (await attachResume(f)) { filled++; mark(f, "#4dc76b"); } continue; }
      if (a.action === "ask") { asks.push([a, f]); mark(f, "#ffb86b", "Orbit needs your answer"); if (a.note) note = a.note; continue; }
      if (a.action !== "fill") continue;
      if (currentValue(f) && !same(currentValue(f), a.value) && f.type !== "select") continue; // don't overwrite what you chose
      if (await setValue(f, a.value)) {
        filled++;
        if (a.draft) { drafts++; mark(f, "#ffd166", "AI draft from Orbit: review before submitting"); } else mark(f, "#4dc76b");
      } else { asks.push([{ ...a, ask: f.label }, f]); mark(f, "#ffb86b", "Orbit needs your answer"); }
    }
    status(`Filled ${filled}` + (drafts ? ` · ${drafts} AI draft${drafts > 1 ? "s" : ""} to review` : "") +
           (asks.length ? ` · ${asks.length} need you` : "") + (note ? `\n${note}` : ""));
    $("actions").hidden = false; $("legend").hidden = false;
    renderAsks(asks);
  }

  function renderAsks(asks) {
    const box = $("asks"); box.innerHTML = "";
    if (!asks.length) return;
    const inputs = [];
    for (const [a, f] of asks) {
      const q = document.createElement("div"); q.className = "q";
      const lab = document.createElement("label"); lab.textContent = a.ask || f.label; q.appendChild(lab);
      let inp;
      if (f.options.length && f.type !== "checkbox" && !f.multi) {
        inp = document.createElement("select");
        inp.appendChild(new Option("Choose…", ""));
        f.options.forEach((o) => inp.appendChild(new Option(o, o)));
      } else if (f.type === "textarea") { inp = document.createElement("textarea"); inp.rows = 3; }
      else { inp = document.createElement("input"); if (f.options.length) { inp.placeholder = "Pick any, separated by |"; inp.title = f.options.join(" | "); } }
      q.appendChild(inp); box.appendChild(q); inputs.push([inp, f]);
    }
    const btn = document.createElement("button");
    btn.className = "main"; btn.style.marginTop = "12px"; btn.textContent = "Fill these and remember them";
    btn.onclick = async () => {
      const items = [];
      for (const [inp, f] of inputs) {
        const v = inp.value.trim(); if (!v) continue;
        if (await setValue(f, v)) { mark(f, "#4dc76b"); items.push({ question: f.label, answer: v, type: f.type }); inp.closest(".q").remove(); }
      }
      if (items.length) {
        const r = await send({ type: "save", items });
        status(r.error ? r.error : `Saved ${r.saved} answer${r.saved === 1 ? "" : "s"} for next time.`, !!r.error);
      }
      if (!box.querySelector(".q")) btn.remove();
    };
    box.appendChild(btn);
  }

  // Learn from what's on the page. Short answers are reused directly; longer written answers are
  // kept as material for future drafts (Orbit sorts them by length).
  async function rememberPage(quiet) {
    collect();
    const items = [...fields.values()].filter((f) => f.type !== "file")
      .map((f) => ({ question: f.label, answer: currentValue(f), type: f.type })).filter((i) => i.question && i.answer && i.answer.length <= 5000);
    if (!items.length) return;
    const r = await send({ type: "save", items });
    if (!quiet) status(r.error ? r.error : `Saved ${r.saved} new answer${r.saved === 1 ? "" : "s"} for next time.`, !!r.error);
  }

  $("go").onclick = autofill;
  $("save").onclick = () => rememberPage(false);
  $("applied").onclick = async () => { const r = await send({ type: "applied", job: jobInfo() }); status(r.error || "Added to your applications in Orbit.", !!r.error); };
  // When you submit, quietly remember your answers and log the application.
  document.addEventListener("submit", () => { rememberPage(true); send({ type: "applied", job: jobInfo() }); }, true);

  window.__orbit = { show, collect, autofill, _fields: () => fields };
  // Appear on its own only where there's a real form; the toolbar button forces it anywhere.
  const hasForm = collect().size >= 3;
  if (window.__orbitForce ? (hasForm || window.top === window) : hasForm) show(!!window.__orbitForce);
})();
