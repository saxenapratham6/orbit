// react-select dropdowns like the ones Greenhouse and others use (static, async search, multi).
import React from "https://esm.sh/react@18.3.1";
import { createRoot } from "https://esm.sh/react-dom@18.3.1/client";
import Select from "https://esm.sh/react-select@5.8.0?deps=react@18.3.1,react-dom@18.3.1";
import AsyncSelect from "https://esm.sh/react-select@5.8.0/async?deps=react@18.3.1,react-dom@18.3.1";

const opts = (xs) => xs.map((x) => ({ value: x, label: x }));
export function mountSelect(host, { id, options, async, multi }) {
  const onChange = (v) => { window.picked[id] = multi ? (v || []).map((x) => x.value).join(" | ") : (v ? v.value : ""); };
  const props = { inputId: id, classNamePrefix: "select", isMulti: !!multi, placeholder: "Select...", onChange };
  if (async) {
    const load = (q) => new Promise((res) => setTimeout(() => fetch(`/${async}?q=` + encodeURIComponent(q)).then((r) => r.json()).then((xs) => res(opts(xs))), 600));
    createRoot(host).render(React.createElement(AsyncSelect, { ...props, loadOptions: load, placeholder: "Start typing..." }));
  } else {
    createRoot(host).render(React.createElement(Select, { ...props, options: opts(options) }));
  }
  window.picked[id] = "";
}
