-- Only replace the verified hard-coded version at the new-renewal boundary.
-- Existing rows, signed documents, idempotent retry branch and grants stay unchanged.
DO $migration$
DECLARE
  original text;
  changed text;
  declare_anchor constant text := 'v_contract public.wartungsvertraege%rowtype;';
  insert_anchor constant text := '  insert into public.kommunikationsvorgang(vorgangstyp,dokumenttyp,status,mitglied_id,wartungsvertrag_zuordnung_id,entwurf_daten,revision,zugewiesen_an)';
  version_anchor constant text := '''template_key'',''wartungsvertrag-verlaengerung'',''template_version'',''v1''';
BEGIN
  SELECT pg_get_functiondef('public.verlaengere_wartungsvertrag(bigint,date,date,text)'::regprocedure) INTO STRICT original;
  IF (length(original)-length(replace(original,declare_anchor,'')))/length(declare_anchor) <> 1
    OR (length(original)-length(replace(original,insert_anchor,'')))/length(insert_anchor) <> 1
    OR (length(original)-length(replace(original,version_anchor,'')))/length(version_anchor) <> 1
    OR strpos(original, 'return query select v_dec.id,v_neu.id,v_dec.kommunikationsvorgang_id,v_workflow.id,v_neu.vertragspartei_mitglied_id; return;') = 0
    OR strpos(original, 'public.ist_wartungsvertrag_entscheidung_berechtigt()') = 0 THEN
    RAISE EXCEPTION 'Unexpected renewal function definition; stop migration';
  END IF;
  changed := replace(original,declare_anchor,declare_anchor || ' v_template_version text;');
  changed := replace(changed,insert_anchor,$code$  select version into strict v_template_version from public.pdf_template_catalog
    where template_key='wartungsvertrag-verlaengerung' and status='published' and aktiv;
  if v_template_version not in ('v1','v3') then raise exception 'Nicht unterstützte veröffentlichte Verlängerungsvorlage.' using errcode='23514'; end if;
$code$ || insert_anchor);
  changed := replace(changed,version_anchor,'''template_key'',''wartungsvertrag-verlaengerung'',''template_version'',v_template_version');
  EXECUTE changed;
END $migration$;
