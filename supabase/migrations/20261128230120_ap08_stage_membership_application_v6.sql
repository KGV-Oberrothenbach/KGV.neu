-- Stage the immutable v6 template for explicit, version-bound test workflows.
-- Keep v5 active until the signed application and decision paths are accepted.
do $migration$
begin
  if not exists (
    select 1 from public.pdf_template_catalog
    where template_key='mitgliedsantrag' and version='v5' and status='published' and aktiv
  ) then
    raise exception 'Membership application v5 must stay active during v6 staging';
  end if;

  if not exists (
    select 1 from storage.objects where bucket_id='pdf-templates'
      and name='templates/mitgliedsantrag/v6/template.pdf'
      and metadata->>'size'='2846067' and metadata->>'mimetype'='application/pdf'
  ) or not exists (
    select 1 from storage.objects where bucket_id='pdf-templates'
      and name='templates/mitgliedsantrag/v6/field-spec.json'
      and metadata->>'size'='7621' and metadata->>'mimetype'='application/json'
  ) then
    raise exception 'Missing or inconsistent membership application v6 asset';
  end if;

  insert into public.pdf_template_catalog (
    template_key,version,storage_bucket,storage_path,content_type,checksum,
    field_spec_path,field_spec_checksum,field_spec_version,renderer_version,status,aktiv,published_at
  ) values (
    'mitgliedsantrag','v6','pdf-templates','templates/mitgliedsantrag/v6/template.pdf','application/pdf',
    '26a41188c00f4efdefa9a66b448ef21f34354ae79d2d734690edcd8e13e4a5ac',
    'templates/mitgliedsantrag/v6/field-spec.json',
    'ddab85527e4a6a728ac93e6f75c4cee7affdd61460855dab3bf8f1b48eb464a6',
    'mitgliedsantrag-field-spec/v6','top-left/v1','published',false,now()
  );
end
$migration$;
