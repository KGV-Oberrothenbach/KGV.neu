-- R04: expose legacy occupancy separately; no backfill or production data mutation.
-- Only an explicitly submitted historical contract may bind an existing occupancy.
alter table public.historical_contract_operation add column if not exists legacy_belegung_ids bigint[];

-- Both existing registration overloads also retain the occupancy invariant.
-- This does not alter their RPC signatures or their existing permission checks.
create or replace function public.r04_historical_occupancy_snapshot(p_lease_ids bigint[],p_lock boolean)
returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare v_parcels bigint[]; v_parcel bigint; v_snapshot jsonb;
begin
  v_parcels:=array(select distinct r.parzelle_id from public.pachtverhaeltnis r where r.id=any(p_lease_ids) order by r.parzelle_id);
  if p_lock then
    foreach v_parcel in array v_parcels loop
      perform pg_advisory_xact_lock(hashtextextended('pachtverhaeltnis:parzelle:'||v_parcel::text,0));
    end loop;
    perform b.id from public.parzellen_belegung b where b.parzelle_id=any(v_parcels) order by b.id for update;
  end if;
  select coalesce(jsonb_object_agg(b.id::text,to_jsonb(b)),'{}'::jsonb) into v_snapshot
    from public.parzellen_belegung b where b.parzelle_id=any(v_parcels);
  return v_snapshot;
end; $$;
revoke all on function public.r04_historical_occupancy_snapshot(bigint[],boolean) from public,anon,authenticated;

create or replace function public.register_historischen_pachtvertrag(
 p_dokument_id bigint,p_dokumenttyp_code text,p_vertragsdatum date,p_unterzeichnet boolean,p_pachtverhaeltnis_ids bigint[],
 p_vorherige_enddaten jsonb default '{}',p_mitglied_seit_korrektur_mitglied_id bigint default null,p_mitglied_seit_korrektur_datum date default null,
 p_vertragspartei_mitglied_ids bigint[] default null,p_mitgliedschaftsenden jsonb default '[]',p_aktiv_status_aenderungen jsonb default '[]')
returns table(dokument_id bigint,dokumenttyp_id bigint,pachtverhaeltnis_id bigint,pachtvertragsfassung_id bigint,historische_vertragsnummer integer)
language plpgsql security definer set search_path=public,pg_temp as $$
declare v_occupancy jsonb;
begin
 if not coalesce(public.can_register_historical_contracts(),false) then raise exception 'Altvertragsberechtigung fehlt.' using errcode='42501'; end if;
 if exists(select 1 from public.historical_contract_operation o where o.document_id=p_dokument_id) then
 raise exception 'Dieser Vertrag benötigt seine ursprüngliche Vorgangs-ID.' using errcode='22023'; end if;
 v_occupancy:=public.r04_historical_occupancy_snapshot(p_pachtverhaeltnis_ids,true);
 return query select * from public.register_historischen_pachtvertrag_g11b1(p_dokument_id,p_dokumenttyp_code,p_vertragsdatum,p_unterzeichnet,p_pachtverhaeltnis_ids,p_vorherige_enddaten,p_mitglied_seit_korrektur_mitglied_id,p_mitglied_seit_korrektur_datum,p_vertragspartei_mitglied_ids,p_mitgliedschaftsenden,p_aktiv_status_aenderungen);
 if public.r04_historical_occupancy_snapshot(p_pachtverhaeltnis_ids,false) is distinct from v_occupancy then raise exception 'Die Altvertragserfassung darf vorhandene Belegungen nicht aendern.' using errcode='23514'; end if;
end; $$;
create or replace function public.register_historischen_pachtvertrag(
 p_operation_id uuid,p_dokument_id bigint,p_dokumenttyp_code text,p_vertragsdatum date,p_unterzeichnet boolean,p_pachtverhaeltnis_ids bigint[],
 p_vorherige_enddaten jsonb default '{}',p_mitglied_seit_korrektur_mitglied_id bigint default null,p_mitglied_seit_korrektur_datum date default null,
 p_vertragspartei_mitglied_ids bigint[] default null,p_mitgliedschaftsenden jsonb default '[]',p_aktiv_status_aenderungen jsonb default '[]')
