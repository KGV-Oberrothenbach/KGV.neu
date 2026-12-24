-- Standard-Hauptrolle lives on the function, not in a second mapping table.
ALTER TABLE public.vereinsfunktion ADD COLUMN standard_hauptrolle_code text REFERENCES public.hauptrolle(code) ON DELETE RESTRICT;
UPDATE public.vereinsfunktion SET standard_hauptrolle_code=CASE schluessel
 WHEN 'vorstandsvorsitzender' THEN 'vorstand' WHEN 'vertreter' THEN 'vorstand'
 WHEN 'vorsitz_1' THEN 'vorstand' WHEN 'vorsitz_2' THEN 'vorstand'
 WHEN 'kassenwart' THEN 'vorstand_kassenwart' WHEN 'schriftfuehrer' THEN 'vorstand_schriftfuehrer'
 WHEN 'schriftführer' THEN 'vorstand_schriftfuehrer'
 WHEN 'bauausschuss' THEN 'bauausschuss' END
WHERE schluessel IN ('vorstandsvorsitzender','vertreter','vorsitz_1','vorsitz_2','kassenwart','schriftfuehrer','schriftführer','bauausschuss');

CREATE FUNCTION public.ap02_function_main_role(p_user_id uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
 SELECT min(f.standard_hauptrolle_code)
 FROM public.app_user a JOIN public.vereinsfunktion_besetzung b ON b.mitglied_id=a.mitglied_id
 JOIN public.vereinsfunktion f ON f.id=b.vereinsfunktion_id AND f.aktiv
 JOIN public.hauptrolle hr ON hr.code=f.standard_hauptrolle_code AND hr.aktiv
 WHERE a.user_id=p_user_id AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date)
 HAVING count(DISTINCT f.standard_hauptrolle_code)=1
$$;
REVOKE ALL ON FUNCTION public.ap02_function_main_role(uuid) FROM PUBLIC, anon, authenticated;

-- Existing office-derived assignments become member fallback. Unrelated manual assignments remain intact.
UPDATE public.app_user_hauptrolle h SET hauptrolle_code='mitglied'
WHERE h.hauptrolle_code<>'mitglied' AND h.hauptrolle_code=public.ap02_function_main_role(h.user_id);

