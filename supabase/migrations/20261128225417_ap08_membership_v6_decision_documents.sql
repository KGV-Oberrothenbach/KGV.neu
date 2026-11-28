-- Keep the existing decision, document and archive workflow. For v6, create
-- a separate letter for either outcome without modifying the signed application.
create or replace function public.ensure_aufnahmebestaetigung_dokumentvorgang(p_bearbeitung_id bigint)
returns public.kommunikationsvorgang
language plpgsql security definer set search_path=public,pg_temp as $$
declare
  v_bearbeitung public.mitgliedsaufnahme_vorstandsbearbeitung%rowtype;
  v_antrag public.kommunikationsvorgang%rowtype;
  v_mitglied public.mitglied%rowtype;
  v_dokumentvorgang public.kommunikationsvorgang%rowtype;
begin
  if auth.uid() is null or not public.kann_mitgliedsaufnahme_entscheiden() then
    raise exception 'Keine Berechtigung für die Aufnahmebestätigung.' using errcode='42501';
  end if;

  select * into v_bearbeitung
  from public.mitgliedsaufnahme_vorstandsbearbeitung
  where id=p_bearbeitung_id
  for update;
  if not found or v_bearbeitung.entscheidung not in ('angenommen', 'abgelehnt') then
    raise exception 'Ein Entscheidungsdokument benötigt eine abgeschlossene Aufnahmeentscheidung.' using errcode='23514';
  end if;

  select * into v_antrag
  from public.kommunikationsvorgang
  where id=v_bearbeitung.kommunikationsvorgang_id
  for key share;
  if not found or v_antrag.vorgangstyp<>'vertrag_signatur' or v_antrag.dokumenttyp<>'mitgliedsantrag' or v_antrag.status<>'erledigt' then
    raise exception 'Der ursprüngliche Mitgliedsantrag ist nicht abgeschlossen.' using errcode='23514';
  end if;

  select * into v_mitglied
  from public.mitglied
  where id=v_antrag.mitglied_id
  for key share;
  if not found
     or (v_bearbeitung.entscheidung='angenommen' and
         (v_mitglied.aufnahme_status<>'aufgenommen' or v_mitglied.mitglied_seit is null))
     or (v_bearbeitung.entscheidung='abgelehnt' and
         (v_antrag.mitgliedsantrag_vorlage_version is distinct from 'v6' or v_mitglied.aufnahme_status<>'abgelehnt')) then
    raise exception 'Der Mitgliedsstatus passt nicht zur Aufnahmeentscheidung.' using errcode='23514';
  end if;

  -- Serializes retries for the concrete original membership-application process.
  perform pg_advisory_xact_lock(v_antrag.id);
  select * into v_dokumentvorgang
  from public.kommunikationsvorgang
  where vorgangstyp='dokument_erzeugung'
    and dokumenttyp='aufnahmebestaetigung'
    and (entwurf_daten->>'mitgliedsantrag_kommunikationsvorgang_id')::bigint=v_antrag.id
  for update;
  if found then
    return v_dokumentvorgang;
  end if;

  insert into public.kommunikationsvorgang
    (vorgangstyp,dokumenttyp,status,mitglied_id,entwurf_daten,revision)
  values
    ('dokument_erzeugung','aufnahmebestaetigung','vorbereitet',v_mitglied.id,
     jsonb_build_object(
       'schema_version','kgv-aufnahmebestaetigung/v1',
       'template_key','aufnahmebestaetigung',
       'template_version','v1',
       'mitgliedsantrag_kommunikationsvorgang_id',v_antrag.id,
       'mitgliedsaufnahme_vorstandsbearbeitung_id',v_bearbeitung.id,
       'mitglied_id',v_mitglied.id,
       'entscheidung',v_bearbeitung.entscheidung,
       'entschieden_am',v_bearbeitung.entschieden_am,
       'aufnahme_am',v_mitglied.mitglied_seit
     ),
     1)
  returning * into v_dokumentvorgang;
  return v_dokumentvorgang;
end;
$$;

