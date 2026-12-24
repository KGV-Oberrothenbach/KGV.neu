BEGIN;
DO $qa$
DECLARE actor uuid; sess uuid; f record; g record; changes jsonb; audit_before bigint;
BEGIN
 SELECT s.user_id,s.id INTO STRICT actor,sess FROM auth.sessions s WHERE (s.not_after IS NULL OR s.not_after>now()) AND public.ap02_user_has_effective_right(s.user_id,'berechtigungen.verwalten') ORDER BY s.id LIMIT 1;
 PERFORM set_config('request.jwt.claim.sub',actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor,'session_id',sess,'role','authenticated')::text,true);
 SELECT id,standard_hauptrolle_code INTO STRICT f FROM public.vereinsfunktion WHERE schluessel='bauausschuss';
 SELECT id,standard_hauptrolle_code INTO STRICT g FROM public.vereinsfunktion WHERE schluessel='kassenwart';
 SELECT count(*) INTO audit_before FROM public.berechtigungs_audit;
 IF jsonb_array_length(public.ap02_list_function_main_roles()->'functions')<5 THEN RAISE EXCEPTION 'list failed'; END IF;
 changes:=jsonb_build_array(jsonb_build_object('id',f.id,'role','mitglied','expected',f.standard_hauptrolle_code),jsonb_build_object('id',g.id,'role','vorstand','expected',g.standard_hauptrolle_code));
 IF public.ap02_set_function_main_roles(changes) IS NOT TRUE THEN RAISE EXCEPTION 'batch failed'; END IF;
 IF (SELECT standard_hauptrolle_code FROM public.vereinsfunktion WHERE id=f.id)<>'mitglied' OR (SELECT standard_hauptrolle_code FROM public.vereinsfunktion WHERE id=g.id)<>'vorstand' THEN RAISE EXCEPTION 'batch not applied'; END IF;
 IF (SELECT count(*) FROM public.berechtigungs_audit)<>audit_before THEN RAISE EXCEPTION 'unexpected dedicated audit row'; END IF;
 BEGIN PERFORM public.ap02_set_function_main_roles(changes); RAISE EXCEPTION 'stale accepted'; EXCEPTION WHEN serialization_failure THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','',true); PERFORM set_config('request.jwt.claims','{}',true);
 BEGIN PERFORM public.ap02_set_function_main_roles(changes); RAISE EXCEPTION 'anonymous accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $qa$;
ROLLBACK;
SELECT 'PASS' status;