CREATE OR REPLACE FUNCTION public.ap02_calculate_user_rights(p_user_id uuid)
 RETURNS TABLE(code text, gruppe text, titel text, erlaubt boolean, individuell_entzogen boolean, quellen text[])
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
WITH kontext AS (
  SELECT u.user_id, u.mitglied_id, hr.code AS hauptrolle_code
  FROM public.app_user u
  JOIN public.mitglied m ON m.id = u.mitglied_id AND m.auth_user_id = u.user_id
  LEFT JOIN public.app_user_hauptrolle h ON h.user_id = u.user_id
  LEFT JOIN public.hauptrolle hr ON hr.code = coalesce(public.ap02_function_main_role(u.user_id),h.hauptrolle_code) AND hr.aktiv
  WHERE u.user_id = p_user_id
    AND EXISTS (SELECT 1 FROM auth.users au WHERE au.id=u.user_id
      AND au.deleted_at IS NULL AND (au.banned_until IS NULL OR au.banned_until<=now()))
    AND public.ap03_has_current_membership(p_user_id)
    AND u.mitglied_id IS NOT NULL
    AND (
      hr.code IS NOT NULL
      OR EXISTS (
        SELECT 1 FROM public.protected_admin_identity p
        WHERE p.user_id = u.user_id
      )
    )
),
admin_kontext AS (
  SELECT EXISTS (
    SELECT 1 FROM kontext k
    JOIN public.app_user_zusatzrolle z
      ON z.user_id = k.user_id AND z.zusatzrolle_code = 'admin'
    JOIN public.zusatzrolle r
      ON r.code = z.zusatzrolle_code AND r.aktiv
  ) AS ist_admin
),
kandidaten AS (
  SELECT rf.fachrecht_code, 'hauptrolle:' || k.hauptrolle_code AS quelle
  FROM kontext k
  JOIN public.hauptrolle_fachrecht rf
    ON rf.hauptrolle_code = k.hauptrolle_code

  UNION ALL

  SELECT rf.fachrecht_code, 'zusatzrolle:' || z.zusatzrolle_code
  FROM kontext k
  JOIN public.app_user_zusatzrolle z ON z.user_id = k.user_id
  JOIN public.zusatzrolle r
    ON r.code = z.zusatzrolle_code AND r.aktiv
  JOIN public.zusatzrolle_fachrecht rf
    ON rf.zusatzrolle_code = z.zusatzrolle_code
  WHERE z.zusatzrolle_code <> 'wertermittlung'
     OR k.hauptrolle_code IN ('mitglied', 'bauausschuss')

  UNION ALL

  SELECT rf.fachrecht_code, 'vereinsfunktion:' || f.schluessel
  FROM kontext k
  JOIN public.vereinsfunktion_besetzung b
    ON b.mitglied_id = k.mitglied_id
  JOIN public.vereinsfunktion f
    ON f.id = b.vereinsfunktion_id AND f.aktiv
  JOIN public.vereinsfunktion_fachrecht rf
    ON rf.vereinsfunktion_schluessel = f.schluessel
  WHERE b.gueltig_ab <= current_date
    AND (b.gueltig_bis IS NULL OR b.gueltig_bis >= current_date)

  UNION ALL

  SELECT o.fachrecht_code, 'individuelle_gewaehrung'
  FROM kontext k
  JOIN public.app_user_fachrecht_override o ON o.user_id = k.user_id
  WHERE o.entscheidung = 'grant'
),
quellenliste AS (
  SELECT k.fachrecht_code,
    array_agg(DISTINCT k.quelle ORDER BY k.quelle) AS alle_quellen
  FROM kandidaten k
  GROUP BY k.fachrecht_code
)
SELECT f.code, f.gruppe_code, f.titel,
  (
    EXISTS (SELECT 1 FROM kontext)
    AND f.aktiv
    AND q.fachrecht_code IS NOT NULL
    AND o.entscheidung IS DISTINCT FROM 'deny'
    AND (
      f.code NOT IN (
        'benutzer.lesen',
        'benutzer.verwalten',
        'berechtigungen.lesen',
        'berechtigungen.verwalten',
        'vereinsdaten.alle_lesen'
      )
      OR (SELECT ist_admin FROM admin_kontext)
    )
  ) AS erlaubt,
  COALESCE(o.entscheidung = 'deny', false) AS individuell_entzogen,
  COALESCE(q.alle_quellen, ARRAY[]::text[]) AS quellen
FROM public.fachrecht f
LEFT JOIN quellenliste q ON q.fachrecht_code = f.code
LEFT JOIN public.app_user_fachrecht_override o
  ON o.fachrecht_code = f.code
 AND o.user_id = (SELECT user_id FROM kontext)
