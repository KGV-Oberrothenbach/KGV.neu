-- RB01: copy former mapped defaults before switching the effective rights source.
-- Keep legacy tables temporarily for older installed clients and auth deletion/restore.
CREATE TEMP TABLE rb01_before ON COMMIT DROP AS
 SELECT a.user_id,r.code,r.erlaubt FROM public.app_user a CROSS JOIN LATERAL public.ap02_calculate_user_rights(a.user_id) r;
INSERT INTO public.vereinsfunktion_fachrecht(vereinsfunktion_schluessel,fachrecht_code)
 SELECT f.schluessel,r.fachrecht_code FROM public.vereinsfunktion f JOIN public.hauptrolle_fachrecht r ON r.hauptrolle_code=f.standard_hauptrolle_code ON CONFLICT DO NOTHING;
INSERT INTO public.vereinsfunktion_fachrecht(vereinsfunktion_schluessel,fachrecht_code)
 SELECT f.schluessel,r.fachrecht_code FROM public.vereinsfunktion f JOIN public.hauptrolle_fachrecht r ON r.hauptrolle_code='mitglied' WHERE f.standard_hauptrolle_code IS NULL ON CONFLICT DO NOTHING;
CREATE OR REPLACE FUNCTION public.ap02_calculate_user_rights(p_user_id uuid)
 RETURNS TABLE(code text, gruppe text, titel text, erlaubt boolean, individuell_entzogen boolean, quellen text[])
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
WITH kontext AS (
  SELECT u.user_id, u.mitglied_id, hr.code AS hauptrolle_code, EXISTS (SELECT 1 FROM public.vereinsfunktion_besetzung b JOIN public.vereinsfunktion vf ON vf.id=b.vereinsfunktion_id AND vf.aktiv WHERE b.mitglied_id=u.mitglied_id AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date)) AS hat_funktion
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
  WHERE NOT k.hat_funktion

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
CREATE OR REPLACE FUNCTION public.ap02_guard_function_role_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE target_function text;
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
   IF NEW.aktiv THEN target_function:=NEW.schluessel; END IF;
 ELSE
   SELECT schluessel INTO target_function FROM public.vereinsfunktion WHERE id=NEW.vereinsfunktion_id AND aktiv;
 END IF;
 -- Appointment managers may not delegate non-system privileges they do not themselves possess.
 IF auth.uid() IS NOT NULL AND public.ap02_can_manage_rights() IS NOT TRUE AND EXISTS (
   SELECT 1 FROM public.vereinsfunktion_fachrecht r JOIN public.fachrecht f ON f.code=r.fachrecht_code AND f.aktiv
   WHERE r.vereinsfunktion_schluessel=target_function AND r.fachrecht_code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
   AND NOT public.ap02_has_effective_right(r.fachrecht_code)
 ) THEN RAISE EXCEPTION 'Die Funktionsrolle enthält Rechte, die nicht delegiert werden dürfen.' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $function$
;
-- Manual main roles without a function cease to be role assignments. Preserve current effective access via individual exceptions.
UPDATE public.app_user_hauptrolle SET hauptrolle_code='mitglied' WHERE hauptrolle_code<>'mitglied';
INSERT INTO public.app_user_fachrecht_override(user_id,fachrecht_code,entscheidung,grund)
 SELECT b.user_id,b.code,CASE WHEN b.erlaubt THEN 'grant' ELSE 'deny' END,'RB01: Übernahme bestehender individueller Berechtigungen'
 FROM rb01_before b JOIN LATERAL public.ap02_calculate_user_rights(b.user_id) a ON a.code=b.code
 WHERE b.erlaubt IS DISTINCT FROM a.erlaubt
 AND b.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 ON CONFLICT (user_id,fachrecht_code) DO NOTHING;
