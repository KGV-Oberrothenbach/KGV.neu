"use client";
import { forwardRef } from "react";
import { RichTextEditor, type TextEditorHandle } from "../../components/editors/TextEditor";
import { normalizeSerienbriefPlaceholderHtml } from "./serienbrief-placeholder";
export type SerienbriefTextEditorHandle = TextEditorHandle;
export const SerienbriefTextEditor = forwardRef<SerienbriefTextEditorHandle, {value:string;onChange:(value:string)=>void;onActive:()=>void;disabled?:boolean}>(function SerienbriefTextEditor(props, ref) {
  return <section className="sb-body-field"><RichTextEditor ref={ref} {...props} label="Brieftext" required normalize={normalizeSerienbriefPlaceholderHtml} placeholder="Hier den Brieftext eingeben …" /><small className="sb-help">Serienbrieffelder über die rechte Seitenleiste an der Cursorposition einsetzen. Die PDF-Formatierung wird separat geprüft.</small></section>;
});