create or replace function public.entscheide_mitgliedsaufnahme(p_bearbeitung_id bigint,p_ergebnis text,p_weg text,p_sitzungsdatum date default null,p_begruendung text default null,p_aufnahmedatum date default null)
returns void language plpgsql security definer set search_path=public,pg_temp as $$
declare b public.mitgliedsaufnahme_vorstandsbearbeitung%rowtype; v public.kommunikationsvorgang%rowtype; m public.mitglied%rowtype; caller uuid:=auth.uid(); cnt integer; yes_cnt integer; v_expected text; v_reason text:=nullif(btrim(p_begruendung),'');
begin
 if caller is null or p_ergebnis not in ('annehmen','ablehnen') or p_weg not in ('einstimmig','vorstandssitzung') or (p_ergebnis='annehmen' and p_aufnahmedatum is null) then raise exception 'Ungültige Entscheidung oder fehlendes Aufnahmedatum' using errcode='23514'; end if;
 if p_weg='vorstandssitzung' and p_sitzungsdatum is null then raise exception 'Sitzungsdatum erforderlich' using errcode='23514'; end if;
 if p_ergebnis='ablehnen' and v_reason is null then raise exception 'Entscheidungsbegründung erforderlich' using errcode='23514'; end if;
 if not exists(select 1 from public.mitgliedsaufnahme_berechtigungen('mitgliedsaufnahme_entscheidung',current_date) x join public.app_user au on au.mitglied_id=x.mitglied_id where au.user_id=caller) then raise exception 'Keine aktuelle Entscheidungsberechtigung' using errcode='42501'; end if;
 select * into b from public.mitgliedsaufnahme_vorstandsbearbeitung where id=p_bearbeitung_id for update; if not found then raise exception 'Bearbeitung ist nicht offen' using errcode='40001'; end if;
 select * into v from public.kommunikationsvorgang where id=b.kommunikationsvorgang_id for update; if not found then raise exception 'Kommunikationsvorgang fehlt' using errcode='P0002'; end if;
 select * into m from public.mitglied where id=v.mitglied_id for update;
 v_expected:=case when p_ergebnis='annehmen' then 'angenommen' else 'abgelehnt' end;
 -- The decision, member update and confirmation shell commit atomically.
 if b.entscheidung<>'offen' then
   if b.entscheidung=v_expected and b.entscheidungsweg is not distinct from p_weg and b.sitzungsdatum is not distinct from p_sitzungsdatum
      and b.entscheidungsbegruendung is not distinct from (case when p_ergebnis='ablehnen' then v_reason else null end) and v.status='erledigt'
      and ((p_ergebnis='annehmen' and m.aufnahme_status='aufgenommen' and m.aktiv is not distinct from (v.mitgliedsantrag_vorlage_version is distinct from 'v6' or v.entwurf_daten->>'applicationKind' is distinct from 'passiv') and m.mitglied_seit=p_aufnahmedatum
            and exists(select 1 from public.kommunikationsvorgang d where d.vorgangstyp='dokument_erzeugung' and d.dokumenttyp='aufnahmebestaetigung' and (d.entwurf_daten->>'mitgliedsantrag_kommunikationsvorgang_id')::bigint=v.id))
           or (p_ergebnis='ablehnen' and m.aufnahme_status='abgelehnt' and m.aktiv is false and m.mitglied_seit is null)) then return; end if;
   raise exception 'Bearbeitung wurde bereits abweichend entschieden' using errcode='40001';
 end if;
 if v.status<>'letzte_pruefung' then raise exception 'Kommunikationsvorgang ist nicht abschließbar' using errcode='40001'; end if;
 select count(*),count(*) filter(where s.stimme='ja') into cnt,yes_cnt from public.mitgliedsaufnahme_abstimmung_snapshot_person sp left join lateral(select stimme from public.mitgliedsaufnahme_abstimmung_stimme where snapshot_person_id=sp.id order by version desc limit 1) s on true where sp.vorstandsbearbeitung_id=b.id;
 if p_weg='einstimmig' and (cnt=0 or yes_cnt<>cnt) then raise exception 'Einstimmiger Weg verlangt vollständige Ja-Abstimmung' using errcode='23514'; end if;
 if p_ergebnis='annehmen' then
   perform set_config('kgv.mitgliedsaufnahme_abschluss','1',true);
   update public.mitglied set aufnahme_status='aufgenommen',aktiv=true,mitglied_seit=p_aufnahmedatum where id=v.mitglied_id;
   perform public.complete_prepared_mitgliedsantrag_aus_entscheidung(v.id,v.revision,caller,p_aufnahmedatum);
   if v.mitgliedsantrag_vorlage_version='v6' and v.entwurf_daten->>'applicationKind'='passiv' then
     update public.mitglied set aktiv=false where id=v.mitglied_id;
   end if;
 else
   update public.mitglied set aufnahme_status='abgelehnt',aktiv=false,mitglied_seit=null where id=v.mitglied_id;
   update public.kommunikationsvorgang set status='erledigt',bearbeitet_von=caller where id=v.id;
 end if;
 update public.mitgliedsaufnahme_vorstandsbearbeitung set entscheidung=v_expected,entscheidungsweg=p_weg,sitzungsdatum=p_sitzungsdatum,entscheidungsbegruendung=case when p_ergebnis='ablehnen' then v_reason else null end,entschieden_am=now(),entschieden_von_auth_user_id=caller,updated_at=now() where id=b.id;
 if p_ergebnis='annehmen' or v.mitgliedsantrag_vorlage_version='v6' then
   perform public.ensure_aufnahmebestaetigung_dokumentvorgang(b.id);
 end if;
