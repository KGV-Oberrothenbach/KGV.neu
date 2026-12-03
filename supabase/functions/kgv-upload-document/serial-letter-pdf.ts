import { PDFDocument, StandardFonts, rgb } from "npm:pdf-lib@1.17.1";
import { parseLetterHtml, wrapRuns, text } from "./serial-letter-core.mjs";

export const serialFields = ["absender_name","absender_anschrift","empfaenger_block","datum","betreff","anrede","brieftext","abschluss","fusszeile_verein","fusszeile_bank","fusszeile_vorstand"];
type Spec = { name:string;page:number;font_size:number;rect:{x:number;y:number;w:number;h:number} };
type Run = {text:string;bold?:boolean;italic?:boolean;underline?:boolean;strike?:boolean;width?:number};
export async function renderSerialPdf(template:Uint8Array,spec:Spec[],fields:Record<string,string>,date:string) {
 const source=await PDFDocument.load(template);if(source.getPageCount()!==1)throw new Error("Briefbogen muss genau eine Seite besitzen.");
 const {width,height}=source.getPage(0).getSize();
 const byName=new Map(spec.map(f=>[f.name,f]));
 if(spec.length!==serialFields.length||serialFields.some(n=>!byName.has(n)))throw new Error("Briefbogen-Feldvertrag v2 stimmt nicht.");
 for(const f of spec){const {x,y,w,h}=f.rect;if(f.page!==1||![x,y,w,h,f.font_size].every(Number.isFinite)||x<0||y<0||w<=0||h<=0||x+w>width+.01||y+h>height+.01||f.font_size<5||f.font_size>30)throw new Error("Ungültiger Briefbogen-Feldvertrag.");}
 const pdf=await PDFDocument.create(); const fixed=new Date(date+"T00:00:00.000Z");pdf.setCreationDate(fixed);pdf.setModificationDate(fixed);pdf.setProducer("KGV Serienbrief v2");pdf.setCreator("KGV");
 const [background]=await pdf.embedPdf(source,[0]);
 const fonts=await Promise.all([StandardFonts.Helvetica,StandardFonts.HelveticaBold,StandardFonts.HelveticaOblique,StandardFonts.HelveticaBoldOblique].map(f=>pdf.embedFont(f)));
 const font=(r:Run)=>fonts[(r.bold?1:0)+(r.italic?2:0)];
 const color=rgb(0.1,0.1,0.1);const safe=(s:string)=>s.replace(/\u00a0/g," ");
 const measure=(s:string,r:Run,size:number)=>font(r).widthOfTextAtSize(safe(s),size);
 const draw=(page:ReturnType<typeof pdf.addPage>,line:Run[],x:number,top:number,size:number)=>{let cursor=x;for(const r of line){const s=safe(r.text),w=measure(s,r,size);if(s.trim())page.drawText(s,{x:cursor,y:height-top-size,font:font(r),size,color});if(r.underline||r.strike)page.drawLine({start:{x:cursor,y:height-top-size+(r.strike?size*.35:-1)},end:{x:cursor+w,y:height-top-size+(r.strike?size*.35:-1)},thickness:.5,color});cursor+=w;}};
 const drawField=(page:ReturnType<typeof pdf.addPage>,name:string,value:string)=>{const f=byName.get(name)!;if(!value)return;let size=f.font_size;const bold=name==='betreff'||name==='absender_name';let lines:Run[][]=[];while(size>=Math.max(6,f.font_size*.72)){lines=wrapRuns(value.split(/\r?\n/).map(s=>[{text:s,bold}]),f.rect.w,(s:string,r:Run)=>measure(s,r,size));if(lines.length*size*1.12<=f.rect.h+.01)break;size-=.25;}if(lines.length*size*1.12>f.rect.h+.01||size<Math.max(6,f.font_size*.72))throw new Error("Text passt nicht in das Briefbogenfeld: "+name);lines.forEach((line,i)=>draw(page,line,f.rect.x,f.rect.y+i*size*1.12,size));};
 const newPage=(first:boolean)=>{const page=pdf.addPage([width,height]);page.drawPage(background,{x:0,y:0,width,height});for(const name of serialFields){if(name==='brieftext'||name==='abschluss'||(!first&&['empfaenger_block','datum','betreff','anrede'].includes(name)))continue;drawField(page,name,text(fields[name]));}return page;};
 const b=byName.get('brieftext')!,size=b.font_size,lineHeight=size*1.22;
 const lines=wrapRuns(parseLetterHtml(fields.brieftext),b.rect.w,(s:string,r:Run)=>measure(s,r,size));
 // The first page honours the designated v2 body rectangle. Continuations use its same width, below header and above footer.
 let page=newPage(true),y=b.rect.y,limit=b.rect.y+b.rect.h;
 for(const line of lines){if(y+lineHeight>limit+.01){page=newPage(false);y=188;limit=700;if(pdf.getPageCount()>30)throw new Error("Brief überschreitet 30 Seiten.");}draw(page,line,b.rect.x,y,size);y+=lineHeight;}
 // Closing text is authored in the existing editor body. Do not invent a second salutation.
 for(let i=0;i<pdf.getPageCount();i++){const p=pdf.getPage(i);p.drawText(`${i+1} / ${pdf.getPageCount()}`,{x:500,y:height-736,size:7,font:fonts[0],color});}
 return new Uint8Array(await pdf.save());
}
