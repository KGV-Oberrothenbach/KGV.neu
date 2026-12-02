-- Nur der neu erstellte isolierte Replay-Stack, niemals eine Remote-Datenbank.
BEGIN;
DO $guard$ BEGIN
 IF (SELECT count(*) FROM supabase_migrations.schema_migrations)<>255
 OR (SELECT count(*) FROM public.mitglied WHERE id BETWEEN 89001 AND 89097 AND vorname='Synthetisch')<>97
 OR (SELECT count(*) FROM auth.users WHERE email LIKE 'ap09-replay-%@example.invalid')<>12
 OR (SELECT count(*) FROM auth.users)<>12
 OR EXISTS(SELECT 1 FROM public.kommunikationsvorgang)
 THEN RAISE EXCEPTION 'AP09 kein isolierter synthetischer Bestand'; END IF;
END $guard$;
-- Nur lokale Testmetadaten: historisch vorbesetzte Katalogzeilen auf VDB-Ausgangsstand bringen.
-- Kein Eingriff in die produktiven Schutztrigger. Sie werden im selben lokalen SQL-Block wieder aktiviert.
\echo AP09STEP_CATALOG_FIXTURE
CREATE TEMP TABLE ap09_expected_catalog(k text,v text,pdfsha text,fieldsha text,renderer text,status text,active boolean) ON COMMIT DROP;
INSERT INTO ap09_expected_catalog VALUES
('aufnahmebestaetigung','v1','74337529df99797ee7ff6f683171cea932873b205d6fff6a3f387597f7f8bb35','0341437f905033be471f5caa5dda3484c26ae2cc1cc86f5922fa1ffec6e1eb0e','top-left/v1','published',true),
('briefbogen-allgemein','v1','f0ad77f3edfbf27973a147382a354645f667b9cd811f9c0dc93b94eb492a58ad','b829250ca6a8ad7fb229567a6e119c62e5fb781883e950ab6dce59096219b430','top-left/v1','published',true),
('export-allgemein','v1','05c43ad11087a083d3164be803653dc8f0ddee39911befad029fdd4197727c0b','3459429f728ae7ba28919f10482b9443b6c3a9f051b99418c1519ca2c296df1c','top-left/v1','published',false),
('export-allgemein','v2','5f291e6c7a78bf16aa954c67c61372a55529b2af07a678df45006e2f3ccec741','3459429f728ae7ba28919f10482b9443b6c3a9f051b99418c1519ca2c296df1c','top-left/v1','published',false),
('export-allgemein','v3','5f291e6c7a78bf16aa954c67c61372a55529b2af07a678df45006e2f3ccec741','8d526a6e7ebf7180dad5c6e33ad98141ce48f985b0d846c4f8319b504c1675cd','top-left/v1','published',true),
('mitgliedsantrag','v1','0708b3438813c7b38eb462e1ad8b11585c9199e97587f9f2ef081b2f16981e7c','fe00eac69cdbf7bb4343d91f2e9895aeec7131adc2e7adf77a8944fae5bf26ed','pdfsharpcore-ma/v1','published',false),
('mitgliedsantrag','v4','9a543f2a7fc5471cca2a5e96d9dccb73f953380f8fdbec16149418b80e2a230b','1a467e37adf3c54f606961c3ad8b87f96fb6ffeae56887445f96857bc4297b6f','top-left/v1','published',false),
('mitgliedsantrag','v5','9a543f2a7fc5471cca2a5e96d9dccb73f953380f8fdbec16149418b80e2a230b','0aeee9220dae775bb9b2b662d5ce849b339ca5fbf6b4cde03ad7ad558d27f0ff','top-left/v1','published',true),
('pachtvertrag','v4','8db3d9a87c70af931d8571c86c4bee1991d9dcd41e95dd5247c0adf72d791917','5925b54ab2831503940921dd4104701d9c2e2985e6e0eff8d1b169f63b17a0a8','top-left/v1','published',false),
('pachtvertrag','v5','31749f1546c186960808b60a609eaac1dc29f488fff080fdaa590472e0d8b165','0c688da1910b40c06d3421fc603f777ee418d8e8fa4c59c8254db47cd3ae5483','top-left/v1','published',false),
('pachtvertrag','v6','21e3a0529abeab8e832c165fc65f7b8e5b05f01d16ca630bba56a72ac00f8438','42db399945ad8004b674e451ff5827c10ab2a5e774a91e6c2438452f695446c7','top-left/v1','published',false),
('pachtvertrag','v7','d89d6d02b1268acc77990fd9158e9f8f22fa900c725c5ed89fb67790960fdb25','cca945bcdb74832e9db567ec6670ab3869f44fd61ef079d104dc7fe7987d213a','top-left/v1','published',false),
('pachtvertrag','v8','0fa618ce6405e570c7a1de1588ad31df89029e7daf89ee2259d3106874277940','32951dc11bb57c2ca3fc9278ba01818cccdbd25a15deac7b2c7b823c93bbe666','top-left/v1','published',false),
('pachtvertrag','v9','0fa618ce6405e570c7a1de1588ad31df89029e7daf89ee2259d3106874277940','1b9833e769812c9949b6fbc888507398aad2afa49ac6b481ec9f1805dfa52032','top-left/v1','published',true),
('wartungsvertrag-verlaengerung','v1','7f1ea293d872fd5762b4a5c24210b5cc4cd0d1ad843463c1b15785d798e281b2','132e0ee7022f7664eca722da09b9b743c9c620074252640709bdaa7b0828beed','top-left/v1','published',true),
('wartungsvertrag','v1','7fe8ee60173e9634f1f299f24e1e42f8c64e6bc5efd285e5b07d8f0ce027a050','ad601d1250cc18237821b2d764ad4a0a3625022972a4e9dc93c2f53a8cb55638','top-left/v1','published',true),
('wartungsvertrag','v2','7fe8ee60173e9634f1f299f24e1e42f8c64e6bc5efd285e5b07d8f0ce027a050','13ce4cd971cd48a4f75bb5f08f325d335ffb6805789d531e320ae775abefb755','top-left/v1','draft',false),
('wartungsvertrag-verlaengerung','v2','7f1ea293d872fd5762b4a5c24210b5cc4cd0d1ad843463c1b15785d798e281b2','b13024a353b10415482ad03887e8cf0e88b2be2cb660d42ac149fe4c32e1b865','top-left/v1','draft',false);
ALTER TABLE public.pdf_template_catalog DISABLE TRIGGER USER;
DELETE FROM public.pdf_template_catalog c WHERE NOT EXISTS(SELECT 1 FROM ap09_expected_catalog e WHERE e.k=c.template_key AND e.v=c.version);
UPDATE public.pdf_template_catalog SET aktiv=false WHERE aktiv;
INSERT INTO public.pdf_template_catalog(template_key,version,storage_bucket,storage_path,content_type,checksum,field_spec_path,field_spec_checksum,field_spec_version,renderer_version,status,aktiv)
SELECT k,v,'pdf-templates','templates/'||k||'/'||v||'/template.pdf','application/pdf',pdfsha,'templates/'||k||'/'||v||'/field-spec.json',fieldsha,k||'-field-spec/'||v,renderer,status,active FROM ap09_expected_catalog WHERE true
ON CONFLICT(template_key,version) DO UPDATE SET checksum=excluded.checksum,field_spec_checksum=excluded.field_spec_checksum,field_spec_version=excluded.field_spec_version,renderer_version=excluded.renderer_version,status=excluded.status,aktiv=excluded.aktiv;
ALTER TABLE public.pdf_template_catalog ENABLE TRIGGER USER;
\echo AP09STEP_CATALOG_COUNTS
DO $guard$ BEGIN
 IF (SELECT count(*) FROM public.pdf_template_catalog)<>18 OR (SELECT count(*) FROM public.pdf_template_catalog WHERE aktiv)<>7
 THEN RAISE EXCEPTION 'AP09 synthetischer Vorlagen-Ausgangsbestand abweichend'; END IF;
END $guard$;
COMMIT;
SELECT 'AP09_ANCHORS_OK';
