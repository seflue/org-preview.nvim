// Theme picker at the foot of the TOC sidebar. A theme is a preset: palette,
// shape (how callouts, code and headings are drawn) and fonts. Advanced
// settings override single values of the preset until reset. The page
// starts with the theme option's preset (data-org-preview-theme on <body>);
// a reader's choice lives in localStorage, so a reload (scheme switch)
// keeps it.
(() => {
  const serif = ", Georgia, serif", sans = ", system-ui, sans-serif", mono = ", ui-monospace, monospace";
  const text = {
    "Source Serif 4": '"Source Serif 4"' + serif,
    "Newsreader": '"Newsreader"' + serif,
    "Literata": '"Literata"' + serif,
    "Inter": '"Inter"' + sans,
    "IBM Plex Sans": '"IBM Plex Sans"' + sans,
    "Atkinson Hyperlegible Next": '"Atkinson Hyperlegible Next"' + sans,
    "Open Sans": '"Open Sans"' + sans,
    "System serif": 'Charter, "Bitstream Charter", "Noto Serif"' + serif,
    "System sans": 'system-ui, -apple-system, "Segoe UI", Roboto, "Noto Sans", sans-serif',
  };
  const code = {
    "JetBrains Mono": '"JetBrains Mono"' + mono,
    "Source Code Pro": '"Source Code Pro"' + mono,
    "IBM Plex Mono": '"IBM Plex Mono"' + mono,
    "Atkinson Hyperlegible Mono": '"Atkinson Hyperlegible Mono"' + mono,
    "System mono": 'ui-monospace, "Cascadia Code", Menlo, Consolas, "DejaVu Sans Mono", monospace',
  };
  const same = "Same as text";
  const ours = { shape: "default", head: same, pill: "Inter", code: "JetBrains Mono", leading: 1.6, weight: 600 };
  const presets = {
    "Flexoki serif": { ...ours, palette: "Flexoki", text: "Source Serif 4", size: 18 },
    "Flexoki sans": { ...ours, palette: "Flexoki", text: "Inter", size: 16 },
    "Modus serif": { ...ours, palette: "Modus", text: "Source Serif 4", size: 18 },
    "Modus sans": { ...ours, palette: "Modus", text: "Inter", size: 16 },
    // Docs themes: values from their built CSS.
    "VitePress": { palette: "VitePress", shape: "vitepress", text: "Inter", head: same, pill: same, code: "System mono", size: 16, leading: 1.75, weight: 600 },
    "Zensical": { palette: "Zensical", shape: "zensical", text: "Inter", head: same, pill: same, code: "JetBrains Mono", size: 15, leading: 1.8, weight: 700 },
    "Starlight": { palette: "Starlight", shape: "starlight", text: "System sans", head: same, pill: same, code: "System mono", size: 16, leading: 1.75, weight: 600 },
    "mdBook": { palette: "mdBook", shape: "mdbook", text: "Open Sans", head: same, pill: same, code: "Source Code Pro", size: 16, leading: 1.45, weight: 700 },
  };
  const palettes = ["Flexoki", "Modus", "VitePress", "Zensical", "Starlight", "mdBook"];
  const shapes = ["default", "vitepress", "zensical", "starlight", "mdbook"];
  const fonts = Object.keys(text);
  const advanced = [
    ["palette", "Palette", palettes],
    ["shape", "Shape", shapes],
    ["text", "Text", fonts],
    ["head", "Headings", [same, ...fonts]],
    ["pill", "TODO / tags", [same, ...fonts]],
    ["code", "Code", Object.keys(code)],
    ["size", "Size (px)", [14, 22, 0.5]],
    ["leading", "Line height", [1.3, 1.9, 0.05]],
    ["weight", "Heading weight", [400, 800, 50]],
  ];
  const root = document.documentElement;
  let state = {};
  try { state = JSON.parse(localStorage.getItem("org-preview-theme") || "{}"); } catch (e) {}
  // No preset in the state until the reader picks one: apply() stores the
  // state on every load, and a stored preset wins over the theme option.
  const preset = () => (presets[state.preset] ? state.preset : document.body.dataset.orgPreviewTheme);
  state.scheme = state.scheme || "System";
  state.adv = state.adv || {};
  const value = () => ({ ...presets[preset()], ...state.adv });

  function apply() {
    const v = value(), set = (k, x) => root.style.setProperty(k, x);
    const fam = (f) => (f === same ? "var(--font-text)" : text[f]);
    root.dataset.palette = v.palette.toLowerCase();
    if (v.shape === "default") delete root.dataset.shape; else root.dataset.shape = v.shape;
    if (state.scheme === "System") delete root.dataset.scheme; else root.dataset.scheme = state.scheme.toLowerCase();
    set("--font-text", text[v.text]);
    set("--font-head", fam(v.head));
    set("--font-pill", fam(v.pill));
    set("--font-ui", "var(--font-pill)");
    set("--font-code", code[v.code]);
    set("--base-size", (v.size / 16) * 100 + "%");
    set("--leading", v.leading);
    set("--head-weight", v.weight);
    try { localStorage.setItem("org-preview-theme", JSON.stringify(state)); } catch (e) {}
  }

  const el = (tag, props, ...kids) => {
    const n = Object.assign(document.createElement(tag), props);
    n.append(...kids);
    return n;
  };
  const select = (opts, current, onchange) => {
    const s = el("select", { onchange: () => onchange(s.value) });
    for (const o of opts) s.add(new Option(o, o));
    s.value = current;
    return s;
  };

  const box = el("details", { id: "org-preview-theme" }, el("summary", { textContent: "Theme" }));
  const main = el("div", { className: "rows" });
  main.append(
    el("label", { textContent: "Theme" }),
    select(Object.keys(presets), preset(), (p) => { state.preset = p; apply(); sync(); }),
    el("label", { textContent: "Light / dark" }),
    // Diagrams take their theme at load.
    select(["System", "Light", "Dark"], state.scheme, (s) => { state.scheme = s; apply(); location.reload(); }),
  );
  const adv = el("details", { className: "advanced" }, el("summary", { textContent: "Advanced" }));
  const rows = el("div", { className: "rows" });
  const syncs = [];
  for (const [key, label, opts] of advanced) {
    const mark = () => l.classList.toggle("changed", key in state.adv);
    const l = el("label", { textContent: label, title: "Changed from the theme" });
    if (typeof opts[0] === "number") {
      const out = el("output");
      const r = el("input", { type: "range", min: opts[0], max: opts[1], step: opts[2] });
      const show = () => (out.textContent = " " + (+value()[key]).toFixed(key === "leading" ? 2 : key === "size" ? 1 : 0));
      r.oninput = () => { state.adv[key] = +r.value; apply(); show(); mark(); };
      syncs.push(() => { r.value = value()[key]; show(); mark(); });
      rows.append(l, el("span", {}, r, out));
    } else {
      const s = select(opts, value()[key], (x) => { state.adv[key] = x; apply(); mark(); });
      syncs.push(() => { s.value = value()[key]; mark(); });
      rows.append(l, s);
    }
  }
  const reset = el("button", { type: "button", textContent: "Back to theme" });
  reset.onclick = () => { state.adv = {}; apply(); sync(); };
  rows.append(el("span"), reset);
  adv.append(rows);
  box.append(main, adv);
  function sync() { for (const f of syncs) f(); }
  sync();
  apply();
  // Outside <main>, so morphdom keeps it.
  document.body.append(box);
})();
