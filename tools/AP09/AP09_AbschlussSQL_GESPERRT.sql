-- Ausführung ausschließlich nach vollständiger Freigabe im nächsten Chat.
BEGIN;
LOCK TABLE public.app_user, public.app_user_hauptrolle, public.app_user_zusatzrolle,
 public.app_user_fachrecht_override, public.vereinsfunktion,
 public.vereinsfunktion_besetzung IN SHARE ROW EXCLUSIVE MODE;
DO $ap09$
DECLARE
 v_target uuid;
 v_candidates integer;
 v_before text;
 v_updated integer;
BEGIN
 IF (SELECT count(*) FROM supabase_migrations.schema_migrations)<>317
 OR (SELECT max(version) FROM supabase_migrations.schema_migrations)<>'20261201171512'
 OR (SELECT md5(string_agg(version,',' ORDER BY version)) FROM supabase_migrations.schema_migrations)<>'f89a4fbd4c0f5476cc364d13e4af90e5'
 OR (SELECT count(*) FROM public.app_user)<>11
 OR (SELECT count(*) FROM public.app_user_hauptrolle)<>11
 OR (SELECT count(*) FROM public.protected_admin_identity)<>1
 OR (SELECT count(*) FROM public.app_user_zusatzrolle WHERE zusatzrolle_code='admin')<>1
 OR EXISTS(SELECT 1 FROM public.app_user_fachrecht_override)
 OR (SELECT md5(string_agg(concat_ws('|',user_id,mitglied_id,role,permission_grants,permission_revocations,is_protected),';' ORDER BY user_id)) FROM public.app_user)<>'ad25fb3672904b38c756227817a2bca6'
 THEN RAISE EXCEPTION 'AP09 Rollen-Ausgangszustand abweichend' USING ERRCODE='55000'; END IF;
 SELECT count(*) INTO v_candidates
 FROM public.app_user a JOIN public.mitglied m ON m.id=a.mitglied_id AND m.auth_user_id=a.user_id
 WHERE md5(a.user_id::text)='21b07f13871439e1048a226f1e1a3fd6'
 AND a.role='vorstand' AND NOT a.is_protected AND a.permission_grants=0 AND a.permission_revocations=0
 AND m.aufnahme_status='aufgenommen' AND m.mitglied_ende IS NULL
 AND EXISTS(SELECT 1 FROM public.vereinsfunktion_besetzung b JOIN public.vereinsfunktion f ON f.id=b.vereinsfunktion_id AND f.aktiv
   WHERE b.mitglied_id=m.id AND f.schluessel='bauausschuss' AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date))
 AND NOT EXISTS(SELECT 1 FROM public.vereinsfunktion_besetzung b JOIN public.vereinsfunktion f ON f.id=b.vereinsfunktion_id AND f.aktiv
   WHERE b.mitglied_id=m.id AND f.schluessel IN ('vorsitz_1','vorsitz_2','vertreter','vorstandsvorsitzender','kassenwart','schriftfuehrer','schriftführer') AND b.gueltig_ab<=current_date AND (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date));
 IF v_candidates<>1 THEN RAISE EXCEPTION 'AP09 Bauausschuss-Bindung nicht eindeutig' USING ERRCODE='55000'; END IF;
 SELECT user_id INTO STRICT v_target FROM public.app_user WHERE md5(user_id::text)='21b07f13871439e1048a226f1e1a3fd6';
 SELECT hauptrolle_code INTO STRICT v_before FROM public.app_user_hauptrolle WHERE user_id=v_target;
 IF v_before NOT IN ('vorstand','bauausschuss') THEN RAISE EXCEPTION 'AP09 unerwartete Hauptrolle' USING ERRCODE='55000'; END IF;
 IF EXISTS(SELECT 1 FROM public.app_user_zusatzrolle WHERE user_id=v_target) THEN RAISE EXCEPTION 'AP09 unerwartete Zusatzrolle' USING ERRCODE='55000'; END IF;
 IF v_before='vorstand' THEN
   UPDATE public.app_user_hauptrolle SET hauptrolle_code='bauausschuss',gesetzt_am=now(),gesetzt_von=NULL
    WHERE user_id=v_target AND hauptrolle_code='vorstand';
   GET DIAGNOSTICS v_updated=ROW_COUNT;
   IF v_updated<>1 THEN RAISE EXCEPTION 'AP09 Rollenwechsel nicht eindeutig'; END IF;
   INSERT INTO public.berechtigungs_audit(akteur,aktion,zieltyp,zielschluessel,vorher,nachher,herkunft)
   VALUES(NULL,'hauptrolle_bestand_migriert','app_user',v_target::text,
     jsonb_build_object('hauptrolle','vorstand'),jsonb_build_object('hauptrolle','bauausschuss','grund','AP09 bestaetigte Bauausschuss-Zuordnung statt Legacy-Vorstand-Fallback'),'ap09');
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.app_user_hauptrolle WHERE user_id=v_target AND hauptrolle_code='bauausschuss')
 OR (SELECT count(*) FROM public.ap02_calculate_user_rights(v_target))<>55
 OR NOT EXISTS(SELECT 1 FROM public.ap02_calculate_user_rights(v_target) WHERE code='begehung.verwalten' AND erlaubt)
 OR NOT EXISTS(SELECT 1 FROM public.ap02_calculate_user_rights(v_target) WHERE code='parzelle.lesen' AND erlaubt)
 OR EXISTS(SELECT 1 FROM public.ap02_calculate_user_rights(v_target) WHERE erlaubt AND code NOT IN ('begehung.verwalten','parzelle.lesen'))
 THEN RAISE EXCEPTION 'AP09 Rollen-Nachkontrolle fehlgeschlagen' USING ERRCODE='55000'; END IF;
