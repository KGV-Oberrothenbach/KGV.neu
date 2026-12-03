-- Trusted serial-letter pipeline; application callers never write the run tables.
-- The service-role boundary binds the already verified JWT actor and session.
CREATE FUNCTION public.fr213_bind_serial_actor(p_actor uuid,p_session uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
BEGIN
 IF auth.role() IS DISTINCT FROM 'service_role' OR p_actor IS NULL OR p_session IS NULL THEN
  RAISE EXCEPTION 'Nur interner Serienbriefdienst' USING ERRCODE='42501';
 END IF;
 PERFORM set_config('request.jwt.claim.sub',p_actor::text,true);
 PERFORM set_config('request.jwt.claims',jsonb_build_object('role','service_role','sub',p_actor,'session_id',p_session)::text,true);
 PERFORM set_config('request.jwt.claim',current_setting('request.jwt.claims',true),true);
 IF public.fr212_actor_session_valid() IS NOT TRUE THEN RAISE EXCEPTION 'Sitzung ungueltig' USING ERRCODE='42501'; END IF;
END $fn$;

CREATE FUNCTION public.fr213_assert_serial_access(p_export text)
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
BEGIN
 IF public.fr212_actor_session_valid() IS NOT TRUE OR public.ap02_has_effective_right('serienbrief.erstellen') IS NOT TRUE THEN
  RAISE EXCEPTION 'Serienbriefrecht fehlt' USING ERRCODE='42501'; END IF;
 IF p_export IS DISTINCT FROM 'zaehler_eichfaelligkeit' OR NOT EXISTS(SELECT 1 FROM public.app_export_definition WHERE export_key=p_export AND aktiv AND serienbrief_erlaubt AND quelle_typ='rpc') THEN
  RAISE EXCEPTION 'Export nicht fuer Serienbriefe freigegeben' USING ERRCODE='42501'; END IF;
 PERFORM public.fr211_assert_export_source_read(p_export);
END $fn$;

CREATE TABLE public.fr213_serial_run (
 id uuid PRIMARY KEY,
 actor uuid NOT NULL REFERENCES auth.users(id),
 export_key text NOT NULL,
 request jsonb NOT NULL,
 template_sha256 text NOT NULL CHECK(template_sha256 ~ '^[0-9a-f]{64}$'),
 spec_sha256 text NOT NULL CHECK(spec_sha256 ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.fr213_serial_letter (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 run_id uuid NOT NULL REFERENCES public.fr213_serial_run(id),
 row_key text NOT NULL CHECK(row_key ~ '^[0-9a-f]{64}$'),
 mitglied_id bigint NOT NULL REFERENCES public.mitglied(id),
 parzelle_id bigint REFERENCES public.parzelle(id),
 snapshot jsonb NOT NULL,
 pdf_sha256 text CHECK(pdf_sha256 ~ '^[0-9a-f]{64}$'),
 size_bytes bigint CHECK(size_bytes>0 AND size_bytes<=20971520),
 drive_file_id text UNIQUE,
 file_name text,
 document_id bigint UNIQUE REFERENCES public.dokument(id),
 generation_id bigint UNIQUE REFERENCES public.kommunikationsvorgang(id),
 output_id bigint UNIQUE REFERENCES public.kommunikationsvorgang(id),
 dispatch_id bigint UNIQUE REFERENCES public.versandinstanz(id),
 UNIQUE(run_id,row_key),
 CHECK((pdf_sha256 IS NULL AND size_bytes IS NULL AND drive_file_id IS NULL AND file_name IS NULL) OR
       (pdf_sha256 IS NOT NULL AND size_bytes IS NOT NULL AND drive_file_id IS NOT NULL AND file_name IS NOT NULL)),
 CHECK((document_id IS NULL AND generation_id IS NULL AND output_id IS NULL AND dispatch_id IS NULL) OR
       (document_id IS NOT NULL AND generation_id IS NOT NULL AND output_id IS NOT NULL))
);
ALTER TABLE public.fr213_serial_run ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fr213_serial_letter ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.fr213_serial_run,public.fr213_serial_letter FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON public.fr213_serial_run,public.fr213_serial_letter TO service_role;
CREATE INDEX fr213_serial_run_actor ON public.fr213_serial_run(actor,created_at DESC);

CREATE FUNCTION public.fr213_begin_serial_run(p_actor uuid,p_session uuid,p_run uuid,p_export text,p_request jsonb,p_template text,p_spec text,p_jobs jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE r public.fr213_serial_run%ROWTYPE; j jsonb; m bigint; p bigint; inserted boolean;
BEGIN
 PERFORM public.fr213_bind_serial_actor(p_actor,p_session);
 PERFORM public.fr213_assert_serial_access(p_export);
 IF p_run IS NULL OR jsonb_typeof(p_request) IS DISTINCT FROM 'object' OR octet_length(p_request::text)>4000000
 OR jsonb_typeof(p_jobs) IS DISTINCT FROM 'array' OR jsonb_array_length(p_jobs) NOT BETWEEN 1 AND 1000 OR octet_length(p_jobs::text)>16000000 THEN
  RAISE EXCEPTION 'Serienbrieflauf ungueltig' USING ERRCODE='22023'; END IF;
 INSERT INTO public.fr213_serial_run(id,actor,export_key,request,template_sha256,spec_sha256)
 VALUES(p_run,p_actor,p_export,p_request,p_template,p_spec) ON CONFLICT(id) DO NOTHING;
 inserted:=FOUND;
 SELECT * INTO STRICT r FROM public.fr213_serial_run WHERE id=p_run FOR UPDATE;
 IF r.actor IS DISTINCT FROM p_actor THEN RAISE EXCEPTION 'Fremder Serienbrieflauf' USING ERRCODE='42501'; END IF;
 IF r.export_key IS DISTINCT FROM p_export OR r.request IS DISTINCT FROM p_request THEN RAISE EXCEPTION 'Lauf-ID bereits anderweitig verwendet' USING ERRCODE='55000'; END IF;
 IF NOT inserted THEN RETURN r.id; END IF;
 FOR j IN SELECT value FROM jsonb_array_elements(p_jobs) LOOP
  m:=(j->>'mitglied_id')::bigint; p:=(j->>'parzelle_id')::bigint;
  IF m IS NULL OR public.ap02_can_read_mitglied(m) IS NOT TRUE OR (p IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.parzelle WHERE id=p))
   OR (p IS NOT NULL AND public.ap02_has_effective_right('parzelle.lesen') IS NOT TRUE)
   OR jsonb_typeof(j->'snapshot') IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Empfaenger nicht freigegeben' USING ERRCODE='42501'; END IF;
  INSERT INTO public.fr213_serial_letter(run_id,row_key,mitglied_id,parzelle_id,snapshot) VALUES(p_run,j->>'row_key',m,p,j->'snapshot');
 END LOOP;
 RETURN r.id;
END $fn$;

-- Owner-bound listing excludes the frozen private payload and Drive reference.
CREATE FUNCTION public.fr213_list_serial_runs(p_run uuid)
RETURNS TABLE(run_id uuid,export_key text,created_at timestamptz,brief_id uuid,recipient_name text,document_id bigint,output_id bigint,output_type text,output_status text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT r.id,r.export_key,r.created_at,l.id,l.snapshot->>'recipient_name',l.document_id,l.output_id,k.vorgangstyp,k.status
 FROM (SELECT * FROM public.fr213_serial_run rr WHERE rr.actor=auth.uid() AND rr.id=p_run ORDER BY rr.created_at DESC LIMIT 20) r
 JOIN public.fr213_serial_letter l ON l.run_id=r.id LEFT JOIN public.kommunikationsvorgang k ON k.id=l.output_id
 WHERE public.fr212_actor_session_valid() AND public.ap02_has_effective_right('serienbrief.erstellen')
 AND public.ap02_has_effective_right('auswertung.lesen') AND public.ap02_has_effective_right('export.ausfuehren') AND public.ap02_has_effective_right('zaehler.lesen') AND public.ap02_has_effective_right('mitglied.lesen') AND public.ap02_has_effective_right('parzelle.lesen')
 AND public.ap02_can_read_mitglied(l.mitglied_id) AND (l.parzelle_id IS NULL OR public.ap02_has_effective_right('parzelle.lesen'))
 ORDER BY r.created_at DESC,l.id
$fn$;

CREATE FUNCTION public.fr213_serial_history()
RETURNS TABLE(run_id uuid,created_at timestamptz,anzahl bigint,fertig bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT r.id,r.created_at,count(*),count(l.document_id) FROM public.fr213_serial_run r JOIN public.fr213_serial_letter l ON l.run_id=r.id
 WHERE r.actor=auth.uid() AND public.fr212_actor_session_valid() AND public.ap02_has_effective_right('serienbrief.erstellen')
 AND public.ap02_has_effective_right('auswertung.lesen') AND public.ap02_has_effective_right('export.ausfuehren') AND public.ap02_has_effective_right('zaehler.lesen') AND public.ap02_has_effective_right('mitglied.lesen') AND public.ap02_has_effective_right('parzelle.lesen')
 AND public.ap02_can_read_mitglied(l.mitglied_id) AND (l.parzelle_id IS NULL OR public.ap02_has_effective_right('parzelle.lesen'))
 GROUP BY r.id,r.created_at ORDER BY r.created_at DESC LIMIT 20
$fn$;
REVOKE ALL ON FUNCTION public.fr213_serial_history() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.fr213_serial_history() TO authenticated;

CREATE FUNCTION public.fr213_load_serial_letter(p_actor uuid,p_session uuid,p_letter uuid)
RETURNS public.fr213_serial_letter LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE l public.fr213_serial_letter%ROWTYPE; r public.fr213_serial_run%ROWTYPE;
BEGIN
 PERFORM public.fr213_bind_serial_actor(p_actor,p_session);
 SELECT * INTO l FROM public.fr213_serial_letter WHERE id=p_letter;
 SELECT * INTO r FROM public.fr213_serial_run WHERE id=l.run_id;
 IF l.id IS NULL OR r.actor IS DISTINCT FROM p_actor OR public.ap02_can_read_mitglied(l.mitglied_id) IS NOT TRUE
 OR (l.parzelle_id IS NOT NULL AND public.ap02_has_effective_right('parzelle.lesen') IS NOT TRUE) THEN
  RAISE EXCEPTION 'Brief nicht freigegeben' USING ERRCODE='42501'; END IF;
 PERFORM public.fr213_assert_serial_access(r.export_key);
 RETURN l;
END $fn$;

CREATE FUNCTION public.fr213_reserve_serial_file(p_actor uuid,p_session uuid,p_letter uuid,p_hash text,p_size bigint,p_drive text,p_name text)
RETURNS public.fr213_serial_letter LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE l public.fr213_serial_letter%ROWTYPE;
BEGIN
 l:=public.fr213_load_serial_letter(p_actor,p_session,p_letter);
 SELECT * INTO STRICT l FROM public.fr213_serial_letter WHERE id=p_letter FOR UPDATE;
 PERFORM public.fr213_load_serial_letter(p_actor,p_session,p_letter);
 IF l.pdf_sha256 IS NOT NULL THEN
  IF l.pdf_sha256 IS DISTINCT FROM p_hash OR l.size_bytes IS DISTINCT FROM p_size THEN RAISE EXCEPTION 'PDF-Inhalt des Laufs wurde geaendert' USING ERRCODE='55000'; END IF;
  RETURN l;
 END IF;
 IF p_drive IS NULL OR p_drive !~ '^[A-Za-z0-9_-]{10,200}$' OR p_name IS DISTINCT FROM ('Serienbrief_'||l.id||'.pdf') THEN RAISE EXCEPTION 'Dateireservierung ungueltig' USING ERRCODE='22023'; END IF;
 UPDATE public.fr213_serial_letter SET pdf_sha256=p_hash,size_bytes=p_size,drive_file_id=p_drive,file_name=p_name WHERE id=p_letter RETURNING * INTO l;
 RETURN l;
END $fn$;

-- This type extension is additive; existing contract snapshots remain unchanged.
ALTER TABLE public.versandinstanz DROP CONSTRAINT versandinstanz_vertragsart_check;
ALTER TABLE public.versandinstanz ADD CONSTRAINT versandinstanz_vertragsart_check CHECK(vertragsart IN ('mitgliedsantrag','aufnahmebestaetigung','pachtvertrag','wartungsvertrag','wartungsvertrag_verlaengerung','serienbrief'));

CREATE FUNCTION public.fr213_finish_serial_letter(p_actor uuid,p_session uuid,p_letter uuid,p_verified_hash text)
RETURNS public.fr213_serial_letter LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE l public.fr213_serial_letter%ROWTYPE; m public.mitglied%ROWTYPE; g bigint; d bigint; o bigint; s bigint; email text; route text; assigned uuid; path text; subject text;
BEGIN
 l:=public.fr213_load_serial_letter(p_actor,p_session,p_letter);
 SELECT * INTO STRICT l FROM public.fr213_serial_letter WHERE id=p_letter FOR UPDATE;
 PERFORM public.fr213_load_serial_letter(p_actor,p_session,p_letter);
 IF l.pdf_sha256 IS NULL OR l.pdf_sha256 IS DISTINCT FROM p_verified_hash THEN RAISE EXCEPTION 'PDF-Dateinachweis fehlt' USING ERRCODE='55000'; END IF;
 IF l.document_id IS NOT NULL THEN RETURN l; END IF;
 SELECT * INTO STRICT m FROM public.mitglied WHERE id=l.mitglied_id FOR SHARE;
 subject:=l.snapshot->'fields'->>'betreff';
 IF nullif(btrim(subject),'') IS NULL OR length(subject)>500 THEN RAISE EXCEPTION 'Betreff ungueltig' USING ERRCODE='22023'; END IF;
 path:='KGV-APP/Dokumente/Mitglieder/'||l.mitglied_id||'/'||l.file_name;
 INSERT INTO public.kommunikationsvorgang(vorgangstyp,dokumenttyp,status,mitglied_id,parzelle_id,entwurf_daten,zugewiesen_an,erstellt_von)
 VALUES('dokument_erzeugung','serienbrief','vorbereitet',l.mitglied_id,l.parzelle_id,jsonb_build_object('serial_letter_id',l.id),p_actor,p_actor) RETURNING id INTO g;
 INSERT INTO public.dokument(mitglied_id,bucket,storage_path,drive_file_id,titel,dateiname,mime_type,size_bytes,created_by,source_kommunikationsvorgang_id,source_revision,dokumentdatum)
 VALUES(l.mitglied_id,'dokumente',path,l.drive_file_id,subject,l.file_name,'application/pdf',l.size_bytes,p_actor,g,1,(l.snapshot->>'date')::date) RETURNING id INTO d;
 UPDATE public.kommunikationsvorgang SET status='erledigt',final_dokument_id=d WHERE id=g;
 email:=lower(btrim(m.email));
 route:=CASE WHEN email ~ '^[^[:space:]@,;<>"]+@([A-Za-z0-9-]+[.])+[A-Za-z0-9-]+$' AND position(chr(92) in email)=0 AND email=l.snapshot->>'email'
 AND (m.email_info_einwilligung OR m.email_rechnung_einwilligung) AND coalesce((l.snapshot->>'mail_allowed')::boolean,false) THEN 'mail' ELSE 'druck' END;
 assigned:=CASE WHEN public.ap02_has_effective_right(CASE WHEN route='mail' THEN 'vertrag.versenden' ELSE 'druck.verwalten' END) THEN p_actor ELSE NULL END;
 INSERT INTO public.kommunikationsvorgang(vorgangstyp,dokumenttyp,status,mitglied_id,parzelle_id,final_dokument_id,entwurf_daten,zugewiesen_an,erstellt_von,empfaenger_email,betreff,mailtext)
 VALUES(route,'serienbrief',CASE WHEN route='mail' THEN 'mail_bereit' ELSE 'druck_bereit' END,l.mitglied_id,l.parzelle_id,d,jsonb_build_object('serial_letter_id',l.id),assigned,p_actor,CASE WHEN route='mail' THEN email END,subject,CASE WHEN route='mail' THEN l.snapshot->>'mailtext' END) RETURNING id INTO o;
 IF route='mail' THEN
  INSERT INTO public.versandinstanz(kommunikationsvorgang_id,revision,vertragsart,betreff_snapshot,text_snapshot,erstellt_von)
  VALUES(o,1,'serienbrief',subject,l.snapshot->>'mailtext',p_actor) RETURNING id INTO s;
  INSERT INTO public.versandinstanz_empfaenger_snapshot(versandinstanz_id,rolle,mitglied_id,name_snapshot,email_snapshot,email_normalisiert,einwilligung_info_snapshot,einwilligung_rechnung_snapshot,versand_erlaubt)
  VALUES(s,'serienbrief_empfaenger',m.id,l.snapshot->>'recipient_name',email,email,m.email_info_einwilligung,m.email_rechnung_einwilligung,true);
  INSERT INTO public.versandinstanz_dokument_snapshot(versandinstanz_id,sortierung,bezeichnung_snapshot,bindungsstatus,dateiname_snapshot,mime_type_snapshot,bucket_snapshot,storage_path_snapshot,drive_file_id_snapshot,sha256_snapshot,dokumenttyp_code)
  VALUES(s,1,'Serienbrief','digital_gebunden',l.file_name,'application/pdf','dokumente',path,l.drive_file_id,l.pdf_sha256,'serienbrief');
 END IF;
 UPDATE public.fr213_serial_letter SET document_id=d,generation_id=g,output_id=o,dispatch_id=s WHERE id=l.id RETURNING * INTO l;
 RETURN l;
END $fn$;

-- A serial-only output can be claimed by the appropriate specialist without general editing.
CREATE FUNCTION public.fr213_serial_output_scope(p_id bigint)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT public.fr212_actor_session_valid() AND EXISTS(
 SELECT 1 FROM public.fr213_serial_letter l JOIN public.kommunikationsvorgang k ON k.id=l.output_id
 WHERE k.id=p_id AND k.dokumenttyp='serienbrief' AND k.vorgangstyp IN ('mail','druck')
 AND public.ap02_has_effective_right(CASE WHEN k.vorgangstyp='mail' THEN 'vertrag.versenden' ELSE 'druck.verwalten' END)
 AND public.ap02_can_read_mitglied(k.mitglied_id)
 AND (k.parzelle_id IS NULL OR public.ap02_has_effective_right('parzelle.lesen') OR public.ap02_has_effective_right('vereinsdaten.alle_lesen') OR public.can_access_own_lease_parcel(k.parzelle_id)))
$fn$;
CREATE POLICY fr213_serial_unassigned_output_read ON public.kommunikationsvorgang FOR SELECT TO authenticated
USING (dokumenttyp='serienbrief' AND zugewiesen_an IS NULL AND status IN ('mail_bereit','druck_bereit','fehler') AND public.fr213_serial_output_scope(id));
CREATE FUNCTION public.fr213_serial_assign_output(p_id bigint,p_claim boolean)
RETURNS SETOF public.kommunikationsvorgang LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE k public.kommunikationsvorgang%ROWTYPE;
BEGIN
 IF p_claim IS NULL OR public.fr213_serial_output_scope(p_id) IS NOT TRUE THEN RAISE EXCEPTION 'Ausgabe nicht berechtigt' USING ERRCODE='42501'; END IF;
 SELECT * INTO k FROM public.kommunikationsvorgang WHERE id=p_id FOR UPDATE;
 IF p_claim IS NULL OR k.id IS NULL OR public.fr213_serial_output_scope(p_id) IS NOT TRUE THEN RAISE EXCEPTION 'Ausgabe nicht berechtigt' USING ERRCODE='42501'; END IF;
 IF k.status NOT IN ('mail_bereit','druck_bereit','fehler') OR (p_claim AND k.zugewiesen_an IS NOT NULL AND k.zugewiesen_an<>auth.uid()) OR (NOT p_claim AND k.zugewiesen_an IS DISTINCT FROM auth.uid()) THEN RAISE EXCEPTION 'Ausgabe nicht verfuegbar' USING ERRCODE='55000'; END IF;
 IF p_claim AND k.zugewiesen_an=auth.uid() THEN RETURN NEXT k; RETURN; END IF;
 UPDATE public.kommunikationsvorgang SET zugewiesen_an=CASE WHEN p_claim THEN auth.uid() ELSE NULL END WHERE id=p_id RETURNING * INTO k;
 RETURN NEXT k; RETURN;
END $fn$;
-- Prevent the old generic claim/release from bypassing the serial output rules.
DO $guard$
DECLARE s record; f text;
BEGIN
 FOR s IN SELECT * FROM (VALUES ('public.fr209_claim_kommunikationsvorgang(bigint)','fc5e4b2298b819f1235ad6016f08a334'),('public.fr209_release_kommunikationsvorgang(bigint)','e311cebfe0eb750471ea11cfd342cae4')) t(sig,hash) LOOP
  IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure(s.sig)) IS DISTINCT FROM s.hash THEN RAISE EXCEPTION 'SERIAL_CLAIM_BASE_MISMATCH'; END IF;
  f:=pg_get_functiondef(to_regprocedure(s.sig));
  IF (length(f)-length(replace(f,'WHERE v.id=p_id AND','')))/length('WHERE v.id=p_id AND')<>1 THEN RAISE EXCEPTION 'SERIAL_CLAIM_ANCHOR'; END IF;
  EXECUTE replace(f,'WHERE v.id=p_id AND','WHERE v.id=p_id AND NOT(v.dokumenttyp=''serienbrief'' AND v.vorgangstyp IN (''mail'',''druck'')) AND');
 END LOOP;
END $guard$;

-- Reuse the existing transport reservation and snapshot tables, but give serial
-- mail a separate guarded claim. No automatic resend after an ambiguous SMTP result.
CREATE FUNCTION public.fr213_claim_serial_mail(p_dispatch bigint)
RETURNS TABLE(id bigint,betreff text,mailtext text) LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE k public.kommunikationsvorgang%ROWTYPE; z public.versandinstanz%ROWTYPE;
BEGIN
 SELECT * INTO z FROM public.versandinstanz WHERE versandinstanz.id=p_dispatch AND vertragsart='serienbrief' FOR UPDATE;
 SELECT v.* INTO k FROM public.kommunikationsvorgang v WHERE v.id=z.kommunikationsvorgang_id FOR UPDATE;
 IF k.id IS NULL OR k.zugewiesen_an IS DISTINCT FROM auth.uid() OR public.fr213_serial_output_scope(k.id) IS NOT TRUE THEN RAISE EXCEPTION 'Versand nicht berechtigt' USING ERRCODE='42501'; END IF;
 IF k.vorgangstyp<>'mail' OR k.status NOT IN ('mail_bereit','fehler') OR z.status NOT IN ('bereit','fehler') OR z.revision<>k.revision
 OR NOT EXISTS(SELECT 1 FROM public.fr213_serial_letter l JOIN public.dokument d ON d.id=l.document_id WHERE l.dispatch_id=z.id AND l.output_id=k.id AND d.id=k.final_dokument_id AND d.archiviert_at IS NULL)
 OR EXISTS(SELECT 1 FROM public.fr209_mail_reservation r WHERE r.reservation_key LIKE 'contract:'||z.id||':%')
 THEN RAISE EXCEPTION 'Versand nicht beanspruchbar' USING ERRCODE='42501'; END IF;
 IF k.status='fehler' THEN UPDATE public.kommunikationsvorgang SET status='mail_bereit' WHERE kommunikationsvorgang.id=k.id; END IF;
 UPDATE public.kommunikationsvorgang SET status='wird_versendet',fehlertext=NULL WHERE kommunikationsvorgang.id=k.id;
 UPDATE public.versandinstanz SET status='wird_versendet',beansprucht_am=now(),beansprucht_von=auth.uid(),letzter_fehler=NULL WHERE versandinstanz.id=z.id;
 RETURN QUERY SELECT z.id,z.betreff_snapshot,z.text_snapshot;
 RETURN;
END $fn$;
CREATE FUNCTION public.fr213_reserve_serial_mail(p_dispatch bigint,p_recipient bigint,p_actor uuid,p_session uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
DECLARE k bigint;
BEGIN
 PERFORM public.fr213_bind_serial_actor(p_actor,p_session);
 SELECT z.kommunikationsvorgang_id INTO k FROM public.versandinstanz z WHERE z.id=p_dispatch AND z.vertragsart='serienbrief' AND z.status='wird_versendet' AND z.beansprucht_von=p_actor;
 IF k IS NULL OR public.fr213_serial_output_scope(k) IS NOT TRUE OR NOT EXISTS(
 SELECT 1 FROM public.kommunikationsvorgang v JOIN public.fr213_serial_letter l ON l.output_id=v.id
 JOIN public.dokument d ON d.id=l.document_id JOIN public.versandinstanz_empfaenger_snapshot e ON e.versandinstanz_id=l.dispatch_id
 JOIN public.mitglied m ON m.id=l.mitglied_id
 WHERE v.id=k AND v.status='wird_versendet' AND v.zugewiesen_an=p_actor AND v.final_dokument_id=d.id AND d.archiviert_at IS NULL
 AND l.dispatch_id=p_dispatch AND e.id=p_recipient AND e.mitglied_id=m.id AND e.status IN ('bereit','fehler') AND e.versand_erlaubt
 AND lower(btrim(m.email))=e.email_normalisiert AND (m.email_info_einwilligung OR m.email_rechnung_einwilligung)) THEN RETURN false; END IF;
 INSERT INTO public.fr209_mail_reservation(reservation_key,kind) VALUES('contract:'||p_dispatch||':'||p_recipient,'contract') ON CONFLICT DO NOTHING;
 RETURN FOUND;
END $fn$;
CREATE FUNCTION public.fr213_sync_serial_dispatch()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
BEGIN
 IF NEW.vertragsart<>'serienbrief' THEN RETURN NEW; END IF;
 IF NEW.status='versendet' AND OLD.status='wird_versendet' THEN
  UPDATE public.kommunikationsvorgang SET status='erledigt',versendet_am=NEW.versendet_am,versendet_von=NEW.beansprucht_von,fehlertext=NULL WHERE id=NEW.kommunikationsvorgang_id AND status='wird_versendet';
 ELSIF NEW.status='fehler' AND OLD.status='wird_versendet' THEN
  UPDATE public.kommunikationsvorgang SET status='fehler',fehlertext=NEW.letzter_fehler WHERE id=NEW.kommunikationsvorgang_id AND status='wird_versendet';
 ELSIF NEW.status='wird_versendet' AND NEW.letzter_fehler IS DISTINCT FROM OLD.letzter_fehler THEN
  UPDATE public.kommunikationsvorgang SET fehlertext=NEW.letzter_fehler WHERE id=NEW.kommunikationsvorgang_id AND status='wird_versendet';
 END IF;
 RETURN NEW;
END $fn$;
CREATE TRIGGER fr213_sync_serial_dispatch AFTER UPDATE ON public.versandinstanz FOR EACH ROW EXECUTE FUNCTION public.fr213_sync_serial_dispatch();

-- A specialist may download exactly the assigned serial output's PDF, not arbitrary documents.
CREATE FUNCTION public.fr213_serial_output_document(p_id bigint)
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT l.document_id FROM public.fr213_serial_letter l JOIN public.kommunikationsvorgang k ON k.id=l.output_id JOIN public.dokument d ON d.id=l.document_id
 WHERE k.id=p_id AND k.zugewiesen_an=auth.uid() AND d.archiviert_at IS NULL AND k.final_dokument_id=d.id AND public.fr213_serial_output_scope(k.id)
$fn$;
REVOKE ALL ON FUNCTION public.fr213_bind_serial_actor(uuid,uuid),public.fr213_assert_serial_access(text),public.fr213_begin_serial_run(uuid,uuid,uuid,text,jsonb,text,text,jsonb),public.fr213_load_serial_letter(uuid,uuid,uuid),public.fr213_reserve_serial_file(uuid,uuid,uuid,text,bigint,text,text),public.fr213_finish_serial_letter(uuid,uuid,uuid,text),public.fr213_reserve_serial_mail(bigint,bigint,uuid,uuid),public.fr213_sync_serial_dispatch(),public.fr213_list_serial_runs(uuid),public.fr213_serial_output_scope(bigint),public.fr213_serial_assign_output(bigint,boolean),public.fr213_claim_serial_mail(bigint),public.fr213_serial_output_document(bigint) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.fr213_begin_serial_run(uuid,uuid,uuid,text,jsonb,text,text,jsonb),public.fr213_load_serial_letter(uuid,uuid,uuid),public.fr213_reserve_serial_file(uuid,uuid,uuid,text,bigint,text,text),public.fr213_finish_serial_letter(uuid,uuid,uuid,text),public.fr213_reserve_serial_mail(bigint,bigint,uuid,uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.fr213_assert_serial_access(text),public.fr213_list_serial_runs(uuid),public.fr213_serial_output_scope(bigint),public.fr213_serial_assign_output(bigint,boolean),public.fr213_claim_serial_mail(bigint),public.fr213_serial_output_document(bigint) TO authenticated;
CREATE FUNCTION public.fr213_serial_dispatch_id(p_id bigint)
RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public
AS $fn$
 SELECT l.dispatch_id FROM public.fr213_serial_letter l JOIN public.kommunikationsvorgang k ON k.id=l.output_id
 WHERE k.id=p_id AND k.vorgangstyp='mail' AND k.zugewiesen_an=auth.uid() AND public.fr213_serial_output_scope(k.id)
$fn$;
REVOKE ALL ON FUNCTION public.fr213_serial_dispatch_id(bigint) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.fr213_serial_dispatch_id(bigint) TO authenticated;

-- v2 is published without replacing the active v1. The installer binds the exact
-- Git-verified artifact SHA-256 values before staging this migration.
INSERT INTO public.pdf_template_catalog(template_key,version,storage_bucket,storage_path,content_type,checksum,field_spec_path,field_spec_checksum,field_spec_version,renderer_version,status,aktiv,published_at)
VALUES('briefbogen-allgemein','v2','pdf-templates','templates/briefbogen-allgemein/v2/template.pdf','application/pdf','74337529df99797ee7ff6f683171cea932873b205d6fff6a3f387597f7f8bb35','templates/briefbogen-allgemein/v2/field-spec.json','a19a4340363e6b5f97e6a3e9deceb43e464894f954c0729d14ceed6ede35e38e','briefbogen-allgemein-field-spec/v2','top-left/v1','published',false,now());
