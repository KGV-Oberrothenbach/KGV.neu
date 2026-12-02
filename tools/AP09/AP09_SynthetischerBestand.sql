-- Ausschliesslich auf dem neu erstellten, isolierten lokalen Replay-Stack.
BEGIN;
\echo AP09STEP_BASE_GUARD
DO $guard$
BEGIN
 IF (SELECT count(*) FROM supabase_migrations.schema_migrations) <> 255
 OR (SELECT max(version) FROM supabase_migrations.schema_migrations) <> '20261121155022'
 OR EXISTS (SELECT 1 FROM auth.users)
 OR EXISTS (SELECT 1 FROM public.app_user)
 OR EXISTS (SELECT 1 FROM public.mitglied)
 OR EXISTS (SELECT 1 FROM public.parzelle)
 OR EXISTS (SELECT 1 FROM public.zaehler)
 OR EXISTS (SELECT 1 FROM public.dokument)
 OR EXISTS (SELECT 1 FROM public.kommunikationsvorgang)
 OR EXISTS (SELECT 1 FROM public.pachtverhaeltnis)
 THEN RAISE EXCEPTION 'AP09 unexpected synthetic starting state'; END IF;
END $guard$;
\echo AP09STEP_AUTH_USERS
INSERT INTO auth.users(id,aud,role,email,created_at,updated_at)
SELECT ('00000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid,
 'authenticated','authenticated','ap09-replay-'||i||'@example.invalid',now(),now()
FROM generate_series(1,12) i;
-- Mitgliedsnummer ist GENERATED ALWAYS AS (id + 1000) STORED.
-- Nur die technische ID setzen; die Nummer entsteht durch PostgreSQL.
\echo AP09STEP_MEMBER_GENERATION
DO $generated$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM information_schema.columns
  WHERE table_schema='public' AND table_name='mitglied'
    AND column_name='mitgliedsnummer' AND is_generated='ALWAYS')
 THEN RAISE EXCEPTION 'AP09 expected generated member number missing'; END IF;
END $generated$;
\echo AP09STEP_MEMBERS
INSERT INTO public.mitglied(id,name,vorname,email,auth_user_id,aufnahme_status,aktiv,mitglied_seit)
SELECT 89000+i,'AP09 Replay '||i,'Synthetisch','ap09-replay-'||i||'@example.invalid',
 CASE WHEN i<=11 THEN ('00000000-0000-4000-8000-'||lpad(i::text,12,'0'))::uuid ELSE NULL END,
 'aufgenommen',true,current_date-365 FROM generate_series(1,97) i;
\echo AP09STEP_MEMBER_NUMBERS
DO $member_numbers$
BEGIN
 IF (SELECT count(*) FROM public.mitglied WHERE id BETWEEN 89001 AND 89097
      AND mitgliedsnummer=id+1000)<>97
 THEN RAISE EXCEPTION 'AP09 generated member number mismatch'; END IF;
END $member_numbers$;
SELECT setval(pg_get_serial_sequence('public.mitglied','id'),
 (SELECT max(id) FROM public.mitglied),true);
\echo AP09STEP_APP_USERS
WITH plan(i,role,grants,revokes,protected) AS (VALUES
 (1,'vorstand',524288,224288,false),(2,'user',0,0,false),(3,'user',0,0,false),
 (4,'vorstand',0,0,false),(5,'user',0,0,false),(6,'vorstand',524288,224288,false),
 (7,'admin',4288,0,false),(8,'admin',0,0,false),(9,'vorstand',0,0,false),
 (10,'vorstand',0,0,false),(11,'admin',0,0,true))
INSERT INTO public.app_user(user_id,mitglied_id,role,permission_grants,permission_revocations,is_protected)
SELECT m.auth_user_id,m.id,p.role,p.grants,p.revokes,p.protected FROM plan p JOIN public.mitglied m ON m.mitgliedsnummer=90000+p.i
ON CONFLICT(user_id) DO UPDATE SET role=excluded.role,permission_grants=excluded.permission_grants,
 permission_revocations=excluded.permission_revocations,is_protected=excluded.is_protected;