-- No privileges may be widened or removed by the migration itself.
DO $$ BEGIN IF EXISTS(SELECT 1 FROM rb01_before b JOIN LATERAL public.ap02_calculate_user_rights(b.user_id) a ON a.code=b.code WHERE a.erlaubt IS DISTINCT FROM b.erlaubt) THEN RAISE EXCEPTION 'RB01: effektive Rechte unterscheiden sich vor/nach der Migration'; END IF; END $$;
CREATE OR REPLACE FUNCTION public.ap02_list_function_defaults()
RETURNS TABLE(rollentyp text,rollencode text,rollentitel text,code text,gruppe text,titel text,erlaubt boolean,editierbar boolean)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'pg_catalog','public' AS $$
BEGIN
 IF auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE OR public.ap02_has_effective_right('berechtigungen.lesen') IS NOT TRUE THEN RAISE EXCEPTION 'Keine Berechtigung' USING ERRCODE='42501'; END IF;
 RETURN QUERY SELECT 'verein'::text,v.schluessel,v.bezeichnung,f.code,f.gruppe_code,f.titel,
 EXISTS(SELECT 1 FROM public.vereinsfunktion_fachrecht r WHERE r.vereinsfunktion_schluessel=v.schluessel AND r.fachrecht_code=f.code),
 v.aktiv AND f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 FROM public.vereinsfunktion v CROSS JOIN public.fachrecht f WHERE v.aktiv
 UNION ALL SELECT 'mitglied','mitglied','Mitglied (ohne Funktion)',f.code,f.gruppe_code,f.titel,
 EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht r WHERE r.hauptrolle_code='mitglied' AND r.fachrecht_code=f.code),
 f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen') FROM public.fachrecht f
 UNION ALL SELECT 'zusatzrolle',z.code,z.titel,f.code,f.gruppe_code,f.titel,
 EXISTS(SELECT 1 FROM public.zusatzrolle_fachrecht r WHERE r.zusatzrolle_code=z.code AND r.fachrecht_code=f.code),
 z.aktiv AND f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen') FROM public.zusatzrolle z CROSS JOIN public.fachrecht f WHERE z.aktiv;
END $$;
CREATE OR REPLACE FUNCTION public.ap02_set_function_defaults(p_changes jsonb) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog','public' AS $$
DECLARE c record; before_value boolean; n integer:=0;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN RAISE EXCEPTION 'Keine Berechtigung' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_changes) IS DISTINCT FROM 'array' OR jsonb_array_length(p_changes) NOT BETWEEN 1 AND 10000 THEN RAISE EXCEPTION 'Ungültige Änderungsliste'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_to_recordset(p_changes) t(rollentyp text,rollencode text,fachrecht text,erlaubt boolean,erwartet boolean) GROUP BY rollentyp,rollencode,fachrecht HAVING count(*)>1) THEN RAISE EXCEPTION 'Doppelte Matrixzelle'; END IF;
 PERFORM pg_advisory_xact_lock(483027155);
 IF public.ap02_can_manage_rights() IS NOT TRUE THEN RAISE EXCEPTION 'Keine Berechtigung' USING ERRCODE='42501'; END IF;
 FOR c IN SELECT * FROM jsonb_to_recordset(p_changes) t(rollentyp text,rollencode text,fachrecht text,erlaubt boolean,erwartet boolean) ORDER BY 1,2,3 LOOP
  IF c.erlaubt IS NULL OR c.erwartet IS NULL OR c.fachrecht IS NULL OR c.rollencode IS NULL OR c.rollentyp IS NULL OR NOT EXISTS(SELECT 1 FROM public.fachrecht f WHERE f.code=c.fachrecht AND f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')) THEN RAISE EXCEPTION 'Ungültiges oder geschütztes Recht'; END IF;
  IF c.rollentyp='verein' THEN
   PERFORM 1 FROM public.vereinsfunktion WHERE schluessel=c.rollencode AND aktiv FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Unbekannte Funktion'; END IF;
   SELECT EXISTS(SELECT 1 FROM public.vereinsfunktion_fachrecht r WHERE r.vereinsfunktion_schluessel=c.rollencode AND r.fachrecht_code=c.fachrecht) INTO before_value;
  ELSIF c.rollentyp='mitglied' AND c.rollencode='mitglied' THEN
   PERFORM 1 FROM public.hauptrolle WHERE code='mitglied' AND aktiv FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Mitgliedsstandard fehlt'; END IF;
   SELECT EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht r WHERE r.hauptrolle_code='mitglied' AND r.fachrecht_code=c.fachrecht) INTO before_value;
  ELSIF c.rollentyp='zusatzrolle' THEN
   PERFORM 1 FROM public.zusatzrolle WHERE code=c.rollencode AND aktiv FOR UPDATE; IF NOT FOUND THEN RAISE EXCEPTION 'Unbekannte Zusatzrolle'; END IF;
   SELECT EXISTS(SELECT 1 FROM public.zusatzrolle_fachrecht r WHERE r.zusatzrolle_code=c.rollencode AND r.fachrecht_code=c.fachrecht) INTO before_value;
  ELSE RAISE EXCEPTION 'Unbekannte Standardart'; END IF;
  IF before_value IS DISTINCT FROM c.erwartet THEN RAISE EXCEPTION 'Zwischenzeitlich geändert, bitte neu laden'; END IF;
  IF before_value=c.erlaubt THEN CONTINUE; END IF;
  IF c.rollentyp='verein' THEN
   IF c.erlaubt THEN INSERT INTO public.vereinsfunktion_fachrecht VALUES(c.rollencode,c.fachrecht); ELSE DELETE FROM public.vereinsfunktion_fachrecht WHERE vereinsfunktion_schluessel=c.rollencode AND fachrecht_code=c.fachrecht; END IF;
  ELSIF c.rollentyp='mitglied' THEN
   IF c.erlaubt THEN INSERT INTO public.hauptrolle_fachrecht(hauptrolle_code,fachrecht_code) VALUES('mitglied',c.fachrecht); ELSE DELETE FROM public.hauptrolle_fachrecht WHERE hauptrolle_code='mitglied' AND fachrecht_code=c.fachrecht; END IF;
  ELSE
   IF c.erlaubt THEN INSERT INTO public.zusatzrolle_fachrecht(zusatzrolle_code,fachrecht_code) VALUES(c.rollencode,c.fachrecht); ELSE DELETE FROM public.zusatzrolle_fachrecht WHERE zusatzrolle_code=c.rollencode AND fachrecht_code=c.fachrecht; END IF;
  END IF;
  n:=n+1;
 END LOOP;
 RETURN n;
