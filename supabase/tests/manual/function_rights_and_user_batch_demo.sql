BEGIN;
DO $qa$
DECLARE actor uuid; sess uuid; cell record; n int; audit_before bigint;
BEGIN
 SELECT s.user_id,s.id INTO STRICT actor,sess FROM auth.sessions s WHERE (s.not_after IS NULL OR s.not_after>now()) AND public.ap02_user_has_effective_right(s.user_id,'berechtigungen.verwalten') ORDER BY s.id LIMIT 1;
 PERFORM set_config('request.jwt.claim.sub',actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor,'session_id',sess,'role','authenticated')::text,true);
 SELECT * INTO STRICT cell FROM public.ap02_list_function_defaults() WHERE rollentyp='verein' AND editierbar LIMIT 1;
 SELECT count(*) INTO audit_before FROM public.berechtigungs_audit;
 n:=public.ap02_set_function_defaults(jsonb_build_array(jsonb_build_object('rollentyp',cell.rollentyp,'rollencode',cell.rollencode,'fachrecht',cell.code,'erlaubt',not cell.erlaubt,'erwartet',cell.erlaubt)));
 IF n<>1 THEN RAISE EXCEPTION 'save failed'; END IF;
 IF (SELECT count(*) FROM public.berechtigungs_audit)<>audit_before THEN RAISE EXCEPTION 'unexpected audit'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.ap02_list_function_defaults() r WHERE r.rollentyp=cell.rollentyp AND r.rollencode=cell.rollencode AND r.code=cell.code AND r.erlaubt=NOT cell.erlaubt) THEN RAISE EXCEPTION 'rights did not change'; END IF;
 IF public.ap02_save_user_rights(actor,'[]','[]','RB01 test')<>0 THEN RAISE EXCEPTION 'empty batch failed'; END IF;
 SELECT count(*) INTO audit_before FROM public.berechtigungs_audit;
 n:=public.ap02_save_user_rights(actor,jsonb_build_array(jsonb_build_object('code',cell.code,'decision',CASE WHEN EXISTS(SELECT 1 FROM public.app_user_fachrecht_override WHERE user_id=actor AND fachrecht_code=cell.code AND entscheidung='deny') THEN 'inherit' ELSE 'deny' END)),'[]','RB01 test');
 IF n<>1 OR (SELECT count(*) FROM public.berechtigungs_audit)<>audit_before+1 THEN RAISE EXCEPTION 'individual batch audit failed'; END IF;
 PERFORM set_config('request.jwt.claim.sub','',true); PERFORM set_config('request.jwt.claims','{}',true);
 BEGIN PERFORM public.ap02_list_function_defaults(); RAISE EXCEPTION 'anonymous accepted'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $qa$;
ROLLBACK;
SELECT 'PASS' status;