\echo AP09STEP_CLUB_FUNCTIONS
INSERT INTO public.vereinsfunktion(schluessel,bezeichnung,aktiv,erlaubt_mehrfachbesetzung)
VALUES ('bauausschuss_1','Bauausschuss',true,false),('bauausschuss_2','Bauausschuss',true,false),
 ('bauausschuss_3','Bauausschuss',true,false),('kassenwart','Kassenwart',true,false),
 ('schriftfuehrer','Schriftführer',true,false),('vertreter','Vertreter',true,false),
 ('vorstandsvorsitzender','Vorstandsvorsitzender',true,false)
ON CONFLICT(schluessel) DO UPDATE SET bezeichnung=excluded.bezeichnung,aktiv=true,erlaubt_mehrfachbesetzung=false;
\echo AP09STEP_ASSIGNMENTS
WITH plan(k,i) AS (VALUES ('bauausschuss_1',9),('bauausschuss_2',11),('bauausschuss_3',13),
 ('kassenwart',10),('schriftfuehrer',6),('vertreter',4),('vorstandsvorsitzender',8))
INSERT INTO public.vereinsfunktion_besetzung(vereinsfunktion_id,mitglied_id,gueltig_ab)
SELECT f.id,m.id,current_date-365 FROM plan p JOIN public.vereinsfunktion f ON f.schluessel=p.k
 JOIN public.mitglied m ON m.mitgliedsnummer=90000+p.i;
\echo AP09STEP_FUNCTION_USE_IMPRESSUM
INSERT INTO public.vereinsfunktion_verwendung(vereinsfunktion_id,verwendungszweck)
SELECT id,'impressum' FROM public.vereinsfunktion WHERE schluessel IN
 ('bauausschuss_1','bauausschuss_2','bauausschuss_3','kassenwart','schriftfuehrer','vertreter','vorstandsvorsitzender')
ON CONFLICT(vereinsfunktion_id,verwendungszweck) DO NOTHING;
\echo AP09STEP_FUNCTION_USE_CONTRACTS
INSERT INTO public.vereinsfunktion_verwendung(vereinsfunktion_id,verwendungszweck)
SELECT id,'vertragsunterzeichnung' FROM public.vereinsfunktion WHERE schluessel IN ('kassenwart','vertreter','vorstandsvorsitzender')
ON CONFLICT(vereinsfunktion_id,verwendungszweck) DO NOTHING;
\echo AP09STEP_PARCELS
INSERT INTO public.parzelle(garten_nr,"Anlage",flaeche_qm,hat_wasser,hat_strom,rfid_wasser,rfid_strom)
SELECT i::text,'Nord',300,true,true,'AA'||lpad(to_hex(i),6,'0'),'BB'||lpad(to_hex(i),6,'0') FROM generate_series(1,80) i;
\echo AP09STEP_WATER_METERS
INSERT INTO public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eichfaellig_am,eingebaut_am)
SELECT p.id,'wasser','AP09-W-'||p.garten_nr,current_date-365,current_date+365,current_date-300 FROM public.parzelle p;
\echo AP09STEP_POWER_METERS
INSERT INTO public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eichfaellig_am,eingebaut_am)
SELECT p.id,'strom','AP09-S-'||p.garten_nr,current_date-365,current_date+365,current_date-300 FROM public.parzelle p WHERE p.garten_nr::int<=32;
\echo AP09STEP_DOCUMENTS
INSERT INTO public.dokument(mitglied_id,storage_path,titel,dateiname,mime_type,size_bytes,drive_file_id)
SELECT m.id,'ap09-synthetic/'||m.mitgliedsnummer||'.pdf','AP09 Replay','dummy.pdf','application/pdf',1,'AP09-SYNTHETIC-'||m.mitgliedsnummer
FROM public.mitglied m WHERE m.mitgliedsnummer BETWEEN 90001 AND 90004;
-- Kein echtes Archivdokument oder echte Drive-ID. Nur Strukturfixture.
\echo AP09STEP_METER_PHOTO_NEGATIVE
-- Ausschließlich im isolierten synthetischen Test. Der Schutztrigger bleibt aktiv.
-- Der vorherige V2-Fehler belegt, dass eine postgres-Session ohne Service-Auth-Kontext
-- keine Foto-Provenance direkt setzen darf. Diesen Schutz explizit nachweisen.
DO $negative$
BEGIN
 IF coalesce(current_setting('role', true),'')='service_role' OR coalesce(auth.role(),'')='service_role'
 THEN RAISE EXCEPTION 'AP09 unexpected service context before negative probe'; END IF;
 BEGIN
   INSERT INTO public.zaehler_ablesung(zaehler_id,ablesedatum,stand,foto_dateiname,foto_drive_file_id)
   SELECT id,current_date-30,1,'ap09-negative.jpg','AP09-NEGATIVE-PHOTO' FROM public.zaehler ORDER BY id LIMIT 1;
   RAISE EXCEPTION 'AP09 untrusted photo insert unexpectedly accepted';
 EXCEPTION WHEN insufficient_privilege THEN
   IF SQLERRM NOT LIKE 'Foto-Provenance darf nur durch den geschützten Uploadpfad gespeichert werden.%'
   THEN RAISE; END IF;
 END;
 IF EXISTS(SELECT 1 FROM public.zaehler_ablesung WHERE foto_drive_file_id='AP09-NEGATIVE-PHOTO')
 THEN RAISE EXCEPTION 'AP09 negative photo row persisted'; END IF;