END $ap09$;
LOCK TABLE public.pdf_template_catalog, public.kommunikationsvorgang IN SHARE ROW EXCLUSIVE MODE;
DO $ap09$
DECLARE r record;
BEGIN
 IF (SELECT count(*) FROM supabase_migrations.schema_migrations)<>317
 OR (SELECT max(version) FROM supabase_migrations.schema_migrations)<>'20261201171512'
 THEN RAISE EXCEPTION 'AP09 falscher Migrationsstand'; END IF;
 FOR r IN SELECT * FROM (VALUES
    ('export-zaehler-eichfaelligkeit-hoch','v1','5a4084156a6cf94e8879932cace7afc705408cbf82d2492c8a532eb1bb75ad7d','62a19aabf50dd50d0fc32296bc26d5382f49d06c22cc9abea79a876449ff0b75',2913357,573,'2026-10-17T10:45:02.602375Z'::timestamptz),
    ('export-zaehler-eichfaelligkeit-quer','v1','05c43ad11087a083d3164be803653dc8f0ddee39911befad029fdd4197727c0b','52550ff3b5468f047b87f28b746e723d4627575eec0d8f7ee9fae373b7abf11f',2913075,573,'2026-10-17T10:45:02.602375Z'::timestamptz),
    ('mitgliedsantrag','v2','cfce324bff09d2a38b97e92f54c2cc1b798c2418e3ee0a7a7076344af2911221','99aa5b9478758d6595486b63d92864e9c6ec8ebd22fc02baef299a08a2ca1cfd',8530024,9076,'2026-10-20T17:57:11.874903Z'::timestamptz),
    ('pachtvertrag','v1','d532c57f9c7efc0164bbb96d0972d80fb5bb7d1880878cd0ef81e7f1c6f93a8c','10be3daff4f55c1c6691117187f576604c6500676b556fd76622d335492796fd',178772,2428,NULL::timestamptz),
    ('pachtvertrag','v2','bf97836eda617fc31bac5fee7ee2ddda7b47c60f0b29d8398776be8261db693e','b669d7eee42809079f827fc76f1d03e1cc9bbc2570870e8963de278c99d4330f',147776,3663,'2026-10-16T23:21:46.34133Z'::timestamptz)
 ) AS x(k,v,pdfsha,fieldsha,pdfsize,fieldsize,pubdate) LOOP
   IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='pdf-templates' AND name='templates/'||r.k||'/'||r.v||'/template.pdf' AND metadata->>'size'=r.pdfsize::text AND metadata->>'mimetype'='application/pdf')
   OR NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='pdf-templates' AND name='templates/'||r.k||'/'||r.v||'/field-spec.json' AND metadata->>'size'=r.fieldsize::text AND metadata->>'mimetype'='application/json')
   THEN RAISE EXCEPTION 'AP09 historische Vorlagendatei fehlt oder weicht ab'; END IF;
   IF NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key=r.k AND version=r.v) THEN
     INSERT INTO public.pdf_template_catalog(template_key,version,storage_bucket,storage_path,content_type,checksum,field_spec_path,field_spec_checksum,field_spec_version,renderer_version,status,aktiv,published_at)
     VALUES(r.k,r.v,'pdf-templates','templates/'||r.k||'/'||r.v||'/template.pdf','application/pdf',r.pdfsha,'templates/'||r.k||'/'||r.v||'/field-spec.json',r.fieldsha,r.k||'-field-spec/'||r.v,'top-left/v1','published',false,r.pubdate);
   END IF;
   IF NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key=r.k AND version=r.v AND NOT aktiv AND status='published' AND checksum=r.pdfsha AND field_spec_checksum=r.fieldsha AND field_spec_version=r.k||'-field-spec/'||r.v AND renderer_version='top-left/v1' AND published_at IS NOT DISTINCT FROM r.pubdate)
   THEN RAISE EXCEPTION 'AP09 historische Katalogversion weicht ab'; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM public.kommunikationsvorgang WHERE dokumenttyp='mitgliedsantrag' AND status NOT IN ('erledigt','archiviert','verworfen','abgebrochen'))
 THEN RAISE EXCEPTION 'AP09 offener Mitgliedsantrag'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key='mitgliedsantrag' AND version='v6' AND status='published' AND checksum='26a41188c00f4efdefa9a66b448ef21f34354ae79d2d734690edcd8e13e4a5ac' AND field_spec_checksum='ddab85527e4a6a728ac93e6f75c4cee7affdd61460855dab3bf8f1b48eb464a6')
 OR NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key='mitgliedsantrag' AND version='v5' AND status='published')
 OR (SELECT count(*) FROM public.pdf_template_catalog WHERE template_key='mitgliedsantrag' AND aktiv)<>1
 OR NOT EXISTS(SELECT 1 FROM public.pdf_template_catalog WHERE template_key='mitgliedsantrag' AND version IN ('v5','v6') AND aktiv)
 THEN RAISE EXCEPTION 'AP09 v6-Aktivierungsanker abweichend'; END IF;
 UPDATE public.pdf_template_catalog SET aktiv=false WHERE template_key='mitgliedsantrag' AND version='v5' AND aktiv;
 UPDATE public.pdf_template_catalog SET aktiv=true WHERE template_key='mitgliedsantrag' AND version='v6' AND NOT aktiv;
 IF (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv AND (template_key,version) IN (('pachtvertrag','v11'),('wartungsvertrag','v3'),('wartungsvertrag-verlaengerung','v3'),('mitgliedsantrag','v6'),('aufnahmebestaetigung','v1'),('briefbogen-allgemein','v1'),('export-allgemein','v3')))<>7
 OR (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv)<>7
 OR (SELECT count(*) FROM public.pdf_template_catalog)<>27
 OR (SELECT count(*) FROM storage.objects WHERE bucket_id='pdf-templates')<>50
 THEN RAISE EXCEPTION 'AP09 Zielkatalog abweichend'; END IF;