returns table(dokument_id bigint,dokumenttyp_id bigint,pachtverhaeltnis_id bigint,pachtvertragsfassung_id bigint,historische_vertragsnummer integer)
language plpgsql security definer set search_path=public,pg_temp as $$
#variable_conflict error
declare v_op public.historical_contract_operation%rowtype; v_request jsonb; v_result jsonb; v_occupancy jsonb;
begin
 if not coalesce(public.can_register_historical_contracts(),false) then raise exception 'Altvertragsberechtigung fehlt.' using errcode='42501'; end if;
 select o.* into v_op from public.historical_contract_operation o where o.operation_id=p_operation_id for update;
 if not found or v_op.created_by is distinct from auth.uid() or not public.can_access_historical_contract_member(v_op.mitglied_id)
 then raise exception 'Vorgang nicht freigegeben.' using errcode='42501'; end if;
 if not public.can_access_historical_contract_document(p_dokument_id,false) then raise exception 'Vertragsdokument nicht freigegeben.' using errcode='42501'; end if;
 if v_op.document_id is distinct from p_dokument_id or v_op.contract_type is distinct from p_dokumenttyp_code then
 raise exception 'Vorgangs-ID passt nicht zum Vertragsdokument.' using errcode='22023'; end if;
 -- jsonb equality is the fingerprint: no hash collision and independent of object-key order.
 -- Set-valued arrays are canonicalized, command arrays retain order (duplicate commands remain invalid).
 v_request:=jsonb_build_object('document',p_dokument_id,'type',p_dokumenttyp_code,'date',p_vertragsdatum,'signed',p_unterzeichnet,
 'leases',array(select x from unnest(p_pachtverhaeltnis_ids) x order by x),'previous',p_vorherige_enddaten,
 'correction_member',p_mitglied_seit_korrektur_mitglied_id,'correction_date',p_mitglied_seit_korrektur_datum,
 'parties',array(select x from unnest(p_vertragspartei_mitglied_ids) x order by x),'ends',p_mitgliedschaftsenden,'activity',p_aktiv_status_aenderungen);
 if v_op.registration_request is not null then
  if v_op.registration_request is distinct from v_request then raise exception 'Vorgangs-ID wurde bereits mit anderen Vertragsdaten verwendet.' using errcode='22023'; end if;
  v_result:=v_op.registration_result;
 else
  v_occupancy:=public.r04_historical_occupancy_snapshot(p_pachtverhaeltnis_ids,true);
  select jsonb_agg(to_jsonb(r) order by r.pachtverhaeltnis_id) into v_result from public.register_historischen_pachtvertrag_g11b1(
   p_dokument_id,p_dokumenttyp_code,p_vertragsdatum,p_unterzeichnet,p_pachtverhaeltnis_ids,p_vorherige_enddaten,
   p_mitglied_seit_korrektur_mitglied_id,p_mitglied_seit_korrektur_datum,p_vertragspartei_mitglied_ids,p_mitgliedschaftsenden,p_aktiv_status_aenderungen) r;
  if public.r04_historical_occupancy_snapshot(p_pachtverhaeltnis_ids,false) is distinct from v_occupancy then raise exception 'Die Altvertragserfassung darf vorhandene Belegungen nicht aendern.' using errcode='23514'; end if;
  if v_result is null then raise exception 'Keine Vertragsfassung bestätigt.'; end if;
  update public.historical_contract_operation o set registration_request=v_request,registration_result=v_result where o.operation_id=p_operation_id;
 end if;
 return query select r.* from jsonb_to_recordset(v_result) as r(dokument_id bigint,dokumenttyp_id bigint,pachtverhaeltnis_id bigint,pachtvertragsfassung_id bigint,historische_vertragsnummer integer);
end; $$;
revoke all on function public.register_historischen_pachtvertrag(uuid,bigint,text,date,boolean,bigint[],jsonb,bigint,date,bigint[],jsonb,jsonb) from public,anon;
grant execute on function public.register_historischen_pachtvertrag(uuid,bigint,text,date,boolean,bigint[],jsonb,bigint,date,bigint[],jsonb,jsonb) to authenticated;
revoke all on function public.register_historischen_pachtvertrag(bigint,text,date,boolean,bigint[],jsonb,bigint,date,bigint[],jsonb,jsonb) from public,anon;

