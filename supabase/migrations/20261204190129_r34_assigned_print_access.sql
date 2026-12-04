DO $guard$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='public' AND tablename='kommunikationsvorgang' AND policyname='fr209_kommunikation_read' AND qual LIKE '%fr209_object_scope%' AND qual LIKE '%fr212_actor_session_valid%') THEN
  RAISE EXCEPTION 'R34 unexpected policy baseline';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname='fr213_complete_print' AND pg_get_functiondef(p.oid) LIKE '%ap02_can_read_mitglied(v.mitglied_id)%') THEN
  RAISE EXCEPTION 'R34 unexpected RPC baseline';
 END IF;
END
$guard$;
CREATE POLICY fr213_assigned_print_read
ON public.kommunikationsvorgang FOR SELECT TO authenticated
USING (
 (SELECT public.fr212_actor_session_valid())
 AND (SELECT public.ap02_has_effective_right('druck.verwalten'))
 AND zugewiesen_an=(SELECT auth.uid())
 AND vorgangstyp='druck' AND status='druck_bereit'
);
CREATE POLICY fr213_assigned_print_document_read
ON public.dokument FOR SELECT TO authenticated
USING (
 archiviert_at IS NULL AND mime_type='application/pdf'
 AND (SELECT public.fr212_actor_session_valid())
 AND (SELECT public.ap02_has_effective_right('druck.verwalten'))
 AND EXISTS (
 SELECT 1 FROM public.kommunikationsvorgang v
 WHERE v.final_dokument_id=dokument.id
 AND v.zugewiesen_an=(SELECT auth.uid())
 AND v.vorgangstyp='druck' AND v.status='druck_bereit'
 AND ((v.mitglied_id IS NOT NULL AND dokument.mitglied_id=v.mitglied_id AND dokument.parzelle_id IS NULL)
 OR (v.mitglied_id IS NULL AND dokument.parzelle_id=v.parzelle_id AND dokument.mitglied_id IS NULL))
 )
);
CREATE OR REPLACE FUNCTION public.fr213_complete_print(p_id bigint)
 RETURNS SETOF public.kommunikationsvorgang
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog','public'
AS $function$
DECLARE v public.kommunikationsvorgang%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE
    OR public.ap02_has_effective_right('druck.verwalten') IS NOT TRUE THEN
  RAISE EXCEPTION 'Druckabschluss nicht berechtigt' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v FROM public.kommunikationsvorgang WHERE id=p_id FOR UPDATE;
 IF NOT FOUND OR v.vorgangstyp IS DISTINCT FROM 'druck'
    OR v.zugewiesen_an IS DISTINCT FROM auth.uid()
    OR (v.mitglied_id IS NULL AND v.parzelle_id IS NULL)
    OR public.fr212_actor_session_valid() IS NOT TRUE
    OR public.ap02_has_effective_right('druck.verwalten') IS NOT TRUE THEN
  RAISE EXCEPTION 'Druckauftrag nicht zur Bearbeitung freigegeben' USING ERRCODE='42501';
 END IF;
 IF v.status='erledigt' AND v.gedruckt_von=auth.uid() AND v.gedruckt_am IS NOT NULL THEN
  RETURN NEXT v;
  RETURN;
 END IF;
 IF v.status IS DISTINCT FROM 'druck_bereit' OR v.gedruckt_am IS NOT NULL OR v.gedruckt_von IS NOT NULL
    OR NOT EXISTS(SELECT 1 FROM public.dokument d WHERE d.id=v.final_dokument_id
      AND d.archiviert_at IS NULL AND d.mime_type='application/pdf'
      AND ((v.mitglied_id IS NOT NULL AND d.mitglied_id=v.mitglied_id AND d.parzelle_id IS NULL)
        OR (v.mitglied_id IS NULL AND d.parzelle_id=v.parzelle_id AND d.mitglied_id IS NULL))) THEN
  RAISE EXCEPTION 'Druckauftrag oder Finaldokument nicht druckbereit' USING ERRCODE='55000';
 END IF;
 UPDATE public.kommunikationsvorgang SET status='erledigt',gedruckt_am=clock_timestamp(),gedruckt_von=auth.uid()
 WHERE id=v.id RETURNING * INTO v;
 RETURN NEXT v;
 RETURN;
END
$function$;
REVOKE ALL ON FUNCTION public.fr213_complete_print(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fr213_complete_print(bigint) TO authenticated;
