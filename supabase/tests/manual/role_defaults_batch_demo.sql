-- Demo only. Every role mutation and audit row is rolled back.
BEGIN;
DO $test$
DECLARE
 v_actor uuid; v_session uuid; a record; b record; changes jsonb; before_audit bigint; after_audit bigint; result integer;
BEGIN
 -- Use a valid demo administrator session; never expose or copy credentials.
 SELECT s.user_id,s.id INTO STRICT v_actor,v_session FROM auth.sessions s
 WHERE (s.not_after IS NULL OR s.not_after>now())
 AND EXISTS(SELECT 1 FROM public.ap02_calculate_user_rights(s.user_id) r WHERE r.erlaubt AND r.code='berechtigungen.verwalten')
 ORDER BY s.id LIMIT 1;
 PERFORM set_config('request.jwt.claim.sub',v_actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',v_actor,'session_id',v_session,'role','authenticated')::text,true);

 SELECT f.code,EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht h WHERE h.hauptrolle_code='vorstand' AND h.fachrecht_code=f.code) allowed
 INTO STRICT a FROM public.fachrecht f WHERE f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 ORDER BY f.code LIMIT 1;
 SELECT f.code,EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht h WHERE h.hauptrolle_code='vorstand' AND h.fachrecht_code=f.code) allowed
 INTO STRICT b FROM public.fachrecht f WHERE f.aktiv AND f.code NOT IN ('benutzer.lesen','benutzer.verwalten','berechtigungen.lesen','berechtigungen.verwalten','vereinsdaten.alle_lesen')
 ORDER BY f.code OFFSET 1 LIMIT 1;
 changes:=jsonb_build_array(
  jsonb_build_object('rollentyp','hauptrolle','rollencode','vorstand','fachrecht',a.code,'erlaubt',NOT a.allowed,'erwartet',a.allowed),
  jsonb_build_object('rollentyp','hauptrolle','rollencode','vorstand','fachrecht',b.code,'erlaubt',NOT b.allowed,'erwartet',b.allowed));
 SELECT count(*) INTO before_audit FROM public.berechtigungs_audit WHERE aktion='rollenstandard_geaendert' AND zielschluessel='vorstand' AND nachher->>'grund'='QA Sammelspeicherung';
 result:=public.ap02_set_role_defaults(changes,'QA Sammelspeicherung');
 IF result<>2 THEN RAISE EXCEPTION 'Batch count mismatch'; END IF;
 IF EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht WHERE hauptrolle_code='vorstand' AND fachrecht_code=a.code) IS DISTINCT FROM NOT a.allowed
 OR EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht WHERE hauptrolle_code='vorstand' AND fachrecht_code=b.code) IS DISTINCT FROM NOT b.allowed THEN RAISE EXCEPTION 'Batch save failed'; END IF;
 SELECT count(*) INTO after_audit FROM public.berechtigungs_audit WHERE aktion='rollenstandard_geaendert' AND zielschluessel='vorstand' AND nachher->>'grund'='QA Sammelspeicherung';
 IF after_audit<>before_audit+2 THEN RAISE EXCEPTION 'Audit mismatch'; END IF;
 -- First cell is valid, second is stale. The entire batch must roll back.
 BEGIN
  PERFORM public.ap02_set_role_defaults(jsonb_build_array(
   jsonb_build_object('rollentyp','hauptrolle','rollencode','vorstand','fachrecht',a.code,'erlaubt',a.allowed,'erwartet',NOT a.allowed),
   jsonb_build_object('rollentyp','hauptrolle','rollencode','vorstand','fachrecht',b.code,'erlaubt',NOT b.allowed,'erwartet',b.allowed)),'QA veraltet');
  RAISE EXCEPTION 'Stale change unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.hauptrolle_fachrecht WHERE hauptrolle_code='vorstand' AND fachrecht_code=a.code) IS DISTINCT FROM NOT a.allowed
 OR EXISTS(SELECT 1 FROM public.berechtigungs_audit WHERE nachher->>'grund'='QA veraltet') THEN RAISE EXCEPTION 'Partial commit'; END IF;
 BEGIN
  PERFORM public.ap02_set_role_defaults(jsonb_build_array(changes->0,changes->0),'QA doppelt');
  RAISE EXCEPTION 'Duplicate unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '22023' THEN NULL; END;
 BEGIN
  PERFORM public.ap02_set_role_defaults(jsonb_build_array(jsonb_build_object('rollentyp','hauptrolle','rollencode','vorstand','fachrecht','berechtigungen.verwalten','erlaubt',true,'erwartet',false)),'QA geschuetzt');
  RAISE EXCEPTION 'Protected right unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 PERFORM set_config('request.jwt.claims','{}',true);
 BEGIN
  PERFORM public.ap02_set_role_defaults(changes,'QA anonym');
  RAISE EXCEPTION 'Unauthorized save unexpectedly accepted';
 EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
END
$test$;
ROLLBACK;
SELECT 'PASS' AS status;