create or replace function public.get_historical_contract_legacy_occupancies(p_mitglied_id bigint)
returns setof jsonb language plpgsql stable security definer set search_path=public,pg_temp as $$
begin
  if not coalesce(public.can_access_historical_contract_member(p_mitglied_id),false) then
    raise exception 'Altvertragsberechtigung fehlt.' using errcode='42501';
  end if;
  return query select jsonb_build_object('belegungId',b.id,'parzelleId',b.parzelle_id,
    'gartenNr',p.garten_nr::text,'anlage',p."Anlage",'gueltigAb',b.von_datum,'gueltigBis',b.bis_datum)
    from public.parzellen_belegung b join public.parzelle p on p.id=b.parzelle_id
    where b.mitglied_id=p_mitglied_id and b.pachtverhaeltnis_id is null and b.von_datum is not null
    order by b.von_datum desc,b.id;
end; $$;
revoke all on function public.get_historical_contract_legacy_occupancies(bigint) from public,anon;
grant execute on function public.get_historical_contract_legacy_occupancies(bigint) to authenticated;

create or replace function public.register_historischen_pachtvertrag_mit_belegung(
 p_operation_id uuid,p_dokument_id bigint,p_dokumenttyp_code text,p_vertragsdatum date,p_unterzeichnet boolean,
 p_pachtverhaeltnis_ids bigint[],p_vorherige_enddaten jsonb,p_mitglied_seit_korrektur_mitglied_id bigint,
 p_mitglied_seit_korrektur_datum date,p_vertragspartei_mitglied_ids bigint[],p_mitgliedschaftsenden jsonb,
 p_aktiv_status_aenderungen jsonb,p_belegung_ids bigint[])
returns table(dokument_id bigint,dokumenttyp_id bigint,pachtverhaeltnis_id bigint,pachtvertragsfassung_id bigint,historische_vertragsnummer integer)
language plpgsql security definer set search_path=public,pg_temp as $$
#variable_conflict error
declare
  v_op public.historical_contract_operation%rowtype;
  v_b public.parzellen_belegung%rowtype;
  v_legacy bigint[];
  v_resolved bigint[]:=coalesce(p_pachtverhaeltnis_ids,'{}'::bigint[]);
  v_parcels bigint[];
  v_parcel bigint;
  v_relation bigint;
  v_expected jsonb;
  v_after jsonb;
