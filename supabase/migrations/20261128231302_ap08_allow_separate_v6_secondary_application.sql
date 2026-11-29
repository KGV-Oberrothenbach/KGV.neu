-- Keep the legacy v5 admission rules and allow a separate v6 application for
-- the secondary member, provided the linked main membership is admitted.
do $migration$
declare
  fn constant regprocedure := 'public.prepare_mitglied_fuer_neuen_mitgliedsantrag()'::regprocedure;
  previous constant text := $anchor$if not found or v_mitglied.hauptmitglied_id is not null then$anchor$;
  replacement constant text := $anchor$if not found
    or (new.mitgliedsantrag_vorlage_version is distinct from 'v6' and v_mitglied.hauptmitglied_id is not null)
    or (new.mitgliedsantrag_vorlage_version = 'v6' and (
      (new.entwurf_daten->>'applicationKind' = 'nebenmitglied') is distinct from (v_mitglied.hauptmitglied_id is not null)
      or (v_mitglied.hauptmitglied_id is not null and not exists (
        select 1 from public.mitglied h
        where h.id=v_mitglied.hauptmitglied_id and h.hauptmitglied_id is null
          and h.aufnahme_status='aufgenommen' and h.mitglied_ende is null
      ))
    )) then$anchor$;
  definition text := pg_get_functiondef(fn);
begin
  if length(definition)-length(replace(definition,previous,'')) <> length(previous) then
    raise exception 'Expected one membership application guard in %', fn;
  end if;
  execute replace(definition,previous,replacement);
end
$migration$;

alter table public.kommunikationsvorgang
add constraint mitgliedsantrag_v6_einzelantrag check (
  mitgliedsantrag_vorlage_version is distinct from 'v6'
  or (
    vorgangstyp='vertrag_signatur' and dokumenttyp='mitgliedsantrag'
    and entwurf_daten->>'applicationKind' in ('aktiv','passiv','nebenmitglied')
    and entwurf_daten->'includeSecondaryMember'='false'::jsonb
  ) is true
);