END $ap09$;
DO $rights$
BEGIN
 IF EXISTS (
 WITH accounts AS (SELECT row_number() OVER(ORDER BY a.user_id)::int AS n,a.user_id FROM public.app_user a),
 expected(n,role,codes,admin) AS (VALUES
(1,'vorstand','mitglied.lesen,parzelle.lesen,vorgang.lesen',false),
(2,'mitglied','',false),
(3,'mitglied','',false),
(4,'vorstand','ablesung.einstellungen,dokumentwirkung.verwalten,mitglied.lesen,parzelle.lesen,vereinsfunktion.verwalten,vorgang.lesen',false),
(5,'mitglied','',false),
(6,'vorstand_schriftfuehrer','bekanntmachung.verwalten,dokument.verwalten,mitglied.lesen,parzelle.lesen,serienbrief.erstellen,vereinsunterlagen.verwalten,vorgang.lesen',false),
(7,'mitglied','',false),
(8,'vorstand','ablesung.einstellungen,dokumentwirkung.verwalten,mitglied.lesen,parzelle.lesen,vereinsfunktion.verwalten,vorgang.lesen',false),
(9,'bauausschuss','begehung.verwalten,parzelle.lesen',false),
(10,'vorstand_kassenwart','finanzen.lesen,finanzen.rechnungen,jahresabschluss.vorbereiten,mitglied.lesen,parzelle.lesen,vorgang.lesen',false),
(11,'bauausschuss','arbeitsstunden.lesen,auswertung.lesen,begehung.verwalten,benutzer.lesen,benutzer.verwalten,berechtigungen.lesen,berechtigungen.verwalten,dokument.lesen,finanzen.lesen,mitglied.lesen,parzelle.lesen,vereinsdaten.alle_lesen,vorgang.lesen,zaehler.lesen',true)),
 actual AS (SELECT a.n,h.hauptrolle_code AS role,
  coalesce(string_agg(r.code,',' ORDER BY r.code) FILTER(WHERE r.erlaubt),'') AS codes,
  count(r.code) AS catalog_size,
  EXISTS(SELECT 1 FROM public.app_user_zusatzrolle z WHERE z.user_id=a.user_id AND z.zusatzrolle_code='admin') AS admin
  FROM accounts a JOIN public.app_user_hauptrolle h ON h.user_id=a.user_id
  CROSS JOIN LATERAL public.ap02_calculate_user_rights(a.user_id) r GROUP BY a.n,a.user_id,h.hauptrolle_code)
 SELECT 1 FROM expected e FULL JOIN actual a USING(n)
 WHERE e.role IS DISTINCT FROM a.role OR e.codes IS DISTINCT FROM a.codes OR e.admin IS DISTINCT FROM a.admin OR a.catalog_size IS DISTINCT FROM 55::bigint
 ) THEN RAISE EXCEPTION 'AP09 Fachrechte-Zielmatrix abweichend' USING ERRCODE='55000'; END IF;
END $rights$;

COMMIT;
SELECT 'AP09POST_OK';
