begin;
do $r06$
declare p bigint; a bigint; b bigint; w bigint; x record; v numeric; n int; denied boolean:=false;
begin
 insert into public.parzelle(garten_nr,"Anlage",hat_strom,hat_wasser,rfid_strom,rfid_wasser,aktiv) values('R06-QA-TEMP','Nord',true,true,'R06-QA-TEMP-S','R06-QA-TEMP-W',true) returning id into p;
 insert into public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eingebaut_am,ausgebaut_am,status) values(p,'strom','R06-QA-TEMP-S1',date '2025-01-01',date '2025-01-01',date '2026-07-01','ausgebaut') returning id into a;
 insert into public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eingebaut_am,status) values(p,'strom','R06-QA-TEMP-S2',date '2026-07-01',date '2026-07-01','aktiv') returning id into b;
 insert into public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eingebaut_am,status) values(p,'wasser','R06-QA-TEMP-W1',date '2025-01-01',date '2025-01-01','aktiv') returning id into w;
 insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values
 (a,date '2025-12-31',10.1,'jea',true,'freigegeben'),(a,date '2026-07-01',30.25,'ausbau',true,'freigegeben'),(b,date '2026-07-01',5.005,'einbau',true,'freigegeben'),(b,date '2026-12-31',15.125,'jea',true,'freigegeben'),(w,date '2025-12-31',1.125,'jea',true,'freigegeben'),(w,date '2026-12-31',2.45,'jea',true,'freigegeben');
 select sum(verbrauch),count(*) into v,n from public.rpc_jahresverbrauch_segmente_g12_basis(2026) where parzelle_id=p and medium='Strom' and berechenbar;
 if v is distinct from 30.270::numeric or n<>2 then raise exception 'R06 electricity exchange mismatch'; end if;
 select sum(verbrauch) into v from public.rpc_jahresverbrauch_segmente_g12_basis(2026) where parzelle_id=p and medium='Wasser' and berechenbar;
 if v is distinct from 1.325::numeric then raise exception 'R06 water precision mismatch'; end if;
 begin
   insert into public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eingebaut_am,status) values(p,'strom','R06-QA-TEMP-DUP',date '2026-07-01',date '2026-07-01','aktiv');
 exception when unique_violation then denied:=true; end;
 if not denied then raise exception 'R06 duplicate active meter allowed'; end if;
 update public.zaehler_ablesung set freigegeben=false,pruefstatus='eingereicht' where zaehler_id=w and art='jea' and ablesedatum::date=date '2026-12-31';
 select * into x from public.rpc_jahresverbrauch_segmente_g12_basis(2026) where zaehler_id=w;
 if x.berechenbar is distinct from false or x.verbrauch is not null or x.fehlercode is distinct from 'ABLESUNG_NICHT_FREIGEGEBEN' then raise exception 'R06 unapproved reading mismatch'; end if;
 update public.zaehler_ablesung set freigegeben=true,pruefstatus='freigegeben',stand=0.1 where zaehler_id=w and art='jea' and ablesedatum::date=date '2026-12-31';
 select * into x from public.rpc_jahresverbrauch_segmente_g12_basis(2026) where zaehler_id=w;
 if x.berechenbar is distinct from false or x.verbrauch is not null or x.fehlercode is distinct from 'NEGATIVER_VERBRAUCH' then raise exception 'R06 negative consumption mismatch'; end if;
end
$r06$;
rollback;
select 'PASS' status,5 cases,(select count(*) from public.parzelle where garten_nr='R06-QA-TEMP') as remaining_temporary_parcels;
