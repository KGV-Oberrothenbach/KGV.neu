-- AP08: atomic DDL block for CLI migration execution.
do $ap08_ddl$
begin
-- AP08: discarded signing workflows are terminal, not active.
-- Preserve history and the uniqueness guarantee for every nonterminal state.
lock table public.kommunikationsvorgang in share row exclusive mode;
drop index public.ux_kommunikationsvorgang_active_membership_application;
drop index public.ux_kommunikationsvorgang_active_lease_contract;
drop index public.ux_kommunikationsvorgang_aktive_ersatzfassung;
create unique index ux_kommunikationsvorgang_active_membership_application
  on public.kommunikationsvorgang(mitglied_id)
  where vorgangstyp='vertrag_signatur' and dokumenttyp='mitgliedsantrag'
    and status not in ('erledigt','abgebrochen','verworfen');
create unique index ux_kommunikationsvorgang_active_lease_contract
  on public.kommunikationsvorgang(mitglied_id,parzelle_id)
  where vorgangstyp='vertrag_signatur' and dokumenttyp='pachtvertrag'
    and status not in ('erledigt','abgebrochen','verworfen');
create unique index ux_kommunikationsvorgang_aktive_ersatzfassung
  on public.kommunikationsvorgang(ersetzt_pachtvertragsfassung_id)
  where ersetzt_pachtvertragsfassung_id is not null
    and status not in ('erledigt','abgebrochen','verworfen');
execute $ap08_rpc$
create or replace function public.prepare_pachtvertrag_ersatz(p_vorgaenger_fassung_id bigint,p_assigned_to uuid)
returns table(kommunikationsvorgang_id bigint)
language plpgsql security definer set search_path to 'public','pg_temp'
as $function$
declare v_id bigint; v_assigned_to uuid;
begin
 if auth.uid() is null or p_assigned_to is distinct from auth.uid() then raise exception 'Der Ersatzvorgang muss dem angemeldeten Benutzer zugewiesen werden' using errcode='42501'; end if;
 if not public.ap02_has_effective_right('pachtvertrag.verwalten') then raise exception 'CanCreateMitglied required' using errcode='42501'; end if;
 perform 1 from public.pachtvertragsfassung where id=p_vorgaenger_fassung_id for update;
 if not found then raise exception 'Unbekannte Pachtvertragsfassung: %',p_vorgaenger_fassung_id using errcode='P0002'; end if;
 select id,zugewiesen_an into v_id,v_assigned_to from public.kommunikationsvorgang where ersetzt_pachtvertragsfassung_id=p_vorgaenger_fassung_id and status not in ('erledigt','abgebrochen','verworfen') for update;
 if found then
   if v_assigned_to is distinct from p_assigned_to then raise exception 'Der aktive Ersatzvorgang ist einem anderen Benutzer zugewiesen' using errcode='40001'; end if;
   return query select v_id; return;
 end if;
 return query select * from public.prepare_pachtvertrag_ersatz_vor_phase9(p_vorgaenger_fassung_id,p_assigned_to);
end;
$function$;
$ap08_rpc$;
end;
$ap08_ddl$;