end; $$;

-- A manually captured representative is part of the frozen signed application.
-- Only v5 uses the historic auto-creation of a member for that representative.
do $migration$
declare
  fn constant regprocedure := 'public.complete_prepared_mitgliedsantrag_aus_entscheidung(bigint,integer,uuid,date)'::regprocedure;
  previous constant text := $anchor$rep:=v.entwurf_daten->'representative';$anchor$;
  replacement constant text := $anchor$rep:=case when v.mitgliedsantrag_vorlage_version='v6'
    and v.entwurf_daten#>>'{representative,mode}'='manual' then null else v.entwurf_daten->'representative' end;$anchor$;
  definition text := pg_get_functiondef(fn);
begin
  if length(definition)-length(replace(definition,previous,'')) <> length(previous) then
    raise exception 'Expected one representative resolution in %', fn;
  end if;
  execute replace(definition,previous,replacement);
end
$migration$;

-- Use the existing attachment and audit pipeline for decision letters.
-- A rejected application must never have an admission subject or message.
do $migration$
declare
  fn constant regprocedure := 'public.prepare_contract_dispatch_vor_phase12(bigint,bigint)'::regprocedure;
  previous constant text := $anchor$case when v.dokumenttyp='aufnahmebestaetigung' then 'Ihre Aufnahme in den Kleingartenverein' else 'Wichtige Unterlagen zu Ihrer Mitgliedschaft im Kleingartenverein' end,public.vertragsversand_mailtext_snapshot()$anchor$;
  replacement constant text := $anchor$case
    when v.dokumenttyp='aufnahmebestaetigung' and v.entwurf_daten->>'entscheidung'='abgelehnt' then 'Entscheidung zu Ihrem Mitgliedsantrag'
    when v.dokumenttyp='aufnahmebestaetigung' then 'Ihre Aufnahme in den Kleingartenverein'
    else 'Wichtige Unterlagen zu Ihrer Mitgliedschaft im Kleingartenverein' end,
    case when v.dokumenttyp='aufnahmebestaetigung' and v.entwurf_daten->>'entscheidung'='abgelehnt'
      then 'Das Schreiben mit der Entscheidung zu Ihrem Mitgliedsantrag finden Sie im Anhang.'
      else public.vertragsversand_mailtext_snapshot() end$anchor$;
  definition text := pg_get_functiondef(fn);
begin
  if length(definition)-length(replace(definition,previous,'')) <> length(previous) then
    raise exception 'Expected one dispatch message in %', fn;
  end if;
  execute replace(definition,previous,replacement);
end
$migration$;