begin
  if not coalesce(public.can_register_historical_contracts(),false) then
    raise exception 'Altvertragsberechtigung fehlt.' using errcode='42501';
  end if;
  select o.* into v_op from public.historical_contract_operation o where o.operation_id=p_operation_id for update;
  if not found or v_op.created_by is distinct from auth.uid()
     or not coalesce(public.can_access_historical_contract_member(v_op.mitglied_id),false)
     or not coalesce(public.can_access_historical_contract_document(p_dokument_id,false),false) then
    raise exception 'Vorgang nicht freigegeben.' using errcode='42501';
  end if;
  if v_op.document_id is distinct from p_dokument_id or v_op.contract_type is distinct from p_dokumenttyp_code then
    raise exception 'Vorgangs-ID passt nicht zum Vertragsdokument.' using errcode='22023';
  end if;
  v_legacy:=array(select distinct x from unnest(p_belegung_ids) x order by x);
  if cardinality(v_legacy)=0 or cardinality(v_legacy) is distinct from cardinality(p_belegung_ids)
    or exists(select 1 from unnest(v_legacy) x where x is null or x<=0) or p_vertragsdatum is null then
    raise exception 'Ungueltige Belegungsauswahl.' using errcode='22023';
  end if;
  if v_op.registration_request is not null and v_op.legacy_belegung_ids is distinct from v_legacy then
    raise exception 'Vorgangs-ID wurde mit anderer Belegung verwendet.' using errcode='22023';
  end if;
  -- Same parcel lock as prepared-contract registration. Lock rows in fixed order.
  v_parcels:=array(select distinct z from (
    select b.parzelle_id as z from public.parzellen_belegung b where b.id=any(v_legacy)
    union select r.parzelle_id from public.pachtverhaeltnis r where r.id=any(v_resolved)
  ) q order by z);
  foreach v_parcel in array v_parcels loop
    perform pg_advisory_xact_lock(hashtextextended('pachtverhaeltnis:parzelle:'||v_parcel::text,0));
  end loop;
  perform b.id from public.parzellen_belegung b where b.parzelle_id=any(v_parcels) order by b.id for update;
  if (select count(*) from public.parzellen_belegung b where b.id=any(v_legacy)) <> cardinality(v_legacy) then
    raise exception 'Belegung nicht mehr vorhanden. Auswahl aktualisieren.' using errcode='22023';
  end if;
  select coalesce(jsonb_object_agg(b.id::text,to_jsonb(b)),'{}'::jsonb) into v_expected
    from public.parzellen_belegung b where b.parzelle_id=any(v_parcels);
  for v_b in select b.* from public.parzellen_belegung b where b.id=any(v_legacy) order by b.id loop
    if not (v_b.parzelle_id=any(v_parcels)) or not (v_expected ? v_b.id::text) then
      raise exception 'Belegung wurde gleichzeitig geaendert. Auswahl aktualisieren.' using errcode='40001';
    end if;
    if v_b.mitglied_id is distinct from v_op.mitglied_id or v_b.von_datum is null
       or p_vertragsdatum<v_b.von_datum or (v_b.bis_datum is not null and p_vertragsdatum>v_b.bis_datum) then
      raise exception 'Vertragsdatum oder Mitglied passt nicht zur vorhandenen Belegung.' using errcode='22023';
    end if;
    if v_op.registration_request is not null then
      if v_b.pachtverhaeltnis_id is null then
        raise exception 'Vertragsbezug nicht mehr vorhanden.' using errcode='22023';
      end if;
      v_relation:=v_b.pachtverhaeltnis_id;
    else
      if v_b.pachtverhaeltnis_id is not null then
        raise exception 'Belegung bereits verknuepft. Auswahl aktualisieren.' using errcode='22023';
      end if;
      if exists(select 1 from public.pachtverhaeltnis r
          join public.pachtverhaeltnis_beteiligung t on t.pachtverhaeltnis_id=r.id
          where r.parzelle_id=v_b.parzelle_id and t.rolle='hauptpaechter'
            and daterange(t.gueltig_ab,t.gueltig_bis,'[]') && daterange(v_b.von_datum,v_b.bis_datum,'[]')) then
        raise exception 'Ueberlappendes Pachtverhaeltnis. Auswahl aktualisieren.' using errcode='22023';
      end if;
      -- Original contract commencement cannot be inferred from occupancy alone.
      insert into public.pachtverhaeltnis(parzelle_id,beendet_am,created_by)
        values(v_b.parzelle_id,v_b.bis_datum,auth.uid()) returning id into v_relation;
      insert into public.pachtverhaeltnis_beteiligung(pachtverhaeltnis_id,mitglied_id,rolle,gueltig_ab,gueltig_bis,created_by)
        values(v_relation,v_b.mitglied_id,'hauptpaechter',v_b.von_datum,v_b.bis_datum,auth.uid());
      -- Active rows are bound by the existing sync trigger. Ended rows need
      -- the same FK-only update explicitly; no occupancy INSERT is permitted.
      update public.parzellen_belegung b set pachtverhaeltnis_id=v_relation
        where b.id=v_b.id and b.pachtverhaeltnis_id is null;
      v_expected:=jsonb_set(v_expected,array[v_b.id::text,'pachtverhaeltnis_id'],to_jsonb(v_relation));
    end if;
    if v_relation=any(v_resolved) then raise exception 'Pachtverhaeltnis doppelt ausgewaehlt.' using errcode='22023'; end if;
    v_resolved:=array_append(v_resolved,v_relation);
  end loop;
  return query select r.* from public.register_historischen_pachtvertrag(
    p_operation_id,p_dokument_id,p_dokumenttyp_code,p_vertragsdatum,p_unterzeichnet,v_resolved,
    p_vorherige_enddaten,p_mitglied_seit_korrektur_mitglied_id,p_mitglied_seit_korrektur_datum,
    p_vertragspartei_mitglied_ids,p_mitgliedschaftsenden,p_aktiv_status_aenderungen) r;
  select coalesce(jsonb_object_agg(b.id::text,to_jsonb(b)),'{}'::jsonb) into v_after
    from public.parzellen_belegung b where b.parzelle_id=any(v_parcels);
  if v_after is distinct from v_expected then
    raise exception 'Die Altvertragserfassung darf vorhandene Belegungen nicht aendern.' using errcode='23514';
  end if;
  if v_op.registration_request is null then
    update public.historical_contract_operation o set legacy_belegung_ids=v_legacy where o.operation_id=p_operation_id;
  end if;
end; $$;
revoke all on function public.register_historischen_pachtvertrag_mit_belegung(uuid,bigint,text,date,boolean,bigint[],jsonb,bigint,date,bigint[],jsonb,jsonb,bigint[]) from public,anon;
grant execute on function public.register_historischen_pachtvertrag_mit_belegung(uuid,bigint,text,date,boolean,bigint[],jsonb,bigint,date,bigint[],jsonb,jsonb,bigint[]) to authenticated;