ORDER BY f.gruppe_code, f.code
$function$
;
CREATE OR REPLACE FUNCTION public.ap02_list_user_access()
 RETURNS TABLE(user_id uuid, mitglied_id bigint, legacy_role text, hauptrolle_code text, zusatzrollen text[], anzahl_ausnahmen integer, ist_geschuetzt boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
BEGIN
  IF NOT public.ap02_has_effective_right('berechtigungen.lesen') THEN
    RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
    SELECT a.user_id, a.mitglied_id, a.role, coalesce(public.ap02_function_main_role(a.user_id), h.hauptrolle_code),
      ARRAY(SELECT z.zusatzrolle_code
            FROM public.app_user_zusatzrolle z
            WHERE z.user_id = a.user_id ORDER BY z.zusatzrolle_code),
      (SELECT count(*)::integer FROM public.app_user_fachrecht_override o
       WHERE o.user_id = a.user_id),
      EXISTS(SELECT 1 FROM public.protected_admin_identity p
             WHERE p.user_id = a.user_id)
    FROM public.app_user a
    LEFT JOIN public.app_user_hauptrolle h ON h.user_id = a.user_id
    ORDER BY a.created_at, a.user_id;
END
$function$
;
CREATE OR REPLACE FUNCTION public.ap02_pruefe_zusatzrolle()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF NEW.zusatzrolle_code='wertermittlung' AND NOT EXISTS (
    SELECT 1 FROM public.app_user_hauptrolle h
    WHERE h.user_id=NEW.user_id AND coalesce(public.ap02_function_main_role(NEW.user_id), h.hauptrolle_code) IN ('mitglied','bauausschuss')
  ) THEN
    RAISE EXCEPTION 'Wertermittlung erfordert Hauptrolle Mitglied oder Bauausschuss'
      USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END;
$function$
;
CREATE OR REPLACE FUNCTION public.ap02_assign_main_role(p_user_id uuid, p_hauptrolle text, p_grund text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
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
 IF public.ap02_function_main_role(p_user_id) IS NOT NULL THEN
  RAISE EXCEPTION 'Hauptrolle wird durch die aktuelle Vereinsfunktion festgelegt' USING ERRCODE='22023';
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
$function$
;

-- Serialize edits affecting the effective main role; no role-changing direct table write by ordinary function editors.
CREATE FUNCTION public.ap02_guard_function_role_write() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE target_role text;
BEGIN
 PERFORM pg_advisory_xact_lock(483027155);
 IF TG_TABLE_NAME='vereinsfunktion' THEN
   IF (TG_OP='INSERT' AND NEW.standard_hauptrolle_code IS NOT NULL)
     OR (TG_OP='UPDATE' AND NEW.standard_hauptrolle_code IS DISTINCT FROM OLD.standard_hauptrolle_code) THEN
      IF auth.uid() IS NOT NULL AND public.ap02_can_manage_rights() IS NOT TRUE THEN
        RAISE EXCEPTION 'Keine Berechtigung zur Zuordnung der Standardrolle' USING ERRCODE='42501';
      END IF;
   END IF;
   IF NEW.standard_hauptrolle_code IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.hauptrolle h WHERE h.code=NEW.standard_hauptrolle_code AND h.aktiv) THEN
      RAISE EXCEPTION 'Unbekannte oder inaktive Hauptrolle' USING ERRCODE='22023';
   END IF;
   IF NEW.aktiv THEN target_role:=NEW.standard_hauptrolle_code; END IF;
 ELSE
   SELECT standard_hauptrolle_code INTO target_role FROM public.vereinsfunktion WHERE id=NEW.vereinsfunktion_id AND aktiv;
 END IF;
 -- Appointment managers may not delegate non-system privileges they do not themselves possess.
 IF auth.uid() IS NOT NULL AND public.ap02_can_manage_rights() IS NOT TRUE AND EXISTS (
   SELECT 1 FROM public.hauptrolle_fachrecht r JOIN public.fachrecht f ON f.code=r.fachrecht_code AND f.aktiv
   WHERE r.hauptrolle_code=target_role AND r.fachrecht_code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
   AND NOT public.ap02_has_effective_right(r.fachrecht_code)
 ) THEN RAISE EXCEPTION 'Die Funktionsrolle enthält Rechte, die nicht delegiert werden dürfen.' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.ap02_guard_function_role_write() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER ap02_function_role_guard BEFORE INSERT OR UPDATE OF standard_hauptrolle_code,aktiv ON public.vereinsfunktion FOR EACH ROW EXECUTE FUNCTION public.ap02_guard_function_role_write();
CREATE TRIGGER ap02_function_assignment_role_guard BEFORE INSERT OR UPDATE OF gueltig_ab,gueltig_bis,mitglied_id,vereinsfunktion_id ON public.vereinsfunktion_besetzung FOR EACH ROW EXECUTE FUNCTION public.ap02_guard_function_role_write();

CREATE FUNCTION public.ap02_check_function_role_conflict() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 IF EXISTS (
 SELECT 1 FROM public.vereinsfunktion_besetzung a JOIN public.vereinsfunktion_besetzung b
 ON a.mitglied_id=b.mitglied_id AND a.id<b.id
 JOIN public.vereinsfunktion f ON f.id=a.vereinsfunktion_id AND f.aktiv
 JOIN public.vereinsfunktion g ON g.id=b.vereinsfunktion_id AND g.aktiv
 WHERE f.standard_hauptrolle_code<>g.standard_hauptrolle_code
 AND greatest(a.gueltig_ab,b.gueltig_ab,current_date)<=least(coalesce(a.gueltig_bis,'infinity'::date),coalesce(b.gueltig_bis,'infinity'::date))
 ) THEN RAISE EXCEPTION 'Ein Mitglied kann nicht gleichzeitig zwei unterschiedliche Standard-Hauptrollen aus Vereinsfunktionen erhalten.' USING ERRCODE='23514'; END IF;
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.ap02_check_function_role_conflict() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER ap02_function_role_conflict AFTER INSERT OR UPDATE OF standard_hauptrolle_code,aktiv ON public.vereinsfunktion FOR EACH STATEMENT EXECUTE FUNCTION public.ap02_check_function_role_conflict();
CREATE TRIGGER ap02_assignment_role_conflict AFTER INSERT OR UPDATE OF gueltig_ab,gueltig_bis,mitglied_id,vereinsfunktion_id ON public.vereinsfunktion_besetzung FOR EACH STATEMENT EXECUTE FUNCTION public.ap02_check_function_role_conflict();

CREATE FUNCTION public.ap02_list_function_main_roles() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public AS $$
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 RETURN jsonb_build_object('functions',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',bezeichnung,'role',standard_hauptrolle_code) ORDER BY bezeichnung,id) FROM public.vereinsfunktion),'[]'::jsonb),
 'roles',coalesce((SELECT jsonb_agg(jsonb_build_object('code',code,'title',titel) ORDER BY titel) FROM public.hauptrolle WHERE aktiv),'[]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.ap02_list_function_main_roles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ap02_list_function_main_roles() TO authenticated;

CREATE FUNCTION public.ap02_set_function_main_roles(p_changes jsonb) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public AS $$
DECLARE n integer;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 PERFORM pg_advisory_xact_lock(483027155);
 IF jsonb_typeof(p_changes) IS DISTINCT FROM 'array' OR jsonb_array_length(p_changes) NOT BETWEEN 1 AND 100 THEN
  RAISE EXCEPTION 'Ungültige Rollenliste' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(p_changes) e WHERE jsonb_typeof(e)<>'object' OR NOT (e ?& ARRAY['id','role','expected']) OR jsonb_typeof(e->'id')<>'number' OR jsonb_typeof(e->'role') NOT IN ('string','null') OR jsonb_typeof(e->'expected') NOT IN ('string','null')) THEN
  RAISE EXCEPTION 'Ungültige Rollenzuordnung' USING ERRCODE='22023'; END IF;
 IF (SELECT count(DISTINCT id) FROM jsonb_to_recordset(p_changes) AS c(id bigint,role text,expected text))<>jsonb_array_length(p_changes) THEN
  RAISE EXCEPTION 'Doppelte Funktion' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_to_recordset(p_changes) AS c(id bigint,role text,expected text) LEFT JOIN public.vereinsfunktion f ON f.id=c.id
 WHERE f.id IS NULL OR f.standard_hauptrolle_code IS DISTINCT FROM c.expected OR (c.role IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.hauptrolle h WHERE h.code=c.role AND h.aktiv))) THEN
  RAISE EXCEPTION 'Rollen wurden geändert oder sind ungültig. Bitte neu laden.' USING ERRCODE='40001'; END IF;
 UPDATE public.vereinsfunktion f SET standard_hauptrolle_code=c.role
 FROM jsonb_to_recordset(p_changes) AS c(id bigint,role text,expected text)
 WHERE f.id=c.id AND f.standard_hauptrolle_code IS DISTINCT FROM c.role;
 GET DIAGNOSTICS n=ROW_COUNT;
 RETURN n>0;
END $$;
REVOKE ALL ON FUNCTION public.ap02_set_function_main_roles(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ap02_set_function_main_roles(jsonb) TO authenticated;
