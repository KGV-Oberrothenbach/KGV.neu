-- Navigation follows actual communication access, not a legacy role.
-- Preserve the established board snapshot/office authorization; closing a vote
-- additionally requires the explicit decision Fachrecht.
-- Compare LF-normalized function bodies: identical CRLF deployments are valid.
DO $guard$
DECLARE x record; definition text; changed text;
BEGIN
 FOR x IN SELECT * FROM (VALUES
 ('public.darf_mitgliedsaufnahme_lesen(bigint)','bdd2bf25e743929cb7071a504cf66b43','SELECT public.ap03_has_current_membership(auth.uid()) AND (','SELECT public.fr212_actor_session_valid() AND public.ap03_has_current_membership(auth.uid()) AND ('),
 ('public.kann_mitgliedsaufnahme_entscheiden()','5b1453cb35eb9d17c146a4cec73e2d2c','select public.ap02_has_effective_right(''mitgliedschaft.entscheiden'')','select public.fr212_actor_session_valid() and public.ap03_has_current_membership(auth.uid()) and public.ap02_has_effective_right(''mitgliedschaft.entscheiden'')'),
 ('public.entscheide_mitgliedsaufnahme(bigint,text,text,date,text,date)','2850528e53db04aee2006c58cc784629','if not exists(select 1 from public.mitgliedsaufnahme_berechtigungen(''mitgliedsaufnahme_entscheidung'',current_date) x join public.app_user au on au.mitglied_id=x.mitglied_id where au.user_id=caller) then','if public.kann_mitgliedsaufnahme_entscheiden() is not true then'),
 ('public.stimme_mitgliedsaufnahme_ab(bigint,text,text)','fd8dff6c10025b5b45bf865a1ace88e6','if not public.ap03_has_current_membership(caller) then','if public.fr212_actor_session_valid() is not true or not public.ap03_has_current_membership(caller) then'),
 ('public.fr209_claim_kommunikationsvorgang(bigint)','afe90623bf3c6b3a83ad188c966be398','IF auth.uid() IS NULL OR NOT public.ap02_has_effective_right','IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE OR NOT public.ap02_has_effective_right'),
 ('public.fr209_release_kommunikationsvorgang(bigint)','a02aa0a4646d007b54eb306c9e04dd55','IF auth.uid() IS NULL OR NOT public.ap02_has_effective_right','IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE OR NOT public.ap02_has_effective_right')
 ) v(signature,body_hash,old_text,new_text)
 LOOP
  IF (SELECT md5(replace(prosrc,chr(13)||chr(10),chr(10))) FROM pg_proc WHERE oid=to_regprocedure(x.signature)) IS DISTINCT FROM x.body_hash THEN
   RAISE EXCEPTION 'NAVIGATION_PRECONDITION: %',x.signature USING ERRCODE='55000';
  END IF;
  definition:=pg_get_functiondef(to_regprocedure(x.signature));
  IF (length(definition)-length(replace(definition,x.old_text,'')))/length(x.old_text)<>1 THEN
   RAISE EXCEPTION 'NAVIGATION_ANCHOR: %',x.signature USING ERRCODE='55000';
  END IF;
  changed:=replace(definition,x.old_text,x.new_text);
  EXECUTE changed;
 END LOOP;
END
$guard$;

-- No new direct table privileges. Retain all object predicates and add a live-session gate.
DO $policy$
DECLARE x record; q text; w text; h text;
BEGIN
 FOR x IN SELECT * FROM (VALUES
 ('fr209_kommunikation_insert','c02c191a8b8b1c5b103bc35fb1182d5d'),
 ('fr209_kommunikation_read','6b4ec2616ac1dd6ed95d8c0acf163e35'),
 ('fr209_kommunikation_update','baa0177a5025ce5639fee147b1599ca4')
 ) v(name,expected_hash)
 LOOP
  SELECT qual,with_check,md5(coalesce(qual,'')||'|'||coalesce(with_check,'')) INTO q,w,h
  FROM pg_policies WHERE schemaname='public' AND tablename='kommunikationsvorgang' AND policyname=x.name;
  IF h IS DISTINCT FROM x.expected_hash THEN RAISE EXCEPTION 'NAVIGATION_POLICY_PRECONDITION: %',x.name USING ERRCODE='55000'; END IF;
  EXECUTE format('ALTER POLICY %I ON public.kommunikationsvorgang%s%s',x.name,
    CASE WHEN q IS NULL THEN '' ELSE ' USING ((SELECT public.fr212_actor_session_valid()) AND ('||q||'))' END,
    CASE WHEN w IS NULL THEN '' ELSE ' WITH CHECK ((SELECT public.fr212_actor_session_valid()) AND ('||w||'))' END);
 END LOOP;
END
$policy$;

CREATE FUNCTION public.fr209_my_communication_areas()
RETURNS text[] LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE rights text[]; general_read boolean; board_read boolean;
BEGIN
 IF public.fr212_actor_session_valid() IS NOT TRUE THEN RETURN ARRAY[]::text[]; END IF;
 SELECT coalesce(array_agg(code) FILTER (WHERE erlaubt),ARRAY[]::text[]) INTO rights
 FROM public.ap02_calculate_user_rights(auth.uid());
 general_read:=rights && ARRAY['vorgang.lesen','vorgang.bearbeiten','vereinsdaten.alle_lesen'];
 board_read:=public.darf_mitgliedsaufnahme_lesen(NULL::bigint) OR EXISTS(
  SELECT 1 FROM public.mitgliedsaufnahme_abstimmung_snapshot_person sp
  JOIN public.app_user a ON a.mitglied_id=sp.mitglied_id AND a.user_id=auth.uid()
  WHERE public.darf_mitgliedsaufnahme_lesen(sp.vorstandsbearbeitung_id)
 );
 RETURN array_remove(ARRAY[
  CASE WHEN general_read THEN 'signature' END,
  CASE WHEN general_read THEN 'documents' END,
  CASE WHEN board_read THEN 'board' END,
  CASE WHEN general_read OR 'vertrag.versenden'=ANY(rights) THEN 'mail' END,
  CASE WHEN general_read OR 'vertrag.versenden'=ANY(rights) THEN 'sent' END,
  CASE WHEN general_read OR 'druck.verwalten'=ANY(rights) THEN 'print' END,
  CASE WHEN general_read THEN 'history' END
 ],NULL);
END
$fn$;

-- The existing invoker view joins general member/process RLS, which can hide
-- legitimate snapshot voters. This scoped read returns only the established
-- board projection for authorized reviews, never raw member/process rows.
CREATE FUNCTION public.fr209_list_board_reviews(p_bearbeitung_id bigint DEFAULT NULL)
RETURNS SETOF public.mitgliedsaufnahme_vorstand_liste
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT v.* FROM public.mitgliedsaufnahme_vorstand_liste v
 WHERE (SELECT public.fr212_actor_session_valid())
 AND (p_bearbeitung_id IS NULL OR v.bearbeitung_id=p_bearbeitung_id)
 AND public.darf_mitgliedsaufnahme_lesen(v.bearbeitung_id)
 ORDER BY v.gestartet_am DESC,v.bearbeitung_id DESC LIMIT 200
$fn$;
REVOKE ALL ON FUNCTION public.fr209_my_communication_areas(),public.fr209_list_board_reviews(bigint) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.fr209_my_communication_areas(),public.fr209_list_board_reviews(bigint) TO authenticated;
