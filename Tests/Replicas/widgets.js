// react-select dropdowns like the ones Greenhouse and others use (static, async search, multi).
// flavor "greenhouse" copies the current Greenhouse board's quirks: the menu opens only on a full
// click (a bare mousedown does nothing), Escape and blur don't close it (clicking the control again
// does), the dropdown sits in a "select-shell …-container", and a hidden required input sits beside it.
import React from "https://esm.sh/react@18.3.1";
import { createRoot } from "https://esm.sh/react-dom@18.3.1/client";
import Select from "https://esm.sh/react-select@5.8.0?deps=react@18.3.1,react-dom@18.3.1";
import AsyncSelect from "https://esm.sh/react-select@5.8.0/async?deps=react@18.3.1,react-dom@18.3.1";

const h = React.createElement;
const opts = (xs) => xs.map((x) => ({ value: x, label: x }));

function GreenhouseSelect(props) {
  const [open, setOpen] = React.useState(false);
  const Comp = props.loadOptions ? AsyncSelect : Select;
  return h("div", {
    className: "select-shell remix-css-b62m3t-container",
    onClick: (e) => { if (!e.target.closest('[class*="select__menu"]')) setOpen((o) => !o); },
  }, h(Comp, {
    ...props, menuIsOpen: open, required: true,
    onMenuOpen: () => {}, onMenuClose: () => {},          // ignore mousedown / Escape / blur
    onChange: (v, meta) => { props.onChange(v, meta); if (!props.isMulti) setOpen(false); },
    onInputChange: (v, meta) => { if (meta.action === "input-change" && v) setOpen(true); return v; },
  }));
}

export function mountSelect(host, { id, options, async, multi, flavor }) {
  const onChange = (v) => { window.picked[id] = multi ? (v || []).map((x) => x.value).join(" | ") : (v ? v.value : ""); };
  const props = { inputId: id, classNamePrefix: "select", isMulti: !!multi, placeholder: "Select...", onChange,
                  "aria-labelledby": id + "-label" };
  if (async) {
    props.loadOptions = (q) => new Promise((res) => setTimeout(() => fetch(`/${async}?q=` + encodeURIComponent(q)).then((r) => r.json()).then((xs) => res(opts(xs))), 600));
    props.placeholder = "Start typing...";
  } else {
    props.options = opts(options);
  }
  const el = flavor === "greenhouse" ? h(GreenhouseSelect, props) : h(props.loadOptions ? AsyncSelect : Select, props);
  createRoot(host).render(el);
  window.picked[id] = "";
}
