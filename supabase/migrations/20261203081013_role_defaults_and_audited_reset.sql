-- Roles 2.0: audited role defaults and explicit reset operations.
-- Only the existing role mappings are changed by the new RPCs.
DO $guard$
BEGIN
 IF (SELECT count(*) FROM public.fachrecht)<>55
 OR (SELECT count(*) FROM public.hauptrolle)<>5
 OR (SELECT count(*) FROM public.zusatzrolle)<>2
 OR (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.ap02_assign_main_role(uuid,text,text)'::regprocedure) IS DISTINCT FROM 'de584830b13703f3ac7ceff75272d7a3'
 OR (SELECT md5(prosrc) FROM pg_proc WHERE oid='public.ap02_can_manage_rights()'::regprocedure) IS DISTINCT FROM 'd708f2f6d3758cd2544ff68f9d5db877'
 THEN RAISE EXCEPTION 'ROLE_DEFAULTS_PRECONDITION' USING ERRCODE='55000'; END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.ap02_can_manage_rights()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$
 SELECT public.fr212_actor_session_valid()
 AND public.ap02_has_effective_right('berechtigungen.verwalten')
$fn$;

-- Main-role switch resets user-specific rights and extra roles atomically.
-- Do not remove club offices. Refuse a pure member downgrade if an active
-- office would grant additional rights. The protected admin extra stays.
CREATE OR REPLACE FUNCTION public.ap02_assign_main_role(
 p_user_id uuid,p_hauptrolle text,p_grund text
)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$
DECLARE
 v_actor uuid:=auth.uid();
 v_old text;
 v_protected boolean;
 v_extra jsonb;
 v_overrides jsonb;
 v_after_extra jsonb;
 v_changed boolean;
BEGIN
 IF v_actor IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 IF length(btrim(coalesce(p_grund,''))) NOT BETWEEN 3 AND 250 THEN
  RAISE EXCEPTION 'Begruendung mit 3 bis 250 Zeichen erforderlich' USING ERRCODE='22023';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.hauptrolle WHERE code=p_hauptrolle AND aktiv) THEN
  RAISE EXCEPTION 'Unbekannte oder inaktive Hauptrolle' USING ERRCODE='22023';
 END IF;
 PERFORM 1 FROM public.app_user WHERE user_id=p_user_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Zielbenutzer nicht gefunden' USING ERRCODE='22023'; END IF;
 IF public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 SELECT hauptrolle_code INTO v_old FROM public.app_user_hauptrolle WHERE user_id=p_user_id;
 SELECT EXISTS(SELECT 1 FROM public.protected_admin_identity WHERE user_id=p_user_id) INTO v_protected;
 IF v_old IS NOT DISTINCT FROM p_hauptrolle AND p_hauptrolle<>'mitglied' THEN RETURN false; END IF;
 SELECT coalesce(jsonb_agg(zusatzrolle_code ORDER BY zusatzrolle_code),'[]'::jsonb) INTO v_extra FROM public.app_user_zusatzrolle WHERE user_id=p_user_id;
 SELECT coalesce(jsonb_object_agg(fachrecht_code,entscheidung),'{}'::jsonb) INTO v_overrides FROM public.app_user_fachrecht_override WHERE user_id=p_user_id;
 IF p_hauptrolle='mitglied' AND NOT v_protected AND EXISTS(
  SELECT 1 FROM public.app_user a
  JOIN public.vereinsfunktion_besetzung b ON b.mitglied_id=a.mitglied_id
  JOIN public.vereinsfunktion f ON f.id=b.vereinsfunktion_id AND f.aktiv
  JOIN public.vereinsfunktion_fachrecht r ON r.vereinsfunktion_schluessel=f.schluessel
  JOIN public.fachrecht fr ON fr.code=r.fachrecht_code AND fr.aktiv
  WHERE a.user_id=p_user_id AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date)
  AND r.fachrecht_code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
  AND NOT EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht h WHERE h.hauptrolle_code='mitglied' AND h.fachrecht_code=r.fachrecht_code)
 ) THEN
  RAISE EXCEPTION 'Aktive Vereinsfunktion gewaehrt weitere Fachrechte. Zuerst die Funktionsbesetzung fachlich klaeren; keine Aenderung vorgenommen.' USING ERRCODE='22023';
 END IF;
 DELETE FROM public.app_user_zusatzrolle WHERE user_id=p_user_id AND NOT(v_protected AND zusatzrolle_code='admin');
 DELETE FROM public.app_user_fachrecht_override WHERE user_id=p_user_id;
 INSERT INTO public.app_user_hauptrolle(user_id,hauptrolle_code,gesetzt_von)
 VALUES(p_user_id,p_hauptrolle,v_actor)
 ON CONFLICT(user_id) DO UPDATE SET hauptrolle_code=excluded.hauptrolle_code,gesetzt_von=excluded.gesetzt_von,gesetzt_am=now()
 WHERE app_user_hauptrolle.hauptrolle_code IS DISTINCT FROM excluded.hauptrolle_code;
 SELECT coalesce(jsonb_agg(zusatzrolle_code ORDER BY zusatzrolle_code),'[]'::jsonb) INTO v_after_extra FROM public.app_user_zusatzrolle WHERE user_id=p_user_id;
 v_changed:=v_old IS DISTINCT FROM p_hauptrolle OR v_extra IS DISTINCT FROM v_after_extra OR v_overrides<>'{}'::jsonb;
 IF v_changed THEN
  INSERT INTO public.berechtigungs_audit(akteur,aktion,zieltyp,zielschluessel,vorher,nachher,herkunft)
  VALUES(v_actor,'hauptrolle_gesetzt','app_user',p_user_id::text,
    jsonb_build_object('hauptrolle',v_old,'zusatzrollen',v_extra,'ausnahmen',v_overrides),
    jsonb_build_object('hauptrolle',p_hauptrolle,'zusatzrollen',v_after_extra,'ausnahmen','{}'::jsonb,'grund',btrim(p_grund)),'rollenstandard');
 END IF;
 RETURN v_changed;
