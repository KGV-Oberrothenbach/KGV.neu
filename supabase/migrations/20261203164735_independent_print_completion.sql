-- Print completion is independent of general workflow editing.
-- Keep direct table ACLs and all existing policies unchanged.
CREATE FUNCTION public.fr213_complete_print(p_id bigint)
RETURNS SETOF public.kommunikationsvorgang
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$
DECLARE v public.kommunikationsvorgang%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE
    OR public.ap02_has_effective_right('druck.verwalten') IS NOT TRUE THEN
  RAISE EXCEPTION 'Druckabschluss nicht berechtigt' USING ERRCODE='42501';
 END IF;
 SELECT * INTO v FROM public.kommunikationsvorgang WHERE id=p_id FOR UPDATE;
 IF NOT FOUND OR v.vorgangstyp IS DISTINCT FROM 'druck'
    OR v.zugewiesen_an IS DISTINCT FROM auth.uid()
    OR v.mitglied_id IS NULL AND v.parzelle_id IS NULL
    OR (v.mitglied_id IS NOT NULL AND public.ap02_can_read_mitglied(v.mitglied_id) IS NOT TRUE)
    OR (v.parzelle_id IS NOT NULL AND NOT (
      public.ap02_has_effective_right('parzelle.lesen') OR
      public.ap02_has_effective_right('vereinsdaten.alle_lesen') OR
      public.can_access_own_lease_parcel(v.parzelle_id)))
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
$fn$;
REVOKE ALL ON FUNCTION public.fr213_complete_print(bigint) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.fr213_complete_print(bigint) TO authenticated;
