-- Production cleanup executed on 2026-12-24; replay safely does nothing where the obsolete slots are absent.
DO $cleanup$
DECLARE
  old_ids bigint[];
  old_bes_ids bigint[];
  active_id bigint;
  affected integer;
BEGIN
  LOCK TABLE public.vereinsfunktion, public.vereinsfunktion_besetzung, public.vereinsfunktion_verwendung, public.vereinsfunktion_fachrecht, public.vereinsfunktion_vertretung, public.mitgliedsaufnahme_abstimmung_snapshot_berechtigung, public.prepared_contract_signatur, public.prepared_contract_signatur_snapshot_quelle IN SHARE ROW EXCLUSIVE MODE;
  -- Demo and new installations already have no obsolete slots. Never recreate them.
  IF NOT EXISTS (SELECT 1 FROM public.vereinsfunktion WHERE schluessel IN ('bauausschuss_1','bauausschuss_2','bauausschuss_3')) THEN RETURN; END IF;
  SELECT array_agg(id) INTO old_ids FROM public.vereinsfunktion WHERE schluessel IN ('bauausschuss_1','bauausschuss_2','bauausschuss_3') AND NOT aktiv AND NOT erlaubt_mehrfachbesetzung;
  IF coalesce(cardinality(old_ids),0) <> 3 THEN RAISE EXCEPTION 'Unexpected obsolete function state'; END IF;
  SELECT id INTO STRICT active_id FROM public.vereinsfunktion WHERE schluessel='bauausschuss' AND aktiv AND erlaubt_mehrfachbesetzung;
  IF (SELECT count(*) FROM public.vereinsfunktion_besetzung WHERE vereinsfunktion_id=active_id AND gueltig_ab<=current_date AND (gueltig_bis IS NULL OR gueltig_bis>=current_date)) <> 3 THEN RAISE EXCEPTION 'Unexpected active seats'; END IF;
  SELECT array_agg(id) INTO old_bes_ids FROM public.vereinsfunktion_besetzung WHERE vereinsfunktion_id=ANY(old_ids);
  IF coalesce(cardinality(old_bes_ids),0) <> 3 OR EXISTS (
    SELECT 1 FROM public.vereinsfunktion_besetzung b WHERE b.id=ANY(old_bes_ids) AND
    (b.gueltig_bis IS NULL OR b.gueltig_bis>=current_date OR NOT EXISTS (
      SELECT 1 FROM public.vereinsfunktion_besetzung a WHERE a.vereinsfunktion_id=active_id AND a.mitglied_id=b.mitglied_id AND a.gueltig_ab<=current_date AND (a.gueltig_bis IS NULL OR a.gueltig_bis>=current_date)))
  ) THEN RAISE EXCEPTION 'Historical seats not safely consolidated'; END IF;
  IF EXISTS (SELECT 1 FROM public.vereinsfunktion_vertretung WHERE vertreter_besetzung_id=ANY(old_bes_ids) OR vertretene_besetzung_id=ANY(old_bes_ids))
  OR EXISTS (SELECT 1 FROM public.vereinsfunktion_fachrecht WHERE vereinsfunktion_schluessel IN ('bauausschuss_1','bauausschuss_2','bauausschuss_3'))
  OR EXISTS (SELECT 1 FROM public.mitgliedsaufnahme_abstimmung_snapshot_berechtigung WHERE vereinsfunktion_id=ANY(old_ids) OR vertretene_vereinsfunktion_id=ANY(old_ids) OR vereinsfunktion_besetzung_id=ANY(old_bes_ids) OR vertretene_besetzung_id=ANY(old_bes_ids))
  OR EXISTS (SELECT 1 FROM public.prepared_contract_signatur WHERE vereinsfunktion_id=ANY(old_ids) OR vertretene_vereinsfunktion_id=ANY(old_ids) OR vereinsfunktion_besetzung_id=ANY(old_bes_ids) OR vertretene_besetzung_id=ANY(old_bes_ids))
  OR EXISTS (SELECT 1 FROM public.prepared_contract_signatur_snapshot_quelle WHERE vereinsfunktion_id=ANY(old_ids) OR vertretene_vereinsfunktion_id=ANY(old_ids) OR vereinsfunktion_besetzung_id=ANY(old_bes_ids) OR vertretene_besetzung_id=ANY(old_bes_ids))
  THEN RAISE EXCEPTION 'External dependencies found'; END IF;
  IF (SELECT count(*) FROM public.vereinsfunktion_verwendung WHERE vereinsfunktion_id=ANY(old_ids)) <> 3 THEN RAISE EXCEPTION 'Unexpected use count'; END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE (tgrelid='public.vereinsfunktion'::regclass AND tgname='trg_fr210_vf_block_delete' OR tgrelid='public.vereinsfunktion_besetzung'::regclass AND tgname='trg_fr210_vf_besetzung_block_delete') AND tgenabled='O') <> 2 THEN RAISE EXCEPTION 'Unexpected trigger state'; END IF;
  ALTER TABLE public.vereinsfunktion DISABLE TRIGGER trg_fr210_vf_block_delete;
  ALTER TABLE public.vereinsfunktion_besetzung DISABLE TRIGGER trg_fr210_vf_besetzung_block_delete;
  DELETE FROM public.vereinsfunktion_verwendung WHERE vereinsfunktion_id=ANY(old_ids);
  GET DIAGNOSTICS affected=ROW_COUNT;
  IF affected<>3 THEN RAISE EXCEPTION 'Unexpected deleted use count'; END IF;
  DELETE FROM public.vereinsfunktion_besetzung WHERE id=ANY(old_bes_ids);
  GET DIAGNOSTICS affected=ROW_COUNT;
  IF affected<>3 THEN RAISE EXCEPTION 'Unexpected deleted seat count'; END IF;
  DELETE FROM public.vereinsfunktion WHERE id=ANY(old_ids);
  GET DIAGNOSTICS affected=ROW_COUNT;
  IF affected<>3 THEN RAISE EXCEPTION 'Unexpected deleted function count'; END IF;
  ALTER TABLE public.vereinsfunktion_besetzung ENABLE TRIGGER trg_fr210_vf_besetzung_block_delete;
  ALTER TABLE public.vereinsfunktion ENABLE TRIGGER trg_fr210_vf_block_delete;
  IF EXISTS (SELECT 1 FROM public.vereinsfunktion WHERE schluessel IN ('bauausschuss_1','bauausschuss_2','bauausschuss_3')) OR (SELECT count(*) FROM public.vereinsfunktion_besetzung WHERE vereinsfunktion_id=active_id AND gueltig_ab<=current_date AND (gueltig_bis IS NULL OR gueltig_bis>=current_date))<>3 THEN RAISE EXCEPTION 'Cleanup postcondition failed'; END IF;
END
$cleanup$;
