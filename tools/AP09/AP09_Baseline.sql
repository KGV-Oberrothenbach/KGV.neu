SELECT concat('AP09BASE_', (SELECT count(*) FROM supabase_migrations.schema_migrations),'_',
(SELECT md5(string_agg(version,',' ORDER BY version)) FROM supabase_migrations.schema_migrations),'_',
(SELECT count(*) FROM public.mitglied),'_',(SELECT count(*) FROM public.parzelle),'_',
(SELECT count(*) FROM public.zaehler),'_',(SELECT count(*) FROM public.pachtverhaeltnis),'_',
(SELECT count(*) FROM public.dokument),'_',(SELECT count(*) FROM auth.users),'_',
(SELECT count(*) FROM public.app_user),'_',(SELECT count(*) FROM public.kommunikationsvorgang),'_',
(SELECT count(*) FROM storage.objects),'_',(SELECT count(*) FROM public.pdf_template_catalog),'_',
(SELECT md5(string_agg(concat_ws('|',user_id,mitglied_id,role,permission_grants,permission_revocations,is_protected),';' ORDER BY user_id)) FROM public.app_user),'_END') AS checkpoint;
