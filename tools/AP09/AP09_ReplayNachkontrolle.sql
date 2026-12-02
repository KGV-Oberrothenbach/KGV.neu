\echo AP09STEP_POSTCHECK_COUNTS
DO $check$
BEGIN
 IF (SELECT count(*) FROM public.mitglied)<>97 OR (SELECT count(*) FROM auth.users)<>12
 OR (SELECT count(*) FROM public.app_user)<>11 OR (SELECT count(*) FROM public.parzelle)<>80
 OR (SELECT count(*) FROM public.zaehler)<>112 OR (SELECT count(*) FROM public.dokument)<>4
 OR (SELECT count(*) FROM public.zaehler_ablesung WHERE foto_drive_file_id LIKE 'AP09-SYNTHETIC-PHOTO-%')<>221
 OR (SELECT count(*) FROM public.zaehler_ablesung)<>221
 OR (SELECT count(*) FROM public.app_user_hauptrolle)<>11
 OR (SELECT count(*) FROM public.app_user_zusatzrolle WHERE zusatzrolle_code='admin')<>1
 OR (SELECT count(*) FROM public.protected_admin_identity)<>1
 OR (SELECT count(*) FROM public.app_user WHERE permission_grants=524288 AND permission_revocations=224288)<>2
 OR (SELECT count(*) FROM public.app_user WHERE permission_grants=4288 AND permission_revocations=0)<>1
 OR (SELECT count(*) FROM public.vereinsfunktion_besetzung b JOIN public.vereinsfunktion f ON f.id=b.vereinsfunktion_id WHERE f.schluessel='bauausschuss' AND f.aktiv AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date))<>3
 OR (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv AND (template_key,version) IN (('pachtvertrag','v11'),('wartungsvertrag','v3'),('wartungsvertrag-verlaengerung','v3'),('mitgliedsantrag','v5')))<>4
 OR NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key='mitgliedsantrag' AND version='v6' AND status='published' AND NOT aktiv)
 OR EXISTS(SELECT 1 FROM (VALUES (1,'vorstand'),(2,'mitglied'),(3,'mitglied'),(4,'vorstand'),(5,'mitglied'),(6,'vorstand_schriftfuehrer'),(7,'mitglied'),(8,'vorstand'),(9,'vorstand'),(10,'vorstand_kassenwart'),(11,'bauausschuss')) p(i,r)
 LEFT JOIN public.app_user_hauptrolle h ON h.user_id=('00000000-0000-4000-8000-'||lpad(p.i::text,12,'0'))::uuid WHERE h.hauptrolle_code IS DISTINCT FROM p.r)
 THEN RAISE EXCEPTION 'AP09 synthetic postcheck mismatch'; END IF;
END $check$;
SELECT 'AP09_REPLAY_COUNTS_OK';
SELECT 'AP09RIGHT_A'||lpad(right(u.user_id::text,2),2,'0')||'_'||h.hauptrolle_code||'_'||count(r.code)||'_'||count(*) FILTER(WHERE r.erlaubt)
FROM public.app_user u JOIN public.app_user_hauptrolle h ON h.user_id=u.user_id
CROSS JOIN LATERAL public.ap02_calculate_user_rights(u.user_id) r
GROUP BY u.user_id,h.hauptrolle_code ORDER BY u.user_id;
\echo AP09STEP_RIGHT_CODES
SELECT 'AP09CODES_A'||lpad(right(u.user_id::text,2),2,'0')||'|'||
 coalesce(string_agg(r.code,',' ORDER BY r.code) FILTER(WHERE r.erlaubt),'')
FROM public.app_user u
CROSS JOIN LATERAL public.ap02_calculate_user_rights(u.user_id) r
GROUP BY u.user_id ORDER BY u.user_id;
