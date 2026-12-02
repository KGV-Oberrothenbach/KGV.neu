-- Ausschließlich SELECT. Prüft den erwarteten produktiven Zielzustand, nicht fachliche HTTP-E2E.
WITH accounts AS (SELECT row_number() OVER(ORDER BY a.user_id)::int AS n,a.user_id FROM public.app_user a), expected(n,role,codes,admin) AS (VALUES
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
(11,'bauausschuss','arbeitsstunden.lesen,auswertung.lesen,begehung.verwalten,benutzer.lesen,benutzer.verwalten,berechtigungen.lesen,berechtigungen.verwalten,dokument.lesen,finanzen.lesen,mitglied.lesen,parzelle.lesen,vereinsdaten.alle_lesen,vorgang.lesen,zaehler.lesen',true)
), actual AS (SELECT a.n,h.hauptrolle_code AS role,coalesce(string_agg(r.code,',' ORDER BY r.code) FILTER(WHERE r.erlaubt),'') AS codes,count(r.code) AS catalog_size,EXISTS(SELECT 1 FROM public.app_user_zusatzrolle z WHERE z.user_id=a.user_id AND z.zusatzrolle_code='admin') AS admin FROM accounts a JOIN public.app_user_hauptrolle h ON h.user_id=a.user_id CROSS JOIN LATERAL public.ap02_calculate_user_rights(a.user_id) r GROUP BY a.n,a.user_id,h.hauptrolle_code)
SELECT CASE WHEN
(SELECT count(*) FROM supabase_migrations.schema_migrations)=317
 AND (SELECT md5(string_agg(version,',' ORDER BY version)) FROM supabase_migrations.schema_migrations)='f89a4fbd4c0f5476cc364d13e4af90e5'
 AND (SELECT count(*) FROM public.mitglied)=97
 AND (SELECT count(*) FROM public.parzelle)=80
 AND (SELECT count(*) FROM public.zaehler)=112
 AND (SELECT count(*) FROM public.dokument)=4
 AND (SELECT count(*) FROM public.pachtverhaeltnis)=0
 AND (SELECT count(*) FROM public.kommunikationsvorgang)=0
 AND (SELECT count(*) FROM auth.users)=12
 AND (SELECT count(*) FROM public.app_user)=11
 AND (SELECT count(*) FROM public.app_user_hauptrolle)=11
 AND (SELECT count(*) FROM public.app_user_fachrecht_override)=0
 AND (SELECT count(*) FROM public.app_user_zusatzrolle)=1
 AND (SELECT count(*) FROM public.protected_admin_identity)=1
 AND (SELECT count(*) FROM public.pdf_template_catalog)=27
 AND (SELECT count(*) FROM storage.objects)=50
 AND (SELECT count(*) FROM storage.objects WHERE bucket_id='pdf-templates')=50
 AND (SELECT count(*) FROM public.dokument WHERE nullif(btrim(drive_file_id),'') IS NOT NULL)=4
 AND (SELECT count(*) FROM public.zaehler_ablesung WHERE nullif(btrim(foto_drive_file_id),'') IS NOT NULL)=221
 AND (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv)=7
 AND (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv AND status='published' AND (template_key,version) IN (('pachtvertrag','v11'),('wartungsvertrag','v3'),('wartungsvertrag-verlaengerung','v3'),('mitgliedsantrag','v6'),('aufnahmebestaetigung','v1'),('briefbogen-allgemein','v1'),('export-allgemein','v3')))=7
 AND NOT EXISTS(SELECT 1 FROM public.app_user a WHERE NOT EXISTS(SELECT 1 FROM public.mitglied m JOIN auth.users u ON u.id=m.auth_user_id WHERE m.id=a.mitglied_id AND u.id=a.user_id))
 AND EXISTS(SELECT 1 FROM public.protected_admin_identity p JOIN public.app_user_zusatzrolle z ON z.user_id=p.user_id AND z.zusatzrolle_code='admin')
 AND NOT EXISTS(SELECT 1 FROM expected e FULL JOIN actual a USING(n) WHERE e.role IS DISTINCT FROM a.role OR e.codes IS DISTINCT FROM a.codes OR e.admin IS DISTINCT FROM a.admin OR a.catalog_size IS DISTINCT FROM 55::bigint)
 AND NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN ('r','p') AND NOT c.relrowsecurity AND (has_table_privilege('authenticated',c.oid,'SELECT') OR has_table_privilege('authenticated',c.oid,'INSERT') OR has_table_privilege('anon',c.oid,'SELECT') OR has_table_privilege('anon',c.oid,'INSERT')))
 THEN 'AP09FINAL_OK_END' ELSE 'AP09FINAL_FAIL_END' END AS marker;
