-- Claim a completed, unassigned decision letter atomically at its first authorized dispatch.
-- Never reassign a signed application, another owner's process or an unrelated document.
do $migration$
declare
 fn constant regprocedure := 'public.prepare_contract_dispatch(bigint,bigint)'::regprocedure;
 old constant text := $anchor$ SELECT * INTO v FROM public.kommunikationsvorgang WHERE id=p_kommunikationsvorgang_id FOR UPDATE;
 IF NOT FOUND OR v.zugewiesen_an IS DISTINCT FROM auth.uid()$anchor$;
 replacement constant text := $anchor$ SELECT * INTO v FROM public.kommunikationsvorgang WHERE id=p_kommunikationsvorgang_id FOR UPDATE;
 -- A decision letter has no signature assignee. Its first authorized sender
 -- may claim only the completed, bound letter, not the signed application.
 IF FOUND AND v.zugewiesen_an IS NULL AND v.vorgangstyp='dokument_erzeugung'
 AND v.dokumenttyp='aufnahmebestaetigung' AND v.status='erledigt'
 AND v.parzelle_id IS NULL AND v.mitglied_id IS NOT NULL AND public.ap02_can_read_mitglied(v.mitglied_id)
 AND EXISTS (
   SELECT 1 FROM public.dokument d
   JOIN public.kommunikationsvorgang a ON a.id::text=v.entwurf_daten->>'mitgliedsantrag_kommunikationsvorgang_id'
   JOIN public.mitgliedsaufnahme_vorstandsbearbeitung b ON b.kommunikationsvorgang_id=a.id
     AND b.id::text=v.entwurf_daten->>'mitgliedsaufnahme_vorstandsbearbeitung_id'
   WHERE d.id=v.final_dokument_id AND d.archiviert_at IS NULL
     AND d.mitglied_id=v.mitglied_id AND d.source_kommunikationsvorgang_id=v.id AND d.source_revision=v.revision
     AND a.vorgangstyp='vertrag_signatur' AND a.dokumenttyp='mitgliedsantrag'
     AND a.status='erledigt' AND a.mitglied_id=v.mitglied_id AND a.final_dokument_id IS NOT NULL
     AND (b.entscheidung='angenommen' OR (b.entscheidung='abgelehnt' AND a.mitgliedsantrag_vorlage_version='v6'))
     AND coalesce(v.entwurf_daten->>'entscheidung',b.entscheidung)=b.entscheidung
 ) THEN
   UPDATE public.kommunikationsvorgang SET zugewiesen_an=auth.uid()
    WHERE id=v.id AND zugewiesen_an IS NULL RETURNING * INTO v;
   IF NOT FOUND THEN RAISE EXCEPTION 'Entscheidungsdokument konnte nicht zugewiesen werden' USING ERRCODE='PT409'; END IF;
 END IF;
 IF NOT FOUND OR v.zugewiesen_an IS DISTINCT FROM auth.uid()$anchor$;
 definition text := replace(pg_get_functiondef(fn),E'\r\n',E'\n');
begin
 if length(definition)-length(replace(definition,old,''))<>length(old) then raise exception 'Unexpected dispatch guard'; end if;
 execute replace(definition,old,replacement);
end $migration$;
