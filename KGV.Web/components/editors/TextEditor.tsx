"use client";
import { forwardRef, useEffect, useId, useImperativeHandle, useRef, useState } from "react";
import { sanitizeAnnouncementHtml } from "../../features/announcements/announcement-html";
import "./text-editor.css";

export type TextEditorHandle = { insert: (text: string) => void };
type Props = {
  value: string; onChange: (value: string) => void; label: string;
  required?: boolean; disabled?: boolean; onActive?: () => void;
  normalize?: (html: string) => string; extended?: boolean; source?: boolean;
  placeholder?: string;
};
const identity = (html: string) => html;

export const RichTextEditor = forwardRef<TextEditorHandle, Props>(function RichTextEditor({
  value, onChange, label, required, disabled = false, onActive, normalize = identity,
  extended = false, source = false, placeholder = "Text eingeben …",
}, handle) {
  const id = useId();
  const ref = useRef<HTMLDivElement>(null);
  const cursor = useRef<Range | null>(null);
  const lastEmitted = useRef<string | null>(null);
  const [large, setLarge] = useState(false);
  const [sourceMode, setSourceMode] = useState(false);
  const [raw, setRaw] = useState("");
  const clean = (html: string) => normalize(sanitizeAnnouncementHtml(html));
  const remember = () => {
    const selection = window.getSelection();
    if (selection?.rangeCount && ref.current?.contains(selection.getRangeAt(0).commonAncestorContainer))
      cursor.current = selection.getRangeAt(0).cloneRange();
  };
  const restore = () => {
    const editor = ref.current;
    if (!editor || disabled || sourceMode) return false;
    const range = cursor.current;
    editor.focus();
    const selection = window.getSelection();
    if (!selection) return false;
    selection.removeAllRanges();
    if (range && editor.contains(range.commonAncestorContainer)) selection.addRange(range);
    else { const end = document.createRange(); end.selectNodeContents(editor); end.collapse(false); selection.addRange(end); }
    return true;
  };
  const emit = () => {
    if (disabled || !ref.current) return;
    const html = clean(ref.current.innerHTML);
    const normalized = normalize(ref.current.innerHTML);
    if (normalized !== ref.current.innerHTML) { ref.current.innerHTML = html; cursor.current = null; }
    lastEmitted.current = html;
    remember();
    onChange(html);
  };
  useEffect(() => {
    if (sourceMode || !ref.current || value === lastEmitted.current) return;
    const safe = normalize(sanitizeAnnouncementHtml(value));
    if (ref.current.innerHTML !== safe) { ref.current.innerHTML = safe; cursor.current = null; }
  }, [value, normalize, sourceMode]);
  useImperativeHandle(handle, () => ({ insert: (text) => {
    if (restore()) { document.execCommand("insertText", false, text); emit(); }
  } }));
  const format = (command: string, arg?: string) => {
    if (restore()) { document.execCommand(command, false, arg); emit(); }
  };
  const toggleSource = () => {
    if (disabled) return;
    if (sourceMode) { lastEmitted.current = null; setSourceMode(false); }
    else { setRaw(value); setSourceMode(true); }
  };
  const addLink = () => {
    if (disabled || sourceMode) return;
    const href = window.prompt("Link-Adresse (https:// oder http://)");
    if (!href) return;
    try { const url = new URL(href); if (!["https:", "http:"].includes(url.protocol)) return; format("createLink", url.href); } catch { /* Invalid addresses are not inserted. */ }
  };
  const buttons = [
    ["Fett", "bold"], ["Kursiv", "italic"], ["Unterstreichen", "underline"],
    ["Aufzählung", "insertUnorderedList"], ["Nummerierung", "insertOrderedList"],
    ["Rückgängig", "undo"], ["Wiederholen", "redo"],
  ];
  return <section className="kgv-text-editor">
    <div className="kgv-text-heading" id={id}>{label}{required ? " *" : ""}<small>{disabled ? "Nur Lesen" : "Bearbeitbar"}</small></div>
    <div className="kgv-text-toolbar" role="group" aria-label={`${label} – Formatierung`}>
      {buttons.map(([title, command]) => <button key={command} type="button" disabled={disabled || sourceMode} onMouseDown={event => event.preventDefault()} onClick={() => format(command)}>{title}</button>)}
      {extended && <><button type="button" disabled={disabled || sourceMode} onMouseDown={event => event.preventDefault()} onClick={() => format("formatBlock", "h3")}>Überschrift</button><button type="button" disabled={disabled || sourceMode} onMouseDown={event => event.preventDefault()} onClick={addLink}>Link</button><button type="button" disabled={disabled || sourceMode} onMouseDown={event => event.preventDefault()} onClick={() => format("insertHTML", "<table><tbody><tr><th>Spalte 1</th><th>Spalte 2</th></tr><tr><td>Text</td><td>Text</td></tr></tbody></table><p></p>")}>Tabelle</button></>}
      {source && <button type="button" disabled={disabled} aria-pressed={sourceMode} onClick={toggleSource}>{sourceMode ? "Visuell bearbeiten" : "HTML-Quelltext"}</button>}
      <button type="button" aria-pressed={large} onClick={() => setLarge(v => !v)}>{large ? "Verkleinern" : "Textbereich vergrößern"}</button>
    </div>
    {sourceMode ? <textarea aria-labelledby={id} aria-required={required} disabled={disabled} className={`kgv-text-surface${large ? " kgv-text-large" : ""}`} value={raw} onChange={event => { setRaw(event.target.value); const safe = clean(event.target.value); lastEmitted.current = safe; onChange(safe); }} /> :
      <div ref={ref} contentEditable={!disabled} suppressContentEditableWarning role="textbox" aria-labelledby={id} aria-required={required} aria-readonly={disabled} aria-multiline="true" data-placeholder={placeholder} tabIndex={disabled ? 0 : undefined}
        onFocus={() => { onActive?.(); remember(); }} onClick={() => { onActive?.(); remember(); }} onKeyUp={remember} onMouseUp={remember} onBlur={remember} onInput={emit}
        onPaste={event => { event.preventDefault(); if (!disabled) { document.execCommand("insertText", false, event.clipboardData.getData("text/plain")); emit(); } }} onDrop={event => event.preventDefault()}
        className={`kgv-text-surface${large ? " kgv-text-large" : ""}`} />}
  </section>;
});

export function PlainTextEditor({ value, onChange, label, disabled = false, required = false }: Pick<Props, "value" | "onChange" | "label" | "disabled" | "required">) {
  const id = useId();
  const [large, setLarge] = useState(false);
  return <div className="kgv-text-editor"><div className="kgv-text-heading"><label htmlFor={id}>{label}{required ? " *" : ""}</label><small>Klartext</small></div><div className="kgv-text-toolbar"><button type="button" aria-pressed={large} onClick={() => setLarge(v => !v)}>{large ? "Verkleinern" : "Textbereich vergrößern"}</button></div><textarea id={id} required={required} disabled={disabled} value={value} onChange={event => onChange(event.target.value)} className={`kgv-text-surface kgv-text-plain${large ? " kgv-text-large" : ""}`} /></div>;
}
