-- Ausschließlich SELECT, stabile Geschäfts- und Identitätsfelder.
SELECT 'AP09DATA_'||md5(string_agg(tab||':'||n||':'||digest,';' ORDER BY tab))||'_END' AS marker FROM (
SELECT 'public.mitglied' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,hauptmitglied_id,name,vorname,geburtsdatum,adresse,plz,ort,telefon,email,handy,auth_user_id,mitglied_seit,mitglied_ende,mitgliedsnummer FROM public.mitglied) t) q
UNION ALL
SELECT 'public.parzelle' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,garten_nr,"Anlage",flaeche_qm,hat_wasser,hat_strom,rfid_wasser,rfid_strom,aktiv,ist_vereinsgarten FROM public.parzelle) t) q
UNION ALL
SELECT 'public.zaehler' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,parzelle_id,medium,zaehlernummer,eichdatum,eichfaellig_am,eingebaut_am,ausgebaut_am,einbau_foto_drive_file_id,ist_hauptzaehler,anlagenbereich FROM public.zaehler) t) q
UNION ALL
SELECT 'public.zaehler_ablesung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,zaehler_id,ablesedatum,stand,foto_pfad,foto_drive_file_id FROM public.zaehler_ablesung) t) q
UNION ALL
SELECT 'public.dokument' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,mitglied_id,parzelle_id,bucket,storage_path,titel,dateiname,mime_type,size_bytes,drive_file_id,archiviert_at FROM public.dokument) t) q
UNION ALL
SELECT 'public.app_user' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT user_id,mitglied_id,role,permission_grants,permission_revocations,is_protected FROM public.app_user) t) q
UNION ALL
SELECT 'auth.users' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,email FROM auth.users) t) q
UNION ALL
SELECT 'auth.identities' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,user_id,provider FROM auth.identities) t) q
UNION ALL
SELECT 'public.pachtverhaeltnis' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,parzelle_id,urspruenglicher_pachtbeginn,beendet_am FROM public.pachtverhaeltnis) t) q
UNION ALL
SELECT 'public.parzellen_belegung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.parzellen_belegung) t) q
UNION ALL
SELECT 'public.saison' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,jahr,pacht_pro_qm,mitgliedsbeitrag FROM public.saison) t) q
UNION ALL
SELECT 'public.arbeitsstunde' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id,mitglied_id,saison_id,datum,stunden,art_der_arbeit FROM public.arbeitsstunde) t) q
UNION ALL
SELECT 'public.arbeitseinsatz' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.arbeitseinsatz) t) q
UNION ALL
SELECT 'public.arbeitseinsatz_anmeldung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.arbeitseinsatz_anmeldung) t) q
UNION ALL
SELECT 'public.jahresabschluss' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.jahresabschluss) t) q
UNION ALL
SELECT 'public.jahresabschluss_rechnung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.jahresabschluss_rechnung) t) q
UNION ALL
SELECT 'public.wartungsvertraege' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.wartungsvertraege) t) q
UNION ALL
SELECT 'public.wartungsvertrag_zuordnungen' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.wartungsvertrag_zuordnungen) t) q
UNION ALL
SELECT 'public.kommunikationsvorgang' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.kommunikationsvorgang) t) q
UNION ALL
SELECT 'public.termin' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT id FROM public.termin) t) q
UNION ALL
SELECT 'public.vereinsregelwerk' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM (SELECT storage_path FROM public.vereinsregelwerk) t) q
) inventory;
