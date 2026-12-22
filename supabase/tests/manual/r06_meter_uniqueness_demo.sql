begin;
do $r06$
declare p bigint; z bigint; denied boolean; n int;
begin
 insert into public.parzelle(garten_nr,"Anlage",hat_strom,rfid_strom,aktiv) values('R06-QA-TEMP-DUP','Nord',true,'R06-QA-TEMP-DUP-S',true) returning id into p;
 insert into public.zaehler(parzelle_id,medium,zaehlernummer,eichdatum,eingebaut_am,status) values(p,'strom','R06-QA-TEMP-DUP-S',date '2026-01-01',date '2026-01-01','aktiv') returning id into z;
 insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values(z,date '2026-12-01',12.25,'normal',true,'freigegeben');
 denied:=false;
 begin
   insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values(z,timestamp '2026-12-01 15:00:00',12.25,'normal',false,'eingereicht');
 exception when unique_violation then denied:=true; end;
 if not denied then raise exception 'R06 duplicate normal allowed'; end if;
 insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values(z,date '2026-12-31',13,'JEA',true,'freigegeben');
 denied:=false;
 begin
   insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values(z,date '2026-12-31',13,'jea',true,'freigegeben');
 exception when unique_violation then denied:=true; end;
 if not denied then raise exception 'R06 alias duplicate allowed'; end if;
 update public.zaehler_ablesung set freigegeben=false,pruefstatus='abgelehnt' where zaehler_id=z and art='normal';
 insert into public.zaehler_ablesung(zaehler_id,ablesedatum,stand,art,freigegeben,pruefstatus) values(z,date '2026-12-01',12.25,'normal',false,'eingereicht'),(z,date '2026-12-02',12.5,'normal',true,'freigegeben'),(z,date '2026-12-31',13,'normal',true,'freigegeben');
 select count(*) into n from public.zaehler_ablesung where zaehler_id=z;
 if n<>5 then raise exception 'R06 permitted distinct readings count mismatch'; end if;
end
$r06$;
rollback;
select 'PASS' status,5 cases,(select count(*) from public.zaehler where zaehlernummer='R06-QA-TEMP-DUP-S') remaining;