END
$fn$;

-- Reset only individual overrides. This is separate from changing main role.
CREATE FUNCTION public.ap02_reset_to_role_standard(p_user_id uuid,p_grund text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public
AS $fn$
DECLARE v_before jsonb;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 IF length(btrim(coalesce(p_grund,''))) NOT BETWEEN 3 AND 250 THEN
  RAISE EXCEPTION 'Begruendung mit 3 bis 250 Zeichen erforderlich' USING ERRCODE='22023';
 END IF;
 PERFORM 1 FROM public.app_user WHERE user_id=p_user_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Zielbenutzer nicht gefunden' USING ERRCODE='22023'; END IF;
 IF public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 SELECT coalesce(jsonb_object_agg(fachrecht_code,entscheidung),'{}'::jsonb) INTO v_before FROM public.app_user_fachrecht_override WHERE user_id=p_user_id;
 IF v_before='{}'::jsonb THEN RETURN false; END IF;
 DELETE FROM public.app_user_fachrecht_override WHERE user_id=p_user_id;
 INSERT INTO public.berechtigungs_audit(akteur,aktion,zieltyp,zielschluessel,vorher,nachher,herkunft)
 VALUES(auth.uid(),'ausnahmen_zurueckgesetzt','app_user',p_user_id::text,jsonb_build_object('ausnahmen',v_before),jsonb_build_object('ausnahmen','{}'::jsonb,'grund',btrim(p_grund)),'rollenstandard');
 RETURN true;
END
$fn$;

CREATE FUNCTION public.ap02_list_role_defaults()
RETURNS TABLE(rollentyp text,rollencode text,rollentitel text,code text,gruppe text,titel text,erlaubt boolean,editierbar boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
BEGIN
 IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE OR public.ap02_has_effective_right('berechtigungen.lesen') IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zum Lesen der Rollenstandardrechte' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT 'hauptrolle'::text,h.code,h.titel,f.code,f.gruppe_code,f.titel,
   EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht m WHERE m.hauptrolle_code=h.code AND m.fachrecht_code=f.code),
   h.aktiv AND f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 FROM public.hauptrolle h CROSS JOIN public.fachrecht f
 UNION ALL
 SELECT 'zusatzrolle'::text,z.code,z.titel,f.code,f.gruppe_code,f.titel,
   EXISTS(SELECT 1 FROM public.zusatzrolle_fachrecht m WHERE m.zusatzrolle_code=z.code AND m.fachrecht_code=f.code),
   z.aktiv AND f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 FROM public.zusatzrolle z CROSS JOIN public.fachrecht f;
END
$fn$;

CREATE FUNCTION public.ap02_set_role_default(p_rollentyp text,p_rollencode text,p_fachrecht text,p_erlaubt boolean,p_erwartet boolean,p_grund text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE v_before boolean;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 IF length(btrim(coalesce(p_grund,''))) NOT BETWEEN 3 AND 250 OR p_erlaubt IS NULL OR p_erwartet IS NULL THEN
  RAISE EXCEPTION 'Gueltige Entscheidung, Vergleichswert und Begruendung erforderlich' USING ERRCODE='22023';
 END IF;
 IF p_fachrecht IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen') THEN
  RAISE EXCEPTION 'Geschuetztes Systemrecht ist nicht veraenderbar' USING ERRCODE='42501';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.fachrecht f WHERE f.code=p_fachrecht AND f.aktiv) THEN
  RAISE EXCEPTION 'Unbekanntes oder gesperrtes Fachrecht' USING ERRCODE='22023';
 END IF;
 IF p_rollentyp='hauptrolle' THEN
  PERFORM 1 FROM public.hauptrolle WHERE code=p_rollencode AND aktiv FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unbekannte Hauptrolle' USING ERRCODE='22023'; END IF;
  SELECT EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht WHERE hauptrolle_code=p_rollencode AND fachrecht_code=p_fachrecht) INTO v_before;
 ELSIF p_rollentyp='zusatzrolle' THEN
  PERFORM 1 FROM public.zusatzrolle WHERE code=p_rollencode AND aktiv FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unbekannte Zusatzrolle' USING ERRCODE='22023'; END IF;
  SELECT EXISTS(SELECT 1 FROM public.zusatzrolle_fachrecht WHERE zusatzrolle_code=p_rollencode AND fachrecht_code=p_fachrecht) INTO v_before;
 ELSE RAISE EXCEPTION 'Unbekannter Rollentyp' USING ERRCODE='22023'; END IF;
 IF public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 IF v_before IS DISTINCT FROM p_erwartet THEN RAISE EXCEPTION 'Rollenstandard wurde zwischenzeitlich geaendert. Bitte neu laden.' USING ERRCODE='55000'; END IF;
 IF v_before=p_erlaubt THEN RETURN false; END IF;
 IF p_rollentyp='hauptrolle' THEN
  IF p_erlaubt THEN INSERT INTO public.hauptrolle_fachrecht(hauptrolle_code,fachrecht_code) VALUES(p_rollencode,p_fachrecht);
  ELSE DELETE FROM public.hauptrolle_fachrecht WHERE hauptrolle_code=p_rollencode AND fachrecht_code=p_fachrecht; END IF;
 ELSE
  IF p_erlaubt THEN INSERT INTO public.zusatzrolle_fachrecht(zusatzrolle_code,fachrecht_code) VALUES(p_rollencode,p_fachrecht);
  ELSE DELETE FROM public.zusatzrolle_fachrecht WHERE zusatzrolle_code=p_rollencode AND fachrecht_code=p_fachrecht; END IF;
 END IF;
 INSERT INTO public.berechtigungs_audit(akteur,aktion,zieltyp,zielschluessel,vorher,nachher,herkunft)
 VALUES(auth.uid(),'rollenstandard_geaendert',p_rollentyp,p_rollencode,
  jsonb_build_object('fachrecht',p_fachrecht,'erlaubt',v_before),
  jsonb_build_object('fachrecht',p_fachrecht,'erlaubt',p_erlaubt,'grund',btrim(p_grund)),'rollenstandard');
 RETURN true;
END
$fn$;
REVOKE ALL ON FUNCTION public.ap02_reset_to_role_standard(uuid,text),public.ap02_list_role_defaults(),public.ap02_set_role_default(text,text,text,boolean,boolean,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ap02_reset_to_role_standard(uuid,text),public.ap02_list_role_defaults(),public.ap02_set_role_default(text,text,text,boolean,boolean,text) TO authenticated;
