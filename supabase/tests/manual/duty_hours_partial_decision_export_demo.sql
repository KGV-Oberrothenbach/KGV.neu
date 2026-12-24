-- Run only against the demo database. All fixtures are rolled back.
begin;
select set_config('request.jwt.claim.role','service_role',true);
do $test$
declare sid bigint; yr integer := 2026; regular numeric; main_id bigint; secondary_id bigint; age_id bigint;
    x record; exported record; mode text; target numeric; export_user uuid; export_session uuid;
begin
 select id,pflichtstunden_soll into strict sid,regular from public.saison where jahr=yr;
 if regular <= 0 then raise exception 'Positive regular hours required'; end if;
 target := round(regular / 2,2);
 select s.user_id,s.id into strict export_user,export_session from auth.sessions s where
   (s.not_after is null or s.not_after>now()) and
   (select count(*) from public.ap02_calculate_user_rights(s.user_id) r where r.erlaubt and r.code in ('arbeitsstunden.lesen','export.ausfuehren'))=2
 order by s.id limit 1;
 perform set_config('request.jwt.claim.sub',export_user::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',export_user,'session_id',export_session,'role','authenticated')::text,true);
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ,aktiv)
 values('DUTY-QA-TEMP','Main',date '2024-01-01',date '1946-12-31','mann80',true) returning id into age_id;
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ,aktiv,hauptmitglied_id)
 values('DUTY-QA-TEMP','Secondary',date '2024-01-01',date '1980-01-01','keine',true,age_id) returning id into secondary_id;
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ,aktiv)
 values('DUTY-QA-TEMP','Regular',date '2024-01-01',date '1980-01-01','mann80',true) returning id into main_id;
 select * into x from public.fn_berechne_pflichtstunden_status(age_id,sid);
 if x.pflichtstunden_soll is distinct from 0::numeric or x.altersbefreit is not true then raise exception 'Age boundary'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(secondary_id,sid);
 if x.pflichtstunden_soll is distinct from regular then raise exception 'Secondary fixture invalid'; end if;
 foreach mode in array array['zusammenfassung','pro_mitglied','einzeln'] loop
  select * into strict exported from fr211_export_private.rpc_export_arbeitsstunden_uebersicht(yr,false,false,false,mode)
    where mitglied_id=age_id and zeilentyp='Zusammenfassung';
  if exported.pflichtstunden_soll is distinct from 0::numeric then raise exception 'Wrong main member export in %',mode; end if;
 end loop;
 -- Grant the two required rights only inside this rolled-back demo transaction.
 insert into public.app_user_fachrecht_override(user_id,fachrecht_code,entscheidung,grund)
 values(export_user,'arbeitsstunden.bearbeiten','grant','QA rollback'),(export_user,'arbeitsstunden.freigeben','grant','QA rollback')
 on conflict(user_id,fachrecht_code) do update set entscheidung='grant',grund='QA rollback';
 begin
  perform public.pflichtstunden_soll_beschliessen(main_id,yr,'befreien',current_date,'QA invalid',regular+1);
  raise exception 'Excessive hours accepted';
 exception when sqlstate '22023' then null;
 end;
 if public.pflichtstunden_soll_beschliessen(main_id,yr,'befreien',current_date,'QA Teilbefreiung',target) is not true then raise exception 'Save failed'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(main_id,sid);
 if x.pflichtstunden_soll is distinct from target or x.offene_stunden is distinct from target or x.ist_befreit then raise exception 'Partial decision'; end if;
 select * into strict exported from fr211_export_private.rpc_export_arbeitsstunden_uebersicht(yr,false,false,false,'zusammenfassung')
 where mitglied_id=main_id and zeilentyp='Zusammenfassung';
 if exported.pflichtstunden_soll is distinct from x.pflichtstunden_soll or exported.offene_stunden is distinct from x.offene_stunden then raise exception 'Partial export mismatch'; end if;
 if public.pflichtstunden_beschliessen(main_id,yr,'ändern',current_date,'QA Vollbefreiung') is not true then raise exception 'Legacy save failed'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(main_id,sid);
 if x.pflichtstunden_soll is distinct from 0::numeric or x.ist_befreit is not true then raise exception 'Full decision'; end if;
 if public.pflichtstunden_soll_beschliessen(main_id,yr,'widerrufen',current_date,'QA Widerruf',null) is not true then raise exception 'Revocation failed'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(main_id,sid);
 if x.pflichtstunden_soll is distinct from regular then raise exception 'Revocation'; end if;
 if public.pflichtstunden_soll_beschliessen(age_id,yr,'befreien',current_date,'QA Altersbefreiung bleibt',target) is not true then raise exception 'Age save failed'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(age_id,sid);
 if x.pflichtstunden_soll is distinct from 0::numeric or x.altersbefreit is not true then raise exception 'Age exemption raised'; end if;
end
$test$;
rollback;
select 'PASS' as status;