END $negative$;
SELECT 'AP09_PHOTO_GUARD_NEGATIVE_OK';
\echo AP09STEP_METER_PHOTO_SERVICE_CONTEXT
-- Simuliert nur den vertrauenswürdigen SQL-Kontext des Uploadpfads auf der lokalen DB.
-- Kein realer JWT, kein Remote-Zugriff, kein Deaktivieren von Triggern oder RLS.
SET LOCAL ROLE service_role;
SET LOCAL request.jwt.claim.role = 'service_role';
SET LOCAL request.jwt.claims = '{"role":"service_role"}';
DO $service$
BEGIN
 IF current_user<>'service_role' OR current_setting('role',true)<>'service_role'
 OR auth.role() IS DISTINCT FROM 'service_role'
 THEN RAISE EXCEPTION 'AP09 synthetic service context missing'; END IF;
END $service$;
\echo AP09STEP_METER_PHOTO_REFERENCES
INSERT INTO public.zaehler_ablesung(zaehler_id,ablesedatum,stand,foto_dateiname,foto_drive_file_id)
SELECT z.id,current_date-(CASE WHEN g.i<=112 THEN 30 ELSE 15 END),100+g.i,'ap09-synthetic.jpg','AP09-SYNTHETIC-PHOTO-'||g.i
FROM generate_series(1,221) g(i) JOIN (SELECT id,row_number() OVER(ORDER BY id) AS n FROM public.zaehler) z ON z.n=((g.i-1)%112)+1;
\echo AP09STEP_METER_PHOTO_CONTEXT_RESET
RESET ROLE;
SET LOCAL request.jwt.claim.role = '';
SET LOCAL request.jwt.claims = '{}';
DO $check$
BEGIN
 IF current_user<>session_user OR coalesce(auth.role(),'')='service_role'
 OR coalesce(current_setting('role', true),'')='service_role'
 THEN RAISE EXCEPTION 'AP09 synthetic service context not reset'; END IF;
 IF (SELECT count(*) FROM public.zaehler_ablesung WHERE foto_drive_file_id LIKE 'AP09-SYNTHETIC-PHOTO-%')<>221
 OR (SELECT count(*) FROM public.zaehler_ablesung)<>221
 OR (SELECT count(DISTINCT foto_drive_file_id) FROM public.zaehler_ablesung)<>221
 THEN RAISE EXCEPTION 'AP09 synthetic photo references mismatch'; END IF;
END $check$;
SELECT 'AP09_PHOTO_GUARD_CONTEXT_OK';
\echo AP09STEP_FIXTURE_COUNTS
DO $check$
BEGIN
 IF (SELECT count(*) FROM public.mitglied)<>97 OR (SELECT count(*) FROM auth.users)<>12
 OR (SELECT count(*) FROM public.app_user)<>11 OR (SELECT count(*) FROM public.parzelle)<>80
 OR (SELECT count(*) FROM public.zaehler)<>112 OR (SELECT count(*) FROM public.dokument)<>4
 OR (SELECT count(*) FROM public.app_user WHERE is_protected)<>1
 OR (SELECT count(*) FROM public.app_user WHERE permission_grants<>0 OR permission_revocations<>0)<>3
 THEN RAISE EXCEPTION 'AP09 synthetic fixture counts mismatch'; END IF;
END $check$;
COMMIT;
SELECT 'AP09_SYNTHETIC_BASE_OK';
