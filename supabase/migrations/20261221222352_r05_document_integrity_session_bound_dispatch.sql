BEGIN;
LOCK TABLE public.versandinstanz,public.fr209_mail_reservation IN SHARE ROW EXCLUSIVE MODE;
DO $gate$ BEGIN
 IF EXISTS(select 1 from public.versandinstanz where status='wird_versendet') OR EXISTS(select 1 from public.fr209_mail_reservation where state='reserved') THEN RAISE EXCEPTION 'R05 cutover blocked by running dispatch'; END IF;
END $gate$;
-- R05-B01 candidate: NOT applied; create a new migration via Supabase CLI before integration.
-- Baseline: installed Demo function checked 2026-12-21; preserve signature and ACL.
CREATE OR REPLACE FUNCTION public.create_vereinsdokument_fassung(
 p_dokumenttyp_code text, p_fassung text, p_gueltig_ab date,
 p_storage_path text, p_dateiname text, p_sha256 text
) RETURNS public.vereinsdokument_fassung
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog','public','pg_temp'
AS $function$
DECLARE
 v_latest public.vereinsdokument_fassung;
 v_result public.vereinsdokument_fassung;
 v_has_latest boolean;
 v_parts text[];
BEGIN
 IF auth.role() IS DISTINCT FROM 'service_role' AND
    (auth.uid() IS NULL OR public.fr212_actor_session_valid() IS NOT TRUE
     OR public.ap02_has_effective_right('vereinsunterlagen.verwalten') IS NOT TRUE) THEN
   RAISE EXCEPTION 'Keine Berechtigung für Vereinsdokumente' USING ERRCODE='42501';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.vereinsdokument_typ WHERE code=p_dokumenttyp_code) THEN
   RAISE EXCEPTION 'Unbekannter Vereinsdokumenttyp' USING ERRCODE='23503';
 END IF;
 v_parts := string_to_array(p_storage_path,'/');
 IF p_gueltig_ab IS NULL OR nullif(btrim(p_fassung),'') IS NULL
    OR nullif(btrim(p_dateiname),'') IS NULL OR p_sha256 IS NULL
    OR p_sha256 !~ '^[0-9a-f]{64}$' OR p_dateiname !~* '\.pdf$'
    OR cardinality(v_parts) IS DISTINCT FROM 4
    OR v_parts[1] IS DISTINCT FROM 'vereinsunterlagen'
    OR v_parts[2] IS DISTINCT FROM p_dokumenttyp_code
    OR v_parts[4] IS DISTINCT FROM p_dateiname
    OR EXISTS (SELECT 1 FROM unnest(v_parts) AS seg(s)
               WHERE btrim(s)='' OR s IN ('.','..') OR strpos(s,chr(92))>0) THEN
   RAISE EXCEPTION 'Ungültige Dokumentfassung' USING ERRCODE='23514';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(p_dokumenttyp_code,0));
 PERFORM 1 FROM public.vereinsdokument_fassung WHERE dokumenttyp_code=p_dokumenttyp_code FOR UPDATE;
 -- A registered PDF may not be missing; metadata is not proof of byte integrity.
 IF NOT EXISTS (SELECT 1 FROM storage.objects o
   WHERE o.bucket_id='vereinsregelwerke' AND o.name=p_storage_path
     AND o.metadata->>'mimetype'='application/pdf') THEN
   RAISE EXCEPTION 'PDF-Speicherobjekt fehlt oder ist keine PDF' USING ERRCODE='23514';
 END IF;
 -- Retry after lost HTTP response: return only the identical version.
 SELECT * INTO v_result FROM public.vereinsdokument_fassung
 WHERE dokumenttyp_code=p_dokumenttyp_code AND fassung=p_fassung;
 IF FOUND THEN
   IF v_result.gueltig_ab IS NOT DISTINCT FROM p_gueltig_ab
      AND v_result.storage_path IS NOT DISTINCT FROM p_storage_path
      AND v_result.dateiname IS NOT DISTINCT FROM p_dateiname
      AND v_result.sha256 IS NOT DISTINCT FROM p_sha256 THEN RETURN v_result; END IF;
   RAISE EXCEPTION 'Fassung existiert mit abweichenden Metadaten' USING ERRCODE='23505';
 END IF;
 IF EXISTS (SELECT 1 FROM public.vereinsdokument_fassung WHERE storage_path=p_storage_path) THEN
   RAISE EXCEPTION 'PDF ist bereits einer Fassung zugeordnet' USING ERRCODE='23505';
 END IF;
 SELECT * INTO v_latest FROM public.vereinsdokument_fassung
 WHERE dokumenttyp_code=p_dokumenttyp_code ORDER BY gueltig_ab DESC LIMIT 1;
 v_has_latest:=found;
 IF v_has_latest AND p_gueltig_ab<=v_latest.gueltig_ab THEN
   RAISE EXCEPTION 'Eine Nachfolgefassung muss nach der zeitlich letzten Fassung beginnen' USING ERRCODE='23514';
 END IF;
 IF v_has_latest AND v_latest.gueltig_bis IS NULL THEN
   UPDATE public.vereinsdokument_fassung SET gueltig_bis=p_gueltig_ab-1 WHERE id=v_latest.id;
 END IF;
 INSERT INTO public.vereinsdokument_fassung(dokumenttyp_code,fassung,gueltig_ab,storage_path,dateiname,sha256)
 VALUES(p_dokumenttyp_code,p_fassung,p_gueltig_ab,p_storage_path,p_dateiname,p_sha256) RETURNING * INTO v_result;
 RETURN v_result;
END $function$;
REVOKE ALL ON FUNCTION public.create_vereinsdokument_fassung(text,text,date,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_vereinsdokument_fassung(text,text,date,text,text,text) TO authenticated,service_role;

-- C01 
-- Candidate only. Coordinated Edge + DB cutover; not applied.
-- Existing three-argument function remains internal for backward implementation reuse.
CREATE FUNCTION public.fr209_reserve_contract_mail(
  p_dispatch bigint, p_recipient bigint, p_actor uuid, p_session uuid
) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
BEGIN
  -- Same verified-session barrier used by serial mail before reservation.
  PERFORM public.fr213_bind_serial_actor(p_actor, p_session);
  RETURN public.fr209_reserve_contract_mail(p_dispatch, p_recipient, p_actor);
END;
$function$;
REVOKE ALL ON FUNCTION public.fr209_reserve_contract_mail(bigint,bigint,uuid,uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fr209_reserve_contract_mail(bigint,bigint,uuid,uuid)
  TO service_role;
REVOKE ALL ON FUNCTION public.fr209_reserve_contract_mail(bigint,bigint,uuid)
  FROM PUBLIC, anon, authenticated, service_role;
CREATE FUNCTION public.fr209_reserve_club_mail(
  p_member bigint, p_versions bigint[], p_actor uuid, p_email text, p_session uuid
) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
BEGIN
  PERFORM public.fr213_bind_serial_actor(p_actor, p_session);
  RETURN public.fr209_reserve_club_mail(p_member, p_versions, p_actor, p_email);
END;
$function$;
REVOKE ALL ON FUNCTION public.fr209_reserve_club_mail(bigint,bigint[],uuid,text,uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fr209_reserve_club_mail(bigint,bigint[],uuid,text,uuid)
  TO service_role;
REVOKE ALL ON FUNCTION public.fr209_reserve_club_mail(bigint,bigint[],uuid,text)
  FROM PUBLIC, anon, authenticated, service_role;
COMMIT;
