// Orbit Autofill content script.
// Finds the questions on the page (real inputs, custom dropdowns, and button-style choices),
// asks the Orbit app what goes in each, fills them, checks each one took, and asks you about
// anything it doesn't know. When you fill or fix something yourself, it remembers that too.
// It never submits a form.
(() => {
  if (window.__orbit) { if (window.__orbitForce) window.__orbit.show(true); return; }

  const send = (msg) => new Promise((resolve) => {
    try {
      chrome.runtime.sendMessage(msg, (r) => resolve(r || { error: (chrome.runtime.lastError || {}).message || "No reply from Orbit." }));
    } catch (e) { resolve({ error: "Reload the page: the Orbit extension was updated." }); }
  });
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  // ---------- Reading the form ----------

  const SKIP_TYPES = new Set(["hidden", "submit", "button", "reset", "image", "password", "search"]);
  const clean = (s) => (s || "").replace(/\s+/g, " ").replace(/\s*\*\s*$/, "").trim();
  const same = (a, b) => clean(a).toLowerCase() === clean(b).toLowerCase();
  const shown = (el) => { const r = el.getBoundingClientRect(); return r.width > 1 && r.height > 1; };
  const visible = (el) => {
    if (el.type === "file") return true; // upload inputs are usually hidden behind a styled button
    const cs = getComputedStyle(el);
    return shown(el) && cs.visibility !== "hidden" && cs.display !== "none";
  };
  const ours = (el) => !!el.closest("#orbit-autofill-root");

  function textOf(node, exclude) {
    if (!node) return "";
    const copy = node.cloneNode(true);
    copy.querySelectorAll("input, select, textarea, button, [role=button], [role=radio], [role=checkbox], script, style, svg, [role=listbox], [role=option]").forEach((n) => n.remove());
    let t = clean(copy.textContent);
    for (const x of exclude || []) if (x) t = clean(t.replace(x, " "));
    return t;
  }

  function labelFor(el) {
    if (el.labels && el.labels.length) { const t = textOf(el.labels[0]); if (t) return t; }
    const lb = el.getAttribute("aria-labelledby");
    if (lb) {
      const t = clean(lb.split(/\s+/).filter((id) => id !== el.id).map((id) => (document.getElementById(id) || {}).textContent || "").join(" "));
      if (t) return t;
    }
    const al = clean(el.getAttribute("aria-label")); if (al) return al;
    // Walk up a few levels looking for a label-like element that belongs to this field alone.
    let node = el;
    for (let i = 0; i < 4 && node.parentElement; i++) {
      node = node.parentElement;
      if (node.querySelectorAll("input:not([type=hidden]), select, textarea, button[aria-haspopup=listbox]").length > 1) break;
      const cand = node.querySelector("label, legend, [class*=label i], [class*=question i], h3, h4, h5");
      if (cand && !cand.contains(el)) { const t = textOf(cand); if (t) return t; }
    }
    return clean(el.getAttribute("placeholder")) || clean(el.getAttribute("title")) || clean((el.name || "").replace(/[_\-\[\]]+/g, " "));
  }

  // "Month" alone means nothing; "From Month" (Workday-style split dates) does.
  function withGroup(el, label) {
    if (!/^(month|year|day|mm|yyyy|yy|dd)$/i.test(label)) return label;
    const g = el.closest("fieldset, [role=group]");
    let t = "";
    if (g) {
      const lb = g.getAttribute("aria-labelledby");
      t = clean(g.getAttribute("aria-label")) || (lb && clean((document.getElementById(lb) || {}).textContent)) ||
          (g.querySelector("legend") ? textOf(g.querySelector("legend")) : "");
    }
    if (!t) { // nearest short label above the box
      let n = el.parentElement;
      for (let i = 0; i < 3 && n && !t; i++, n = n.parentElement) {
        const cand = n.querySelector("label, legend, [class*=label i]");
        if (cand && !cand.contains(el) && textOf(cand) !== label) t = textOf(cand);
      }
    }
    return t && t.length < 60 ? t + " " + label : label;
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

  // Which education/work entry a field belongs to, so the second "School" gets your second school.
  function sectionOf(el) {
    let n = el;
    for (let i = 0; i < 9 && n && n !== document.body; i++, n = n.parentElement) {
      const s = ((n.id || "") + " " + (typeof n.className === "string" ? n.className : "") + " " +
                 (n.getAttribute("data-automation-id") || "") + " " + (n.getAttribute("name") || "")).toLowerCase();
      // Only a small block counts; a page-wide class like "candidate-experience" says nothing.
      const small = () => n.querySelectorAll("input:not([type=hidden]), select, textarea").length <= 14;
      if (/educat|school/.test(s) && small()) return "education";
      if (/employ|experience|work-?hist|workhist|job-?hist/.test(s) && small()) return "experience";
      // A heading just above this block ("Education", "Work experience").
      let sib = n.previousElementSibling;
      for (let k = 0; k < 3 && sib; k++, sib = sib.previousElementSibling) {
        const t = clean(sib.textContent);
        if (t.length > 40) break;
        if (/^education\b/i.test(t)) return "education";
        if (/^(work |professional )?(experience|employment)( history)?\b/i.test(t)) return "experience";
      }
    }
    return undefined;
  }

  // ---------- Button-style choices (Yes/No toggles, option cards, chips) ----------

  const BTN_SEL = 'button, [role=button], [role=radio], [role=checkbox], [role=switch], [aria-pressed]';
  // Buttons that do things rather than answer something.
  const ACTION_TEXT = /^(submit|apply|next|back|previous|continue|save|cancel|upload|attach|remove|delete|clear|add|edit|enter manually|locate me|sign in|log in|sign up|close|done|review|download|select files?|choose files?|browse|dropbox|google drive|paste|autofill|reset|search|skip|share|print|accept( all)?( cookies)?|reject( all)?|allow( all)?|deny|got it|dismiss|manage)\b/i;
  const NOT_HERE = "nav, header, footer, [role=menu], [role=listbox], [role=toolbar], [role=tablist], [class*=cookie i], [id*=cookie i], [class*=consent i], [id*=consent i], [id*=onetrust i], [class*=toolbar i], [class*=pagination i], [class*=datepicker i], [class*=calendar i]";
  const ON_CLASS = /(^|[\s_-])(selected|active|checked|pressed|is-?on|chosen)([\s_-]|$)/i;

  function attrOn(b) {
    for (const a of ["aria-pressed", "aria-checked", "aria-selected"]) if (b.getAttribute(a) === "true") return true;
    const ds = [b.getAttribute("data-state"), b.getAttribute("data-selected"), b.getAttribute("data-active"), b.getAttribute("data-checked")].join(" ");
    if (/\b(on|checked|active|selected|true)\b/i.test(ds)) return true;
    const cls = typeof b.className === "string" ? b.className : "";
    return ON_CLASS.test(cls);
  }
  const look = (b) => { const cs = getComputedStyle(b); return [cs.backgroundColor, cs.color, cs.borderColor, cs.fontWeight].join("|"); };

  // How each button looked when Orbit first saw it (normally: nothing selected yet).
  const firstLook = new WeakMap();
  const noteLook = (b) => { if (!firstLook.has(b)) firstLook.set(b, look(b)); };

  // Which buttons of a group are selected. Uses what the page says (aria/data/class) and, if it says
  // nothing, which button now looks different from how it first looked.
  function buttonStates(f) {
    refreshButtons(f);
    const on = f.els.map(attrOn);
    if (on.some(Boolean)) return on;
    const changed = f.els.map((b) => firstLook.has(b) && firstLook.get(b) !== look(b));
    const n = changed.filter(Boolean).length;
    if (n && (f.multi || n === 1) && n < f.els.length) return changed;
    // Several buttons: the single one styled unlike all the others.
    if (f.els.length >= 3) {
      const looks = f.els.map(look);
      return looks.map((l) => looks.filter((x) => x === l).length === 1 && new Set(looks).size === 2);
    }
    return on;
  }

  // React and friends sometimes replace the buttons after a click; find them again by their text.
  function refreshButtons(f) {
    if (!f.buttons || f.els.every((b) => b.isConnected) || !f.container.isConnected) return;
    const now = [...f.container.querySelectorAll(BTN_SEL)];
    f.els = f.options.map((o) => now.find((b) => same(b.textContent, o)) || f.els[0]);
  }

  function realClick(el) {
    const o = { bubbles: true, cancelable: true, composed: true, button: 0, view: window };
    try { el.dispatchEvent(new PointerEvent("pointerdown", o)); } catch (e) {}
    el.dispatchEvent(new MouseEvent("mousedown", o));
    try { el.dispatchEvent(new PointerEvent("pointerup", o)); } catch (e) {}
    el.dispatchEvent(new MouseEvent("mouseup", o));
    el.click();
  }

  function questionFor(container, optionLabels, members) {
    const lb = container.getAttribute("aria-labelledby");
    const t0 = clean(container.getAttribute("aria-label")) || (lb && clean(lb.split(/\s+/).map((id) => (document.getElementById(id) || {}).textContent || "").join(" ")));
    if (t0) return t0;
    const fs = container.closest("fieldset");
    if (fs && fs.querySelector("legend")) { const t = textOf(fs.querySelector("legend")); if (t) return t; }
    let node = container;
    for (let i = 0; i < 5 && node && node !== document.body; i++) {
      const t = textOf(node, optionLabels);
      if (t) return t.slice(0, 300);
      const up = node.parentElement;
      if (!up) break;
      // Stop before climbing into a block that holds other questions.
      const others = [...up.querySelectorAll("input:not([type=hidden]), select, textarea, " + BTN_SEL)]
        .filter((x) => !members.includes(x) && !members.some((m) => m.contains(x)) && shown(x) && (clean(x.textContent) || x.matches("input, select, textarea")));
      if (others.length) {
        const prev = node.previousElementSibling; const pt = prev && textOf(prev);
        return pt ? pt.slice(0, 300) : "";
      }
      node = up;
    }
    return "";
  }

  function buttonGroups(taken) {
    const parents = new Map();
    for (const b of document.querySelectorAll(BTN_SEL)) {
      if (ours(b) || b.matches("input, select, textarea, [role=option], [role=menuitem], [role=tab]")) continue;
      if (b.type === "submit" || b.disabled || b.getAttribute("aria-disabled") === "true" || b.getAttribute("aria-haspopup")) continue;
      if (!visible(b) || b.closest(NOT_HERE) || b.querySelector("input, select, textarea") || taken.some((c) => c && c.contains(b))) continue;
      const t = clean(b.textContent);
      if (!t || t.length > 90 || ACTION_TEXT.test(t)) continue;
      const p = b.closest("[role=radiogroup], [role=group]") || b.parentElement;
      if (!parents.has(p)) parents.set(p, []);
      parents.get(p).push(b);
    }
    const out = [];
    for (const [p, bs] of parents) {
      // Some sites wrap each button in its own div: treat siblings' wrappers as one group.
      if (bs.length < 2 || bs.length > 12) continue;
      const options = bs.map((b) => clean(b.textContent));
      if (new Set(options.map((o) => o.toLowerCase())).size !== options.length) continue;
      const label = questionFor(p, options, bs);
      if (!label || /cookie|consent|privacy preferences|tracking/i.test(label)) continue;
      const multi = bs.some((b) => b.getAttribute("role") === "checkbox") || /all that apply|select all|one or more|select any/i.test(label);
      bs.forEach(noteLook);
      const f = { els: bs, type: multi ? "checkbox" : "radio", buttons: true, multi, container: p, markEl: p, label, options,
                  required: !!p.closest("[aria-required=true]") || /\*/.test((p.parentElement || p).textContent.slice(0, 400)) };
      out.push(f);
    }
    // Wrapped buttons (<div><button>Yes</button></div><div><button>No</button></div>): one button per parent.
    const singles = [...parents].filter(([, bs]) => bs.length === 1).map(([p, bs]) => [p.parentElement, bs[0]]);
    const byGrand = new Map();
    for (const [g, b] of singles) { if (!g) continue; if (!byGrand.has(g)) byGrand.set(g, []); byGrand.get(g).push(b); }
    for (const [g, bs] of byGrand) {
      if (bs.length < 2 || bs.length > 12 || bs.some((b) => out.some((f) => f.els.includes(b)))) continue;
      const options = bs.map((b) => clean(b.textContent));
      if (new Set(options.map((o) => o.toLowerCase())).size !== options.length) continue;
      const label = questionFor(g, options, bs);
      if (!label || /cookie|consent|privacy preferences|tracking/i.test(label)) continue;
      const multi = /all that apply|select all|one or more|select any/i.test(label);
      bs.forEach(noteLook);
      out.push({ els: bs, type: multi ? "checkbox" : "radio", buttons: true, multi, container: g, markEl: g, label, options, required: false });
    }
    return out;
  }

  let fields = new Map(); // id -> { els, type, label, options, ... }

  function collect() {
    fields = new Map();
    const list = [];
    const groups = new Map();
    let n = 0;
    for (const el of document.querySelectorAll("input, textarea, select")) {
      const type = el.tagName === "SELECT" ? "select" : el.tagName === "TEXTAREA" ? "textarea" : (el.type || "text").toLowerCase();
      if (SKIP_TYPES.has(type) || el.disabled || el.readOnly || !visible(el) || ours(el)) continue;
      if (el.getAttribute("aria-hidden") === "true" || el.tabIndex < 0 && !el.id && !el.name) continue; // hidden helper inputs
      if (type === "radio" || type === "checkbox") {
        const key = type + ":" + (el.name || "solo" + n++) + ":" + ((el.form && [...document.forms].indexOf(el.form)) || 0);
        if (!groups.has(key)) groups.set(key, []);
        groups.get(key).push(el);
        continue;
      }
      const f = { els: [el], type, label: withGroup(el, labelFor(el)), options: [], required: el.required || el.getAttribute("aria-required") === "true" };
      // Format hints the form shows ("MM/DD/YYYY", helper text under the field).
      const help = (el.getAttribute("aria-describedby") || "").split(/\s+/).map((id) => (document.getElementById(id) || {}).textContent || "").join(" ");
      f.placeholder = clean([el.getAttribute("placeholder"), help].filter(Boolean).join(" · ")).slice(0, 200);
      if (f.placeholder === f.label || /^select/i.test(f.placeholder)) f.placeholder = "";
      if (type === "select") f.options = [...el.options].map((o) => clean(o.textContent)).filter((t) => t && !/^(select|choose|please select|--)/i.test(t));
      // Custom dropdowns (react-select and friends): a tiny text input inside a styled "control".
      if (type !== "select" && (el.getAttribute("role") === "combobox" || el.getAttribute("aria-autocomplete") || el.closest('[class*="select__control"]'))) {
        f.combo = true;
        f.control = el.closest('[class*="select__control"], [class*="-control"]') || el.parentElement;
        f.markEl = f.control;
      }
      if (el.maxLength > 0) f.maxLength = el.maxLength;
      list.push(f);
    }
    // Workday-style dropdowns: a button that opens a list.
    for (const b of document.querySelectorAll("button[aria-haspopup=listbox], [role=combobox]:not(input)")) {
      if (ours(b) || !visible(b) || b.disabled || b.querySelector("input") || list.some((f) => f.els[0] === b || (f.control && f.control.contains(b)))) continue;
      list.push({ els: [b], type: "text", combo: true, btnCombo: true, control: b, markEl: b, label: labelFor(b), options: [],
                  required: b.getAttribute("aria-required") === "true" });
    }
    for (const inputs of groups.values()) {
      const type = inputs[0].type;
      const optionLabels = inputs.map((i) => labelFor(i));
      if (inputs.length === 1 && type === "checkbox") list.push({ els: inputs, type, label: optionLabels[0], options: [], required: inputs[0].required });
      else list.push({ els: inputs, type, label: groupLabel(inputs, optionLabels), options: optionLabels, required: inputs.some((i) => i.required) });
    }
    const taken = list.map((f) => f.control || null).concat(list.filter((f) => f.type === "radio" || f.type === "checkbox").map((f) => f.els[0].closest("fieldset")));
    list.push(...buttonGroups(taken));
    // Document order, so repeated blocks count up correctly and the panel reads top to bottom.
    list.sort((a, b) => (a.els[0].compareDocumentPosition(b.els[0]) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
    const seenInSection = {};
    for (const f of list) {
      f.section = sectionOf(f.els[0]);
      if (f.section) {
        const k = f.section + ":" + f.label.toLowerCase();
        f.index = seenInSection[k] || 0;
        seenInSection[k] = f.index + 1;
      }
      fields.set("f" + fields.size, f);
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
  const JUNK_OPTION = /^(no options?|no results?( found)?|no matches( found)?|loading\W*|searching\W*|type to search.*|start typing.*|please enter.*|enter \d+ or more.*)$/i;

  // The list that belongs to this dropdown only. Never read the whole page: several lists can be
  // open at once, and mixing them up ("Gender" offering "Yes / No") is what made answers fail to match.
  function menuScope(f) {
    const el = f.els[0];
    const id = el.getAttribute("aria-controls") || el.getAttribute("aria-owns");
    const own = id && document.getElementById(id);
    if (own) return own;
    if (f.control) {
      // react-select keeps its menu next to the control, inside the dropdown's container.
      const box = f.control.closest('[class*="-container"]:not([class*="value-container"]):not([class*="input-container"])') || f.control.parentElement;
      if (box && box.querySelector('[class*="menu"], [role=listbox]')) return box;
    }
    // A pop-up layer elsewhere on the page (Workday): only trust it if it's the only list open.
    const open = [...document.querySelectorAll('[role=listbox], [class*="select__menu-list"], [class*="menu-list"]')].filter((m) => shown(m) && !ours(m));
    return open.length === 1 ? open[0] : null;
  }
  function menuOptions(f) {
    const scope = menuScope(f);
    if (!scope) return [];
    return [...scope.querySelectorAll('[role=option], [class*="select__option"]')].filter((o) => shown(o) && !ours(o) && !JUNK_OPTION.test(clean(o.textContent)));
  }
  const optionList = (opts) => [...new Set(opts.map((o) => clean(o.textContent)).filter(Boolean))].slice(0, 300);
  const isOpen = (f) => f.els[0].getAttribute("aria-expanded") === "true" || menuOptions(f).length > 0;

  // Options that load from a server show up a moment later; wait until the list stops changing.
  async function settledOptions(f, ms, quick) {
    const end = Date.now() + ms;
    let last = "", opts = [];
    while (Date.now() < end) {
      opts = menuOptions(f);
      const sig = opts.map((o) => o.textContent).join("\n");
      // A list Orbit has already read doesn't need to settle: take it as soon as it's there.
      if (opts.length && (sig === last || quick)) return opts;
      last = sig;
      await sleep(90);
    }
    return opts;
  }

  // Greenhouse's dropdowns open only on a full click (pointer + mouse events), not a bare mousedown.
  async function openMenu(f, wait) {
    const el = f.els[0];
    if (!isOpen(f)) {
      realClick(f.btnCombo ? el : (f.control || el));
      await sleep(60);
      if (!isOpen(f) && !f.btnCombo) { el.focus(); key(el, "ArrowDown", 40); await sleep(80); }
    }
    return settledOptions(f, wait || 450, f.options.length > 0 && !f.searchable);
  }

  // Escape doesn't close every kind of dropdown (Greenhouse ignores it); clicking the control again does.
  async function closeMenu(f) {
    const el = f.els[0];
    for (let i = 0; i < 3 && isOpen(f); i++) {
      if (i === 0) key(el, "Escape", 27);
      else realClick(f.btnCombo ? el : (f.control || el));
      await sleep(70);
    }
    if (!f.btnCombo) el.blur();
  }

  // Open each custom dropdown once to learn its options, so answers can be matched to real choices.
  async function probeCombos(list) {
    for (const f of list) {
      if (!f.combo) continue;
      const opts = await openMenu(f, 600);
      f.options = optionList(opts);
      f.multi = /all that apply|select all|one or more/i.test(f.label) || !!(f.control && f.control.querySelector('[class*="multi"]')) ||
                f.els[0].getAttribute("aria-multiselectable") === "true" || /\[\]$/.test(f.els[0].id || "");
      // Search-as-you-type: nothing until you type. Remember that so we search instead of guessing.
      f.searchable = !f.btnCombo && !f.options.length;
      await closeMenu(f);
    }
  }

  function comboValue(f) {
    if (f.btnCombo) { const t = clean(f.els[0].textContent); return /^(select|choose|--)/i.test(t) ? "" : t; }
    const c = f.control || f.els[0].parentElement;
    const many = [...c.querySelectorAll('[class*="multi-value__label"], [class*="multiValue"] [class*="abel"]')].map((n) => clean(n.textContent));
    if (many.length) return many.join(" | ");
    const one = c.querySelector('[class*="single-value"], [class*="singleValue"]');
    if (one) return clean(one.textContent);
    // A plain lookup box (role=combobox) keeps the chosen place as its own text.
    return c.closest('[class*="select__control"]') || f.els[0].closest('[class*="select__control"]') ? "" : clean(f.els[0].value);
  }

  // Matching an answer to search results: "Boston, Massachusetts" should pick "Boston, MA, USA"
  // but never "Boston, Lincolnshire, UK".
  const STATES = { alabama: "al", alaska: "ak", arizona: "az", arkansas: "ar", california: "ca", colorado: "co", connecticut: "ct", delaware: "de",
    "district of columbia": "dc", florida: "fl", georgia: "ga", hawaii: "hi", idaho: "id", illinois: "il", indiana: "in", iowa: "ia", kansas: "ks",
    kentucky: "ky", louisiana: "la", maine: "me", maryland: "md", massachusetts: "ma", michigan: "mi", minnesota: "mn", mississippi: "ms",
    missouri: "mo", montana: "mt", nebraska: "ne", nevada: "nv", "new hampshire": "nh", "new jersey": "nj", "new mexico": "nm", "new york": "ny",
    "north carolina": "nc", "north dakota": "nd", ohio: "oh", oklahoma: "ok", oregon: "or", pennsylvania: "pa", "rhode island": "ri",
    "south carolina": "sc", "south dakota": "sd", tennessee: "tn", texas: "tx", utah: "ut", vermont: "vt", virginia: "va", washington: "wa",
    "west virginia": "wv", wisconsin: "wi", wyoming: "wy" };
  const STOP = new Set(["the", "of", "and", "at", "in", "a", "an"]);
  function canon(s) {
    let t = " " + clean(s).toLowerCase().replace(/[^a-z0-9]+/g, " ") + " ";
    t = t.replace(/ united states of america | united states | usa | u s a | u s /g, " us ");
    for (const [name, ab] of Object.entries(STATES)) t = t.split(" " + name + " ").join(" " + ab + " ");
    return t.trim().split(" ").filter((w) => w && !STOP.has(w));
  }
  function pickOption(opts, want) {
    const exact = opts.find((o) => same(o.textContent, want));
    if (exact) return exact;
    const w = canon(want);
    if (!w.length) return null;
    const scored = opts.map((o) => { const t = new Set(canon(o.textContent)); return [o, w.filter((x) => t.has(x)).length / w.length, t.has(w[0])]; })
      .filter(([, s, first]) => s > 0 && first);
    if (!scored.length) return null;
    const best = Math.max(...scored.map((x) => x[1]));
    const top = scored.filter((x) => x[1] === best);
    // Every word of your answer is in the option: take the closest ("United States +1", not
    // "United States Minor Outlying Islands +1"); ties go to the first (most relevant) result.
    if (best === 1) return top.map(([o]) => [o, canon(o.textContent).length]).sort((x, y) => x[1] - y[1])[0][0];
    return top.length === 1 && best >= 0.5 ? top[0][0] : null;
  }
  function searchTerms(value) {
    const v = clean(value), words = v.split(" ");
    return [...new Set([v, v.split(",")[0].trim(), words.slice(0, 2).join(" "), words[0].length >= 4 ? words[0] : ""].filter(Boolean))];
  }

  async function setCombo(f, value) {
    const el = f.els[0];
    const wanted = f.multi ? value.split("|").map(clean).filter(Boolean) : [clean(value)];
    let picked = 0;
    for (const w of wanted) {
      let pick = null;
      let opts = await openMenu(f, f.options.length ? 300 : 500);
      if (opts.length) pick = pickOption(opts, w);
      if (!pick && opts.length && !f.searchable) {
        const r = await send({ type: "match", value: w, options: optionList(opts) });
        if (r.option) pick = opts.find((o) => same(o.textContent, r.option));
      }
      // Search-as-you-type dropdowns (schools, locations) only list options after typing.
      if (!pick && !f.btnCombo) {
        for (const term of searchTerms(w)) {
          setNative(el, term, true);
          await sleep(250);
          opts = await settledOptions(f, 3000);
          if (!opts.length) continue;
          pick = pickOption(opts, w);
          if (!pick) {
            const r = await send({ type: "match", value: w, options: optionList(opts) });
            if (r.option) pick = opts.find((o) => same(o.textContent, r.option));
          }
          if (pick) break;
          f.lastResults = optionList(opts);
        }
      }
      if (pick) { realClick(pick); picked++; await sleep(90); }
      else if (!f.btnCombo) { setNative(el, "", true); }
      await closeMenu(f);
    }
    await sleep(80);
    // Only claim success if the dropdown now really shows a selection.
    return picked > 0 && comboValue(f) !== "";
  }

  async function setButtons(f, value) {
    const wanted = f.multi ? value.split("|").map(clean).filter(Boolean) : [clean(value)];
    let ok = 0;
    for (const w of wanted) {
      const i = f.options.findIndex((o) => same(o, w));
      if (i < 0) continue;
      if (buttonStates(f)[i]) { ok++; continue; }
      realClick(f.els[i]);
      f.els[i].blur();
      await sleep(180);
      if (buttonStates(f)[i]) { ok++; continue; }
      // One more try for buttons that react to the click on an inner element.
      const inner = f.els[i].querySelector("span, div") || f.els[i];
      realClick(inner);
      await sleep(250);
      if (buttonStates(f)[i]) ok++;
    }
    return ok > 0;
  }

  async function setValue(f, value) {
    const el = f.els[0];
    if (f.buttons) return setButtons(f, value);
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
      return f.els[i].checked;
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
    const MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
    const mi = MONTHS.indexOf(clean(value).toLowerCase());
    if (mi >= 0 && (/\bmm\b/i.test(f.placeholder || "") || el.maxLength === 2 || el.type === "number")) value = String(mi + 1).padStart(2, "0");
    if (f.type === "date" && /^\d{4}-\d{2}$/.test(value)) value += "-01";
    if (f.type === "month" && /^\d{4}-\d{2}-\d{2}$/.test(value)) value = value.slice(0, 7);
    setNative(el, value);
    return el.value !== "";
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
    if (f.buttons) { const s = buttonStates(f); return f.options.filter((_, i) => s[i]).join(" | "); }
    if (f.combo) return comboValue(f);
    if (f.type === "select") return el.selectedIndex >= 0 && el.value !== "" ? clean(el.options[el.selectedIndex].textContent) : "";
    if (f.type === "radio") { const i = f.els.findIndex((e) => e.checked); return i < 0 ? "" : f.options[i]; }
    if (f.type === "checkbox") return f.options.length ? f.options.filter((_, i) => f.els[i].checked).join(" | ") : (el.checked ? "Yes" : "");
    if (f.type === "file") return el.files && el.files.length ? el.files[0].name : "";
    return el.value || "";
  }

  const mark = (f, color, title) => {
    const targets = f.markEl ? [f.markEl] : f.els.map((e) => (e.type === "radio" || e.type === "checkbox") ? (e.closest("label") || e.parentElement || e) : e);
    for (const t of targets) {
      t.style.outline = "2px solid " + color; t.style.outlineOffset = "2px";
      if (title) t.title = title;
    }
  };
  const GREEN = "#4dc76b", YELLOW = "#ffd166", ORANGE = "#ffb86b";

  // ---------- Panel ----------

  const host = document.createElement("div");
  host.id = "orbit-autofill-root";
  host.style.cssText = "all:initial;position:fixed;right:18px;bottom:18px;z-index:2147483647;";
  const root = host.attachShadow({ mode: "closed" });
  const LOGO = `<svg class="dot" viewBox="0 0 24 24" aria-hidden="true"><rect width="24" height="24" rx="5.4" fill="#121214"/><g transform="rotate(-25 12 12)" fill="#fff"><circle cx="12" cy="12" r="4.6"/><ellipse cx="12" cy="12" rx="9.4" ry="2.2" fill="none" stroke="#b3f273" stroke-width="1.3"/><circle cx="15.5" cy="5" r="1.2" fill="#b3f273"/></g></svg>`;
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
      .status { color:#ffffffa6; margin:10px 0 4px; line-height:1.45; white-space:pre-line; } .err { color:#ffbd52; }
      .q { margin-top:10px; background:#ffffff0f; border-radius:14px; padding:10px; }
      .q label { display:block; color:#fff; font-weight:600; margin-bottom:6px; line-height:1.35; }
      .q .req { color:#ffb86b; font-weight:700; margin-left:4px; }
      .q .hint { color:#ffffff80; font-size:11px; margin-top:5px; }
      .q input, .q select, .q textarea { width:100%; background:#ffffff1c; color:#fff; border:0; border-radius:10px;
                    padding:7px 8px; font-size:13px; } .q select option { color:#000; }
      .chips { display:flex; flex-wrap:wrap; gap:6px; }
      .chips button { border:1px solid #ffffff2a; background:#ffffff12; color:#fff; border-radius:999px; padding:6px 11px; font-size:12px; cursor:pointer; }
      .chips button.on { background:#b3f273; color:#0f140d; border-color:#b3f273; font-weight:700; }
      .learned { margin-top:10px; background:#b3f2731a; border:1px solid #b3f27355; border-radius:12px; padding:8px 10px; color:#dff7c4; font-size:12px;
                 display:flex; gap:8px; align-items:center; } .learned span { flex:1; } .learned a { color:#b3f273; cursor:pointer; font-weight:700; }
      .row { display:flex; gap:8px; margin-top:10px; } .legend { color:#ffffff80; font-size:11px; margin-top:10px; line-height:1.5; }
      b.g { color:#8ee05a; } b.y { color:#ffd166; } b.o { color:#ffb86b; }
      .ask { width:300px; background:#121214; color:#fff; border:1px solid #ffffff1f; border-radius:22px; padding:14px;
             box-shadow:0 12px 36px #00000080; font-size:13px; animation: rise .28s cubic-bezier(.2,.9,.3,1.2); }
      .ask .t { font-weight:700; font-size:14px; } .ask .s { color:#ffffffa6; margin:4px 0 12px; line-height:1.4; }
      .ask .row { margin-top:8px; } .ask a { color:#ffffff80; font-size:11px; cursor:pointer; display:block; text-align:center; margin-top:10px; }
      @keyframes rise { from { transform: translateY(14px) scale(.96); opacity:0; } to { transform:none; opacity:1; } }
    </style>
    <div class="ask" id="ask" hidden>
      <div class="head">${LOGO}<span class="t">Autofill this application?</span><div class="x" id="askClose">✕</div></div>
      <div class="s" id="askSub">Orbit has your profile ready. You review everything before sending.</div>
      <button class="main" id="askGo">Autofill</button>
      <div class="row"><button class="ghost" id="askLater">Not now</button></div>
      <a id="askQuiet">Don't ask on this site</a>
    </div>
    <div class="pill" id="pill">${LOGO}Orbit autofill</div>
    <div class="card" id="card" hidden>
      <div class="head">${LOGO}<span>Orbit</span><div class="x" id="close">✕</div></div>
      <button class="main" id="go">Autofill this page</button>
      <div class="status" id="status"></div>
      <div id="asks"></div>
      <div class="learned" id="learned" hidden><span id="learnedText"></span><a id="undo">Undo</a></div>
      <div class="row" id="actions" hidden>
        <button class="ghost" id="save">Remember my answers</button>
        <button class="ghost" id="applied">Mark as applied</button>
      </div>
      <div class="row"><button class="ghost" id="report">Report a miss</button></div>
      <div class="legend" id="legend" hidden><b class="g">Green</b> filled · <b class="y">yellow</b> AI draft, read before sending ·
        <b class="o">orange</b> needs you. Anything you fill in yourself, Orbit remembers. It never clicks Submit.</div>
    </div>`;
  const $ = (id) => root.getElementById(id);
  const status = (t, err) => { $("status").textContent = t; $("status").className = "status" + (err ? " err" : ""); };

  function show(open) {
    if (!host.isConnected) document.documentElement.appendChild(host);
    $("card").hidden = !open; $("pill").hidden = open; $("ask").hidden = true;
  }
  function showAsk() {
    if (!host.isConnected) document.documentElement.appendChild(host);
    $("ask").hidden = false; $("card").hidden = true; $("pill").hidden = true;
  }
  $("pill").onclick = () => show(true);
  $("close").onclick = () => show(false);
  $("askClose").onclick = $("askLater").onclick = () => show(false);
  $("askGo").onclick = () => { show(true); autofill(); };
  $("askQuiet").onclick = async () => {
    await send({ type: "quiet", site: location.hostname, on: true });
    show(false);
  };

  const jobInfo = () => {
    const site = document.querySelector('meta[property="og:site_name"]');
    return {
      url: location.href.split("#")[0],
      title: document.title.slice(0, 200),
      company: (site && site.content) || location.hostname.replace(/^(www|jobs|careers|boards|apply)\./, "").split(".")[0],
      text: (document.body.innerText || "").slice(0, 6000),
    };
  };

  // ---------- Filling ----------

  // A custom dropdown with known options is a choice question: one answer, or several for "all that apply".
  const kind = (f) => (f.combo && f.options.length ? (f.multi ? "checkbox" : "select") : f.type);
  let busy = false;
  const outcome = new WeakMap(); // first element of a field -> what Orbit did with it
  const noteOutcome = (f, what, source) => outcome.set(f.els[0], { what, source: source || "" });
  const stats = { total: 0, filled: 0, drafts: 0, asked: 0, learned: 0, reports: 0 };
  const sendStats = () => { const j = jobInfo(); return send({ type: "stats", url: j.url, company: j.company, title: j.title, ...stats }); };

  async function fillRound(list) {
    await probeCombos(list);
    const ids = new Map(list.map((f, i) => ["f" + i, f]));
    const payload = [...ids].map(([id, f]) => ({ id, label: f.label, type: kind(f), options: f.options, required: f.required, maxLength: f.maxLength,
      placeholder: f.placeholder || undefined, section: f.section, index: f.index }));
    const res = { filled: 0, drafts: 0, asks: [], note: "", done: [] };
    if (!payload.length) return res;
    const job = jobInfo();
    // Step 1: everything Orbit knows from your profile and saved answers, filled right away.
    const r = await send({ type: "fill", fields: payload, job, stage: "rules" });
    if (r.error || !r.answers) { res.error = r.error || "Orbit didn't answer."; return res; }
    const pending = new Set(r.answers.filter((a) => a.action === "pending").map((a) => a.id));
    await applyAnswers(r.answers.filter((a) => a.action !== "pending"), ids, res);
    // Step 2: the rest goes to the AI (short questions and written answers in parallel).
    if (pending.size) {
      status(`Filled ${res.filled} · writing ${pending.size} answer${pending.size > 1 ? "s" : ""} with AI…`);
      const r2 = await send({ type: "fill", fields: payload.filter((p) => pending.has(p.id)), job, stage: "ai" });
      if (r2.error || !r2.answers) { res.note = r2.error || "The AI didn't answer."; for (const id of pending) { const f = ids.get(id); res.asks.push([{ id, action: "ask", ask: f.label }, f]); mark(f, ORANGE, "Orbit needs your answer"); } }
      else await applyAnswers(r2.answers, ids, res);
    }
    return res;
  }

  async function applyAnswers(answers, ids, res) {
    for (const a of answers) {
      const f = ids.get(a.id); if (!f) continue;
      if (a.action === "file") { if (await attachResume(f)) { res.filled++; mark(f, GREEN); noteOutcome(f, "filled", "resume"); } continue; }
      if (a.action === "ask") { res.asks.push([a, f]); mark(f, ORANGE, "Orbit needs your answer"); noteOutcome(f, "asked", a.note ? "no-ai" : "ai"); if (a.note) res.note = a.note; continue; }
      if (a.action !== "fill") { noteOutcome(f, "skipped", a.source); continue; }
      const now = currentValue(f);
      if (now && !same(now, a.value) && f.type !== "select") continue; // don't overwrite what you chose
      if (now && same(now, a.value)) { res.filled++; mark(f, GREEN); noteOutcome(f, "filled", a.source); continue; }
      let ok = await setValue(f, a.value);
      if (!ok) { await sleep(300); ok = await setValue(f, a.value); } // one retry: some forms ignore the first event
      if (ok) {
        res.filled++; res.done.push([a, f]); noteOutcome(f, a.draft ? "draft" : "filled", a.source);
        if (a.draft) { res.drafts++; mark(f, YELLOW, "AI draft from Orbit: review before submitting"); } else mark(f, GREEN);
      } else {
        res.asks.push([{ ...a, ask: f.label, guess: a.value }, f]);
        noteOutcome(f, "couldnt-set", a.source);
        mark(f, ORANGE, "Orbit couldn't set this: pick it here or on the form");
      }
    }
  }

  // Tell Orbit which application is open (and whether it's been filled), so the widget can offer to fill it.
  let pageState = "ready";
  const reportPage = (state) => {
    if (state) pageState = state;
    const j = jobInfo();
    return send({ type: "page", state: pageState, url: j.url, company: j.company, title: j.title, fields: fields.size });
  };

  async function autofill() {
    if (busy) return;
    busy = true;
    $("go").disabled = true; $("asks").innerHTML = ""; $("learned").hidden = true;
    status("Reading the form…");
    try {
      collect();
      const first = [...fields.values()];
      if (!first.length) { status("No form fields found on this page.", true); return; }
      status(`Filling ${first.length} fields… (AI answers can take a few seconds)`);
      const total = await fillRound(first);
      if (total.error) { status(total.error, true); return; }

      // Answers can reveal follow-up questions ("If yes, which visa?"). Fill those too, twice at most.
      for (let pass = 0; pass < 2; pass++) {
        await sleep(600);
        const known = new Set([...first, ...total.asks.map((x) => x[1])].flatMap((f) => f.els));
        collect();
        const fresh = [...fields.values()].filter((f) => !f.els.some((e) => known.has(e)) && !currentValue(f));
        if (!fresh.length) break;
        status(`Filling ${fresh.length} follow-up question${fresh.length > 1 ? "s" : ""}…`);
        first.push(...fresh);
        const more = await fillRound(fresh);
        if (more.error) break;
        total.filled += more.filled; total.drafts += more.drafts; total.asks.push(...more.asks); total.done.push(...more.done);
        if (more.note) total.note = more.note;
      }

      // Check everything Orbit filled is still there (some forms reset fields when others change).
      await sleep(400);
      for (const [a, f] of total.done) {
        if (currentValue(f)) continue;
        if (await setValue(f, a.value) && currentValue(f)) continue;
        total.filled--;
        noteOutcome(f, "didnt-stick", a.source);
        total.asks.push([{ ...a, ask: f.label, guess: a.value }, f]);
        mark(f, ORANGE, "This didn't stick: pick it here or on the form");
      }

      status(`Filled ${total.filled}` + (total.drafts ? ` · ${total.drafts} AI draft${total.drafts > 1 ? "s" : ""} to review` : "") +
             (total.asks.length ? ` · ${total.asks.length} need you` : "") + (total.note ? `\n${total.note}` : ""));
      $("actions").hidden = false; $("legend").hidden = false;
      renderAsks(total.asks);
      Object.assign(stats, { total: first.filter((f) => f.type !== "file" || outcome.has(f.els[0])).length, filled: total.filled, drafts: total.drafts, asked: total.asks.length });
      sendStats();
    } finally {
      reportPage("filled");
      snapshot();
      learning = true;
      busy = false;
      $("go").disabled = false;
    }
  }

  // ---------- "Needs you" ----------

  function renderAsks(asks) {
    const box = $("asks"); box.innerHTML = "";
    if (!asks.length) return;
    // Required questions first, then in the order they appear on the form.
    asks.sort((x, y) => (y[1].required ? 1 : 0) - (x[1].required ? 1 : 0));
    const inputs = [];
    for (const [a, f] of asks) {
      const q = document.createElement("div"); q.className = "q";
      const lab = document.createElement("label"); lab.textContent = a.ask || f.label;
      if (f.required) { const r = document.createElement("span"); r.className = "req"; r.textContent = "Required"; lab.appendChild(r); }
      q.appendChild(lab);
      const options = f.options.length ? f.options : (f.lastResults || []);
      const guess = a.guess || a.value || "";
      let inp;
      if (options.length && options.length <= 6 && !f.multi) {
        // Few choices: tap one (it fills the form right away).
        inp = document.createElement("div"); inp.className = "chips"; inp.value = "";
        for (const o of options) {
          const b = document.createElement("button"); b.textContent = o;
          if (guess && same(guess, o)) { b.classList.add("on"); inp.value = o; }
          b.onclick = async () => {
            inp.querySelectorAll("button").forEach((x) => x.classList.remove("on")); b.classList.add("on"); inp.value = o;
            await fillOne(f, o, q);
          };
          inp.appendChild(b);
        }
      } else if (options.length && f.type !== "checkbox" && !f.multi) {
        inp = document.createElement("select");
        inp.appendChild(new Option("Choose…", ""));
        options.forEach((o) => inp.appendChild(new Option(o, o, false, !!guess && same(guess, o))));
        inp.onchange = () => inp.value && fillOne(f, inp.value, q);
      } else if (f.type === "textarea") { inp = document.createElement("textarea"); inp.rows = 3; inp.value = guess; }
      else {
        inp = document.createElement("input"); inp.value = guess;
        if (options.length) { inp.placeholder = "Pick any, separated by |"; inp.title = options.join(" | "); }
      }
      q.appendChild(inp);
      if (options.length > 6 && f.type !== "checkbox") { const h = document.createElement("div"); h.className = "hint"; h.textContent = `${options.length} choices from the form`; q.appendChild(h); }
      box.appendChild(q); inputs.push([inp, f, q]);
    }
    const btn = document.createElement("button");
    btn.className = "main"; btn.style.marginTop = "12px"; btn.textContent = "Fill these and remember them";
    btn.onclick = async () => {
      for (const [inp, f, q] of inputs) {
        const v = (inp.value || "").trim();
        if (v && q.isConnected) await fillOne(f, v, q);
      }
      if (!box.querySelector(".q")) btn.remove();
    };
    box.appendChild(btn);
  }

  async function fillOne(f, v, q) {
    if (!(await setValue(f, v))) { status(`Couldn't set "${f.label.slice(0, 60)}". Pick it on the form; Orbit will still remember it.`, true); return; }
    mark(f, GREEN);
    baseline.set(bkey(f), currentValue(f));
    const r = await send({ type: "save", items: [{ question: f.label, answer: currentValue(f) || v, type: kind(f), section: f.section, corrected: true }] });
    if (!r.error) showLearned(r.learned || []);
    q.remove();
    const left = $("asks").querySelectorAll(".q").length;
    status(left ? `${left} still need you.` : "All done. Read it over, then submit when you're ready.");
    if (!left) $("asks").innerHTML = "";
  }

  // ---------- Learning from what you fill in yourself ----------
  // After Orbit fills a page, anything you then type, pick or click is remembered: answers Orbit
  // didn't know, and corrections to ones it got wrong. Your own edits are real (trusted) browser
  // events; Orbit's fills aren't, so it never "learns" from itself.

  let learning = false, learnTimer = null, lastLearned = [];
  // Keyed by question, not element: many forms rebuild their buttons on every click.
  const baseline = new Map();
  const bkey = (f) => [f.label, f.section || "", f.index || 0, f.type].join("|");
  function snapshot() { for (const f of fields.values()) baseline.set(bkey(f), currentValue(f)); }

  function onUserEdit(e) {
    if (!e.isTrusted || !learning || busy || e.target === host) return;
    clearTimeout(learnTimer);
    learnTimer = setTimeout(learnSweep, 1500);
  }
  ["change", "click", "focusout"].forEach((t) => document.addEventListener(t, onUserEdit, true));

  async function learnSweep() {
    if (busy) return;
    const ae = document.activeElement;
    if (ae && ae.matches && ae.matches("input:not([type=radio]):not([type=checkbox]), textarea") && !ours(ae)) {
      learnTimer = setTimeout(learnSweep, 1500); // still typing
      return;
    }
    collect();
    const items = [];
    for (const f of fields.values()) {
      if (f.type === "file" || !f.label) continue;
      const v = currentValue(f), before = baseline.get(bkey(f));
      baseline.set(bkey(f), v);
      if (!v || v === before || v.length > 5000) continue;
      items.push({ question: f.label, answer: v, type: kind(f), section: f.section, corrected: true });
      mark(f, GREEN, "You filled this; Orbit will remember it");
    }
    if (!items.length) return;
    const r = await send({ type: "save", items });
    if (!r.error) showLearned(r.learned || []);
  }

  function showLearned(learned) {
    if (!learned.length) return;
    stats.learned += learned.length;
    if (stats.total) sendStats();
    lastLearned = learned;
    const profile = learned.filter((l) => l.kind === "profile").length;
    const answers = learned.length - profile;
    const parts = [];
    if (answers) parts.push(`Learned ${answers} answer${answers > 1 ? "s" : ""}`);
    if (profile) parts.push(`updated ${profile} profile field${profile > 1 ? "s" : ""}`);
    $("learnedText").textContent = parts.join(", ") + (learned.length === 1 ? `: “${learned[0].question.slice(0, 60)}”` : "");
    $("learned").hidden = false;
  }
  $("undo").onclick = async () => {
    if (!lastLearned.length) return;
    const r = await send({ type: "forget", items: lastLearned });
    lastLearned = [];
    $("learned").hidden = true;
    status(r.error || "Undone. Orbit forgot those.", !!r.error);
  };

  // Remember everything on the page (the button, and quietly when you submit).
  async function rememberPage(quiet) {
    collect();
    const items = [...fields.values()].filter((f) => f.type !== "file")
      .map((f) => ({ question: f.label, answer: currentValue(f), type: kind(f), section: f.section })).filter((i) => i.question && i.answer && i.answer.length <= 5000);
    if (!items.length) return;
    const r = await send({ type: "save", items });
    if (!quiet) status(r.error ? r.error : `Saved ${r.saved} new answer${r.saved === 1 ? "" : "s"} for next time.`, !!r.error);
  }

  // ---------- Report a miss ----------
  // Saves the form's layout (questions, field types, choices, page structure) to a file in Orbit,
  // with your answers stripped, so a field Orbit missed can be fixed.

  const KEEP_ATTR = /^(id|name|class|role|type|for|tabindex|placeholder|title|href|aria-.*|data-(automation-id|qa|testid|test|ui|field|question|input).*)$/i;
  const STATE_ATTR = /^(aria-(pressed|checked|selected)|data-(state|selected|active|checked))$/i;
  function scrub(node, max) {
    const c = node.cloneNode(true);
    c.querySelectorAll("script, style, svg, noscript, iframe, img, video, canvas, #orbit-autofill-root").forEach((n) => n.remove());
    c.querySelectorAll("textarea").forEach((n) => (n.textContent = ""));
    c.querySelectorAll('[class*="single-value" i], [class*="singleValue"], [class*="multi-value" i], [class*="multiValue"], [contenteditable], [class*="selected-value" i]').forEach((n) => (n.textContent = "•"));
    for (const n of [c, ...c.querySelectorAll("*")]) {
      for (const a of [...n.attributes]) {
        if (a.name === "value" || a.name === "checked" || a.name === "selected") n.removeAttribute(a.name);
        else if (STATE_ATTR.test(a.name)) n.setAttribute(a.name, "?");
        else if (!KEEP_ATTR.test(a.name)) n.removeAttribute(a.name);
        else if (a.name === "class") n.setAttribute("class", a.value.replace(/\S*(selected|active|checked|pressed|chosen)\S*/gi, "[state]"));
        else if (a.name === "href") n.setAttribute("href", a.value.split(/[?#]/)[0]);
      }
    }
    // Text you typed into lookup boxes shows up as text nodes on some sites; values are gone, labels stay.
    return c.outerHTML.replace(/\s{2,}/g, " ").slice(0, max);
  }
  const cssPath = (el) => {
    const parts = [];
    for (let n = el; n && n.nodeType === 1 && parts.length < 8; n = n.parentElement) {
      let p = n.tagName.toLowerCase();
      if (n.id) { p += "#" + n.id; parts.unshift(p); break; }
      const cls = typeof n.className === "string" ? n.className.trim().split(/\s+/).filter((c) => !/^\[|orbit|selected|active|checked|pressed|chosen/i.test(c)).slice(0, 2).join(".") : "";
      if (cls) p += "." + cls;
      const sibs = n.parentElement ? [...n.parentElement.children].filter((c) => c.tagName === n.tagName) : [];
      if (sibs.length > 1) p += `:nth-of-type(${sibs.indexOf(n) + 1})`;
      parts.unshift(p);
    }
    return parts.join(" > ");
  };

  let picking = false;
  function pickMiss() {
    if (picking) return;
    picking = true;
    status("Click the question Orbit missed or got wrong. Esc reports the whole form instead.");
    let hover = null, oldOutline = "";
    const unhover = () => { if (hover) hover.style.outline = oldOutline; hover = null; };
    const over = (e) => {
      if (ours(e.target)) return;
      unhover(); hover = e.target; oldOutline = hover.style.outline; hover.style.outline = "2px dashed #b3f273";
    };
    const done = (target) => {
      picking = false; unhover();
      document.removeEventListener("mouseover", over, true);
      document.removeEventListener("click", click, true);
      document.removeEventListener("keydown", esc, true);
      sendReport(target);
    };
    const click = (e) => {
      if (e.target === host) return; // clicks inside the Orbit panel
      e.preventDefault(); e.stopPropagation();
      done(e.target);
    };
    const esc = (e) => { if (e.key === "Escape") { e.preventDefault(); done(null); } };
    document.addEventListener("mouseover", over, true);
    document.addEventListener("click", click, true);
    document.addEventListener("keydown", esc, true);
  }

  async function sendReport(target) {
    status("Saving a miss report…");
    collect();
    const list = [...fields.values()].map((f) => {
      const o = outcome.get(f.els[0]) || { what: "not-tried", source: "" };
      return { label: f.label, sentAs: kind(f), type: f.type, options: f.options.slice(0, 40), optionCount: f.options.length,
        section: f.section, index: f.index, required: !!f.required, customDropdown: !!f.combo, buttonGroup: !!f.buttons,
        buttonDropdown: !!f.btnCombo, searchable: !!f.searchable, orbit: o.what, source: o.source, hasValue: !!currentValue(f),
        element: cssPath(f.els[0]) };
    });
    let picked = null;
    if (target) {
      // The clicked element, plus enough of the surrounding block to see how the question is built.
      let block = target;
      for (let i = 0; i < 4 && block.parentElement && block.parentElement !== document.body; i++) {
        block = block.parentElement;
        if (block.textContent.trim().length > 40 && block.querySelector("input, select, textarea, button, [role]")) break;
      }
      const hit = [...fields.values()].find((g) => g.els.some((e) => block.contains(e) || e.contains(target)) || (g.container && g.container.contains(target)));
      picked = { element: cssPath(target), block: cssPath(block), html: scrub(block, 30000), matchesField: hit ? hit.label : null };
    }
    const form = (target && target.closest("form")) || document.querySelector("form") || document.querySelector("main") || document.body;
    const r = await send({ type: "report", url: location.origin + location.pathname, title: document.title.slice(0, 200), company: jobInfo().company,
      extension: chrome.runtime.getManifest ? chrome.runtime.getManifest().version : "", viewport: [innerWidth, innerHeight],
      fields: list, picked, formHtml: scrub(form, 250000) });
    if (r.error) return status(r.error, true);
    stats.reports++;
    if (stats.total) sendStats();
    status(`Saved “${r.file}”. Find it in Orbit → Jobs → Applied → Miss reports. It has the form's layout, not your answers.`);
  }

  $("report").onclick = pickMiss;
  $("go").onclick = autofill;
  $("save").onclick = () => rememberPage(false);
  $("applied").onclick = async () => { const r = await send({ type: "applied", job: jobInfo() }); status(r.error || "Added to your applications in Orbit.", !!r.error); };
  // When you submit, quietly remember your answers and log the application.
  document.addEventListener("submit", () => { rememberPage(true); send({ type: "applied", job: jobInfo() }); }, true);

  // The Orbit widget's "Autofill" button arrives here (relayed by the extension's background).
  chrome.runtime.onMessage.addListener((m, sender) => {
    if (sender.id !== chrome.runtime.id || !m || m.type !== "orbit-autofill") return;
    show(true);
    autofill();
  });

  window.__orbit = { show, collect, autofill, _fields: () => fields, _learnSweep: learnSweep,
    // Debugging: read every dropdown's choices without choosing anything.
    _probe: async () => { collect(); const l = [...fields.values()]; const t = Date.now(); await probeCombos(l);
      return { ms: Date.now() - t, combos: l.filter((f) => f.combo).map((f) => [f.label.slice(0, 50), f.options.length, f.options.slice(0, 4).join(" / "), f.multi ? "multi" : ""]) }; } };
  // Appear on its own only where there's a real form; the toolbar button forces it anywhere.
  const hasForm = collect().size >= 3;
  if (window.__orbitForce) {
    if (hasForm || window.top === window) show(true);
  } else if (hasForm) {
    show(false);
    // On an application form: ask whether to fill it (unless you silenced this site), and let the widget know.
    reportPage("ready").then((r) => { if (r && r.ask && !busy && pageState === "ready" && $("card").hidden) showAsk(); });
    addEventListener("pagehide", () => reportPage("gone"));
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") reportPage(); });
  }
})();
