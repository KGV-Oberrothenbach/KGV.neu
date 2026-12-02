-- Ausschließlich SELECT; private Prüfsummen verbleiben lokal. Diagnostik/Keepalive/Edit-Locks ausgenommen.
SELECT 'AP09QUIET_'||md5(string_agg(tab||':'||n||':'||digest,';' ORDER BY tab))||'_END' AS marker FROM (
SELECT 'public.app_export_column_definition' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.app_export_column_definition t) q
UNION ALL
SELECT 'public.app_export_definition' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.app_export_definition t) q
UNION ALL
SELECT 'public.app_export_filter_definition' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.app_export_filter_definition t) q
UNION ALL
SELECT 'public.app_setting' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.app_setting t) q
UNION ALL
SELECT 'public.app_user' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.app_user t) q
UNION ALL
SELECT 'public.arbeitseinsatz' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.arbeitseinsatz t) q
UNION ALL
SELECT 'public.arbeitseinsatz_anmeldung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.arbeitseinsatz_anmeldung t) q
UNION ALL
SELECT 'public.arbeitsstunde' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.arbeitsstunde t) q
UNION ALL
SELECT 'public.arbeitsstunde_pruefverlauf' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.arbeitsstunde_pruefverlauf t) q
UNION ALL
SELECT 'public.auth_allowlist' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.auth_allowlist t) q
UNION ALL
SELECT 'public.auth_user_delete_lock' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.auth_user_delete_lock t) q
UNION ALL
SELECT 'public.bekanntmachung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.bekanntmachung t) q
UNION ALL
SELECT 'public.dokument' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.dokument t) q
UNION ALL
SELECT 'public.dokument_wartungsvertrag_zuordnung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.dokument_wartungsvertrag_zuordnung t) q
UNION ALL
SELECT 'public.dokumenttyp' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.dokumenttyp t) q
UNION ALL
SELECT 'public.dokumenttyp_wirkung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.dokumenttyp_wirkung t) q
UNION ALL
SELECT 'public.fachnummer_reservierung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.fachnummer_reservierung t) q
UNION ALL
SELECT 'public.hauptzaehler_messstelle' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.hauptzaehler_messstelle t) q
UNION ALL
SELECT 'public.historical_contract_operation' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.historical_contract_operation t) q
UNION ALL
SELECT 'public.historical_contract_stamp_lease' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.historical_contract_stamp_lease t) q
UNION ALL
SELECT 'public.impressum_funktion_slot' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.impressum_funktion_slot t) q
UNION ALL
SELECT 'public.jahresabschluss' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss t) q
UNION ALL
SELECT 'public.jahresabschluss_korrektur' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_korrektur t) q
UNION ALL
SELECT 'public.jahresabschluss_korrektur_position' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_korrektur_position t) q
UNION ALL
SELECT 'public.jahresabschluss_position' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_position t) q
UNION ALL
SELECT 'public.jahresabschluss_rechnung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_rechnung t) q
UNION ALL
SELECT 'public.jahresabschluss_rechnung_zuordnung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_rechnung_zuordnung t) q
UNION ALL
SELECT 'public.jahresabschluss_verbrauch' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_verbrauch t) q
UNION ALL
SELECT 'public.jahresabschluss_vorauszahlung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.jahresabschluss_vorauszahlung t) q
UNION ALL
SELECT 'public.kommunikationsvorgang' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.kommunikationsvorgang t) q
UNION ALL
SELECT 'public.kostenart' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.kostenart t) q
UNION ALL
SELECT 'public.mitglied' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitglied t) q
UNION ALL
SELECT 'public.mitglied_gesetzlicher_vertreter' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitglied_gesetzlicher_vertreter t) q
UNION ALL
SELECT 'public.mitglied_historische_korrektur' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitglied_historische_korrektur t) q
UNION ALL
SELECT 'public.mitglied_saison' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitglied_saison t) q
UNION ALL
SELECT 'public.mitglied_vereinsdokument_bereitstellung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitglied_vereinsdokument_bereitstellung t) q
UNION ALL
SELECT 'public.mitgliedsaufnahme_abstimmung_snapshot_berechtigung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitgliedsaufnahme_abstimmung_snapshot_berechtigung t) q
UNION ALL
SELECT 'public.mitgliedsaufnahme_abstimmung_snapshot_person' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitgliedsaufnahme_abstimmung_snapshot_person t) q
UNION ALL
SELECT 'public.mitgliedsaufnahme_abstimmung_stimme' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitgliedsaufnahme_abstimmung_stimme t) q
UNION ALL
SELECT 'public.mitgliedsaufnahme_vorstandsbearbeitung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitgliedsaufnahme_vorstandsbearbeitung t) q
UNION ALL
SELECT 'public.mitgliedschaftsbeendigung_audit' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.mitgliedschaftsbeendigung_audit t) q
UNION ALL
SELECT 'public.p11_pacht_aenderung_ausfuehrung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.p11_pacht_aenderung_ausfuehrung t) q
UNION ALL
SELECT 'public.pacht_daten_audit' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pacht_daten_audit t) q
UNION ALL
SELECT 'public.pacht_historische_berichtigung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pacht_historische_berichtigung t) q
UNION ALL
SELECT 'public.pacht_nachsorge' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pacht_nachsorge t) q
UNION ALL
SELECT 'public.pacht_nachsorge_ereignis' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pacht_nachsorge_ereignis t) q
UNION ALL
SELECT 'public.pacht_vertragsaenderung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pacht_vertragsaenderung t) q
UNION ALL
SELECT 'public.pachtende_audit' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pachtende_audit t) q
UNION ALL
SELECT 'public.pachtverhaeltnis' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pachtverhaeltnis t) q
UNION ALL
SELECT 'public.pachtverhaeltnis_beteiligung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pachtverhaeltnis_beteiligung t) q
UNION ALL
SELECT 'public.pachtvertragsfassung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pachtvertragsfassung t) q
UNION ALL
SELECT 'public.parzelle' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.parzelle t) q
UNION ALL
SELECT 'public.parzellen_begehung_feststellung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.parzellen_begehung_feststellung t) q
UNION ALL
SELECT 'public.parzellen_belegung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.parzellen_belegung t) q
UNION ALL
SELECT 'public.parzellen_protokoll' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.parzellen_protokoll t) q
UNION ALL
SELECT 'public.parzellen_protokoll_ablesung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.parzellen_protokoll_ablesung t) q
UNION ALL
SELECT 'public.pdf_template_catalog' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.pdf_template_catalog t) q
UNION ALL
SELECT 'public.prepared_contract_signatur' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.prepared_contract_signatur t) q
UNION ALL
SELECT 'public.prepared_contract_signatur_snapshot_person' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.prepared_contract_signatur_snapshot_person t) q
UNION ALL
SELECT 'public.prepared_contract_signatur_snapshot_quelle' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.prepared_contract_signatur_snapshot_quelle t) q
UNION ALL
SELECT 'public.saison' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.saison t) q
UNION ALL
SELECT 'public.serienbrief_vorlage' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.serienbrief_vorlage t) q
UNION ALL
SELECT 'public.serienbrief_vorlage_exportfeld' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.serienbrief_vorlage_exportfeld t) q
UNION ALL
SELECT 'public.serienbrief_vorlage_freifeld' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.serienbrief_vorlage_freifeld t) q
UNION ALL
SELECT 'public.termin' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.termin t) q
UNION ALL
SELECT 'public.umlageart' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.umlageart t) q
UNION ALL
SELECT 'public.vereinsdokument_fassung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsdokument_fassung t) q
UNION ALL
SELECT 'public.vereinsdokument_typ' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsdokument_typ t) q
UNION ALL
SELECT 'public.vereinsfunktion' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsfunktion t) q
UNION ALL
SELECT 'public.vereinsfunktion_besetzung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsfunktion_besetzung t) q
UNION ALL
SELECT 'public.vereinsfunktion_vertretung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsfunktion_vertretung t) q
UNION ALL
SELECT 'public.vereinsfunktion_verwendung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsfunktion_verwendung t) q
UNION ALL
SELECT 'public.vereinskonfiguration' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinskonfiguration t) q
UNION ALL
SELECT 'public.vereinsregelwerk' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vereinsregelwerk t) q
UNION ALL
SELECT 'public.versandinstanz' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.versandinstanz t) q
UNION ALL
SELECT 'public.versandinstanz_dokument_snapshot' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.versandinstanz_dokument_snapshot t) q
UNION ALL
SELECT 'public.versandinstanz_empfaenger_snapshot' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.versandinstanz_empfaenger_snapshot t) q
UNION ALL
SELECT 'public.versandinstanz_versuch' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.versandinstanz_versuch t) q
UNION ALL
SELECT 'public.vertragsversand_anlage_snapshot' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vertragsversand_anlage_snapshot t) q
UNION ALL
SELECT 'public.vertragsversand_vertragspartei_snapshot' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.vertragsversand_vertragspartei_snapshot t) q
UNION ALL
SELECT 'public.wartungsvertraege' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.wartungsvertraege t) q
UNION ALL
SELECT 'public.wartungsvertrag_dokument_workflow' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.wartungsvertrag_dokument_workflow t) q
UNION ALL
SELECT 'public.wartungsvertrag_folgeentscheidung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.wartungsvertrag_folgeentscheidung t) q
UNION ALL
SELECT 'public.wartungsvertrag_grundlegende_aenderung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.wartungsvertrag_grundlegende_aenderung t) q
UNION ALL
SELECT 'public.wartungsvertrag_zuordnungen' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.wartungsvertrag_zuordnungen t) q
UNION ALL
SELECT 'public.zaehler' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.zaehler t) q
UNION ALL
SELECT 'public.zaehler_ablesung' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.zaehler_ablesung t) q
UNION ALL
SELECT 'public.zaehlerwechsel_antrag' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM public.zaehlerwechsel_antrag t) q
UNION ALL
SELECT 'auth.users' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM auth.users t) q
UNION ALL
SELECT 'auth.identities' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM auth.identities t) q
UNION ALL
SELECT 'storage.buckets' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM storage.buckets t) q
UNION ALL
SELECT 'storage.objects' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM storage.objects t) q
UNION ALL
SELECT 'supabase_migrations.schema_migrations' AS tab,count(*) AS n,coalesce(md5(string_agg(h,',' ORDER BY h)),md5('')) AS digest FROM (SELECT md5(to_jsonb(t)::text) AS h FROM supabase_migrations.schema_migrations t) q
) inventory;
