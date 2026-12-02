-- Ausschliesslich SELECT. Ausgabe enthaelt private Datei-IDs und bleibt lokal.
WITH refs(source,ref,bytes,mime) AS (
 SELECT 'dokument.drive_file_id',drive_file_id,size_bytes,mime_type FROM public.dokument
 UNION ALL SELECT 'historical_contract_operation.drive_file_id',drive_file_id,NULL::bigint,NULL::text FROM public.historical_contract_operation
 UNION ALL SELECT 'parzellen_protokoll_ablesung.foto_drive_file_id',foto_drive_file_id,NULL,NULL FROM public.parzellen_protokoll_ablesung
 UNION ALL SELECT 'versandinstanz_dokument_snapshot.drive_file_id_snapshot',drive_file_id_snapshot,NULL,NULL FROM public.versandinstanz_dokument_snapshot
 UNION ALL SELECT 'vertragsversand_anlage_snapshot.drive_file_id_snapshot',drive_file_id_snapshot,NULL,NULL FROM public.vertragsversand_anlage_snapshot
 UNION ALL SELECT 'zaehler.einbau_foto_drive_file_id',einbau_foto_drive_file_id,NULL,NULL FROM public.zaehler
 UNION ALL SELECT 'zaehler_ablesung.foto_drive_file_id',foto_drive_file_id,NULL,NULL FROM public.zaehler_ablesung
 UNION ALL SELECT 'zaehlerwechsel_antrag.ausbau_foto_drive_file_id',ausbau_foto_drive_file_id,NULL,NULL FROM public.zaehlerwechsel_antrag
 UNION ALL SELECT 'zaehlerwechsel_antrag.einbau_foto_drive_file_id',einbau_foto_drive_file_id,NULL,NULL FROM public.zaehlerwechsel_antrag
)
SELECT 'AP09DRV_' || replace(encode(convert_to(jsonb_build_object('source',source,'ref',btrim(ref),'bytes',bytes,'mime',mime)::text,'UTF8'),'base64'),E'\n','') || '_END' AS marker
FROM refs WHERE nullif(btrim(ref),'') IS NOT NULL ORDER BY source,ref;