END $$;
CREATE OR REPLACE FUNCTION public.ap02_save_user_rights(p_user_id uuid,p_overrides jsonb,p_extras jsonb,p_grund text) RETURNS integer
LANGUAGE plpgsql SET search_path TO 'pg_catalog','public' AS $$
DECLARE c record; n integer:=0;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN RAISE EXCEPTION 'Keine Berechtigung' USING ERRCODE='42501'; END IF;
 IF length(btrim(coalesce(p_grund,''))) NOT BETWEEN 3 AND 250 OR jsonb_typeof(p_overrides) IS DISTINCT FROM 'array' OR jsonb_typeof(p_extras) IS DISTINCT FROM 'array' OR jsonb_array_length(p_overrides)>55 OR jsonb_array_length(p_extras)>2 THEN RAISE EXCEPTION 'Ungültige Änderungsliste'; END IF;
 IF EXISTS(SELECT 1 FROM jsonb_to_recordset(p_overrides) t(code text,decision text) GROUP BY code HAVING count(*)>1) OR EXISTS(SELECT 1 FROM jsonb_to_recordset(p_extras) t(code text,active boolean) GROUP BY code HAVING count(*)>1) THEN RAISE EXCEPTION 'Doppelte Änderung'; END IF;
 FOR c IN SELECT * FROM jsonb_to_recordset(p_overrides) t(code text,decision text) ORDER BY code LOOP
  IF public.ap02_set_permission_override(p_user_id,c.code,c.decision,p_grund) THEN n:=n+1; END IF;
 END LOOP;
 FOR c IN SELECT * FROM jsonb_to_recordset(p_extras) t(code text,active boolean) ORDER BY (code='admin'),code LOOP
  IF public.ap02_set_additional_role(p_user_id,c.code,c.active,p_grund) THEN n:=n+1; END IF;
 END LOOP;
 RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.ap02_list_function_defaults(),public.ap02_set_function_defaults(jsonb),public.ap02_save_user_rights(uuid,jsonb,jsonb,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.ap02_list_function_defaults(),public.ap02_set_function_defaults(jsonb),public.ap02_save_user_rights(uuid,jsonb,jsonb,text) TO authenticated;
-- Prevent old mapping mutation from changing the authoritative model after cutover.
REVOKE EXECUTE ON FUNCTION public.ap02_set_function_main_roles(jsonb) FROM PUBLIC,anon,authenticated;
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
    SELECT a.user_id, a.mitglied_id, a.role, coalesce((SELECT string_agg(DISTINCT vf.schluessel, ',' ORDER BY vf.schluessel) FROM public.vereinsfunktion_besetzung b JOIN public.vereinsfunktion vf ON vf.id=b.vereinsfunktion_id AND vf.aktiv WHERE b.mitglied_id=a.mitglied_id AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date)), h.hauptrolle_code),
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
REVOKE EXECUTE ON FUNCTION public.ap02_assign_main_role(uuid,text,text) FROM PUBLIC,anon,authenticated;
