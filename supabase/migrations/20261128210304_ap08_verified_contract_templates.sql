-- AP08: publish the three verified immutable contract templates.
-- Upload and verify all six objects before applying. Demo acceptance first.
-- Keep previous published versions and all signed documents unchanged.
do $migration$
declare r record;
begin
  lock table public.pdf_template_catalog in share row exclusive mode;
  lock table public.kommunikationsvorgang in share row exclusive mode;
  if exists(select 1 from public.kommunikationsvorgang
    where dokumenttyp in ('pachtvertrag','wartungsvertrag','wartungsvertrag_verlaengerung','wartungsvertrag-verlaengerung')
      and status not in ('erledigt','archiviert','verworfen','abgebrochen')) then
    raise exception 'Open contract workflow';
  end if;
  for r in select * from (values
    ('pachtvertrag','v9','v11','d51dd0145988778dde7827baf4f4e812350300dba4b96c3c61fb2c7d07838fef','a5de97a56203b0e2b1671be179dd3b331f20af7e168c7f5f14f750ed37b8c33a',2848131,9364),
    ('wartungsvertrag','v1','v3','e5f72672f12eab457369be1f4c712da3094f0e5a2da9b91a048b6f22dff8a64a','a4631d6a3c5f07986df338e1f68c072b9a0dd157f567c5a41dff353392e2cc55',2852456,3176),
    ('wartungsvertrag-verlaengerung','v1','v3','6771dfe6a902d366e660b353b593a4f8a83995ce4fce5e4b44735087caac0df5','2805ee3cab5eaa30d8e469ab80fd38721062a92c8e1a832b8daf825fa2e2cd81',2847612,2272)
  ) as v(k,oldv,newv,pdfsha,fieldsha,pdfsize,fieldsize) loop
    if not exists(select 1 from public.pdf_template_catalog where template_key=r.k and version=r.oldv and aktiv and status='published')
       or exists(select 1 from public.pdf_template_catalog where template_key=r.k and version=r.newv) then
      raise exception 'Unexpected catalog state';
    end if;
    if not exists(select 1 from storage.objects where bucket_id='pdf-templates'
      and name='templates/'||r.k||'/'||r.newv||'/template.pdf' and metadata->>'size'=r.pdfsize::text and metadata->>'mimetype'='application/pdf')
       or not exists(select 1 from storage.objects where bucket_id='pdf-templates'
      and name='templates/'||r.k||'/'||r.newv||'/field-spec.json' and metadata->>'size'=r.fieldsize::text and metadata->>'mimetype'='application/json') then
      raise exception 'Missing or inconsistent asset';
    end if;
    update public.pdf_template_catalog set aktiv=false where template_key=r.k and version=r.oldv and aktiv;
    insert into public.pdf_template_catalog(template_key,version,storage_bucket,storage_path,content_type,checksum,field_spec_path,field_spec_checksum,field_spec_version,renderer_version,status,aktiv,published_at)
    values(r.k,r.newv,'pdf-templates','templates/'||r.k||'/'||r.newv||'/template.pdf','application/pdf',r.pdfsha,'templates/'||r.k||'/'||r.newv||'/field-spec.json',r.fieldsha,r.k||'-field-spec/'||r.newv,'top-left/v1','published',true,now());
  end loop;
  if (select count(*) from public.pdf_template_catalog where aktiv and (template_key,version) in (('pachtvertrag','v11'),('wartungsvertrag','v3'),('wartungsvertrag-verlaengerung','v3')))<>3 then
    raise exception 'Activation invariant failed';
  end if;
end $migration$;
