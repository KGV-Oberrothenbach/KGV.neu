-- Bind in-flight membership applications before publishing another template.
alter table public.kommunikationsvorgang
  add column mitgliedsantrag_vorlage_version text;

update public.kommunikationsvorgang
set mitgliedsantrag_vorlage_version = 'v5'
where vorgangstyp = 'vertrag_signatur' and dokumenttyp = 'mitgliedsantrag'
  and status not in ('erledigt', 'archiviert', 'verworfen', 'abgebrochen');

create function public.bind_mitgliedsantrag_vorlage()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.mitgliedsantrag_vorlage_version is not null then
    if new.mitgliedsantrag_vorlage_version is distinct from old.mitgliedsantrag_vorlage_version then
      raise exception 'Die Vorlagenbindung des Mitgliedsantrags ist unveränderlich' using errcode = '55000';
    end if;
    if old.final_dokument_id is not null
       and new.final_dokument_id is distinct from old.final_dokument_id then
      raise exception 'Das Finaldokument des Mitgliedsantrags ist unveränderlich' using errcode = '55000';
    end if;
    return new;
  end if;

  if new.vorgangstyp = 'vertrag_signatur' and new.dokumenttyp = 'mitgliedsantrag'
     and new.status not in ('erledigt', 'archiviert', 'verworfen', 'abgebrochen') then
    -- New clients persist the explicit single-applicant contract before preview.
    -- Old clients omit it and continue on the published v5 path.
    new.mitgliedsantrag_vorlage_version := case
      when new.entwurf_daten->>'applicationKind' in ('aktiv', 'passiv', 'nebenmitglied') then 'v6'
      else 'v5'
    end;
  else
    new.mitgliedsantrag_vorlage_version := null;
  end if;
  return new;
end;
$$;

revoke all on function public.bind_mitgliedsantrag_vorlage() from public, anon, authenticated;

create trigger trg_bind_mitgliedsantrag_vorlage
before insert or update on public.kommunikationsvorgang
for each row execute function public.bind_mitgliedsantrag_vorlage();
