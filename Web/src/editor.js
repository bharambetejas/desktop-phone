import { EditorView, basicSetup } from "codemirror";
import { EditorState, Compartment } from "@codemirror/state";
import { keymap, runScopeHandlers } from "@codemirror/view";
import { indentWithTab, undo, redo, selectAll, insertNewlineAndIndent, deleteCharBackward, toggleComment } from "@codemirror/commands";
import { openSearchPanel, search } from "@codemirror/search";
import { indentUnit, StreamLanguage } from "@codemirror/language";
import { javascript } from "@codemirror/lang-javascript";
import { python } from "@codemirror/lang-python";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { json } from "@codemirror/lang-json";
import { markdown } from "@codemirror/lang-markdown";
import { cpp } from "@codemirror/lang-cpp";
import { rust } from "@codemirror/lang-rust";
import { java } from "@codemirror/lang-java";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { go } from "@codemirror/legacy-modes/mode/go";
import { yaml } from "@codemirror/legacy-modes/mode/yaml";
import { toml } from "@codemirror/legacy-modes/mode/toml";
import { ruby } from "@codemirror/legacy-modes/mode/ruby";
import { oneDark } from "@codemirror/theme-one-dark";
import { post } from "./shared.js";

const legacy = m => () => StreamLanguage.define(m);
const languages = {
  js: javascript, mjs: javascript, cjs: javascript, jsx: () => javascript({ jsx: true }),
  ts: () => javascript({ typescript: true }), tsx: () => javascript({ typescript: true, jsx: true }),
  py: python, html, htm: html, vue: html, svg: html, xml: html, css, scss: css, json, md: markdown,
  c: cpp, h: cpp, cc: cpp, cpp, hpp: cpp, m: cpp, rs: rust, java, kt: java,
  swift: legacy(swift), sh: legacy(shell), bash: legacy(shell), zsh: legacy(shell), go: legacy(go),
  yml: legacy(yaml), yaml: legacy(yaml), toml: legacy(toml), rb: legacy(ruby),
};
const lang = new Compartment(), theme = new Compartment(), wrap = new Compartment(), size = new Compartment();
let dark = true, fontSize = 14, wrapping = false, loading = false;
const sizeTheme = () => EditorView.theme({ "&": { fontSize: fontSize + "px", height: "100%" }, ".cm-scroller": { fontFamily: "ui-monospace, Menlo, monospace" } });

const extensions = ext => [
  basicSetup, search({ top: true }), keymap.of([indentWithTab]), indentUnit.of("  "),
  lang.of(languages[ext]?.() ?? []), theme.of(dark ? oneDark : []), wrap.of(wrapping ? EditorView.lineWrapping : []), size.of(sizeTheme()),
  EditorView.updateListener.of(u => {
    if (u.docChanged && !loading) post("changed");
    if (u.selectionSet || u.docChanged) {
      const h = u.state.selection.main.head, l = u.state.doc.lineAt(h);
      post("cursor", { line: l.number, column: h - l.from + 1 });
    }
  }),
];
const view = new EditorView({ parent: document.getElementById("editor"), state: EditorState.create({ extensions: extensions("") }) });

// While the find panel is open, typing belongs to its text field.
const field = () => { const a = document.activeElement; return a && a.tagName === "INPUT" ? a : null; };

window.desk = {
  load(text, ext) { loading = true; view.setState(EditorState.create({ doc: text, extensions: extensions(ext) })); loading = false; view.focus(); },
  text: () => view.state.doc.toString(),
  insert(text) {
    const f = field();
    if (f) { f.setRangeText(text, f.selectionStart, f.selectionEnd, "end"); f.dispatchEvent(new Event("input", { bubbles: true })); f.dispatchEvent(new Event("change", { bubbles: true })); return; }
    // Go through input handlers so bracket closing works for typed characters.
    const { from, to } = view.state.selection.main;
    const insert = () => view.state.update(view.state.replaceSelection(text), { userEvent: "input.type", scrollIntoView: true });
    if (!view.state.facet(EditorView.inputHandler).some(h => h(view, from, to, text, insert))) view.dispatch(insert());
  },
  paste: text => view.dispatch(view.state.replaceSelection(text), { userEvent: "input.paste", scrollIntoView: true }),
  selection: () => view.state.sliceDoc(view.state.selection.main.from, view.state.selection.main.to),
  cut() { const s = window.desk.selection(); if (s) view.dispatch(view.state.replaceSelection("")); return s; },
  key(key, code, keyCode, mods) {
    const f = field();
    const ev = new KeyboardEvent("keydown", { key, code, keyCode, shiftKey: !!(mods & 1), ctrlKey: !!(mods & 2), altKey: !!(mods & 4), metaKey: !!(mods & 8), bubbles: true, cancelable: true });
    if (f) {
      if (!f.dispatchEvent(ev)) return true;
      const a = f.selectionStart, b = f.selectionEnd;
      if (key === "Backspace") { f.setRangeText("", a === b ? Math.max(0, a - 1) : a, b, "end"); f.dispatchEvent(new Event("change", { bubbles: true })); return true; }
      if (key === "ArrowLeft") f.setSelectionRange(Math.max(0, a - 1), Math.max(0, a - 1));
      if (key === "ArrowRight") f.setSelectionRange(b + 1, b + 1);
      return true;
    }
    return runScopeHandlers(view, ev, "editor");
  },
  pointer(phase, x, y, shift, clicks) {
    const el = document.elementFromPoint(x, y);
    if (phase === "down" && el?.closest(".cm-panel")) { const t = el.closest("button,input,label"); t?.focus(); t?.click(); return; }
    const pos = view.posAtCoords({ x, y }, false);
    const sel = view.state.selection.main;
    if (phase === "down") {
      if (clicks === 2) { const w = view.state.wordAt(pos); if (w) view.dispatch({ selection: w }); }
      else if (clicks >= 3) { const l = view.state.doc.lineAt(pos); view.dispatch({ selection: { anchor: l.from, head: Math.min(l.to + 1, view.state.doc.length) } }); }
      else view.dispatch({ selection: { anchor: shift ? sel.anchor : pos, head: pos } });
      view.focus();
    } else if (phase === "drag") view.dispatch({ selection: { anchor: sel.anchor, head: pos }, scrollIntoView: true });
  },
  scroll(dx, dy) { view.scrollDOM.scrollBy(dx, dy); },
  command(name) { ({ undo, redo, selectAll, find: openSearchPanel, comment: toggleComment })[name]?.(view); },
  goto(line) { const l = view.state.doc.line(Math.max(1, Math.min(line, view.state.doc.lines))); view.dispatch({ selection: { anchor: l.from }, scrollIntoView: true }); view.focus(); },
  options(o) {
    if ("dark" in o) dark = o.dark; if ("fontSize" in o) fontSize = o.fontSize; if ("wrap" in o) wrapping = o.wrap;
    document.body.className = dark ? "dark" : "";
    view.dispatch({ effects: [theme.reconfigure(dark ? oneDark : []), size.reconfigure(sizeTheme()), wrap.reconfigure(wrapping ? EditorView.lineWrapping : [])] });
  },
};
post("ready");
