begin;
do $r06$
declare m1 bigint; m2 bigint; m3 bigint; c1 bigint; c2 bigint; sid bigint; x record;
begin
 select id into strict sid from public.saison where jahr=2026 and pflichtstunden_soll=8;
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ) values('R06-QA-TEMP','Stunden',date '2024-01-01',date '1980-01-01','keine') returning id into m1;
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ) values('R06-QA-TEMP','Halbjahr',date '2026-07-01',date '1980-01-01','keine') returning id into m2;
 insert into public.mitglied(name,vorname,mitglied_seit,geburtsdatum,arbeitsstunden_altersregel_typ) values('R06-QA-TEMP','Altersgrenze',date '2024-01-01',date '1951-12-31','frau75') returning id into m3;
 select * into x from public.fn_berechne_pflichtstunden_status(m1,sid);
 if x.pflichtstunden_soll is distinct from 8::numeric or x.offene_stunden is distinct from 8::numeric then raise exception 'R06 standard mismatch'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(m2,sid);
 if x.pflichtstunden_soll is distinct from 4::numeric or x.regelgrund is distinct from 'eintritt_2_halbjahr' then raise exception 'R06 halfyear mismatch'; end if;
 select * into x from public.fn_berechne_pflichtstunden_status(m3,sid);
 if x.pflichtstunden_soll is distinct from 0::numeric or x.altersbefreit is not true then raise exception 'R06 age mismatch'; end if;
 insert into public.wartungsvertraege(titel,befreit_von_pflichtstunden,arbeitsstunden_gutschrift) values('R06-QA-TEMP Gutschrift 3.25',false,3.25) returning id into c1;
 insert into public.wartungsvertrag_zuordnungen(wartungsvertrag_id,hauptmitglied_id,vertragspartei_mitglied_id,gueltig_ab,gueltig_bis) values(c1,m1,m1,date '2026-01-01',date '2026-06-30'),(c1,m1,m1,date '2026-07-01',date '2026-12-31');
 select * into x from public.fn_berechne_pflichtstunden_status(m1,sid);
 if x.wartungsvertrag_gutschrift_stunden is distinct from 3.25::numeric or x.offene_stunden is distinct from 4.75::numeric then raise exception 'R06 duplicate credit mismatch'; end if;
 insert into public.wartungsvertraege(titel,befreit_von_pflichtstunden,arbeitsstunden_gutschrift) values('R06-QA-TEMP Gutschrift 9',false,9) returning id into c2;
 insert into public.wartungsvertrag_zuordnungen(wartungsvertrag_id,hauptmitglied_id,vertragspartei_mitglied_id,gueltig_ab,gueltig_bis) values(c2,m1,m1,date '2026-01-01',date '2026-12-31');
 select * into x from public.fn_berechne_pflichtstunden_status(m1,sid);
 if x.wartungsvertrag_gutschrift_stunden is distinct from 8::numeric or x.offene_stunden is distinct from 0::numeric then raise exception 'R06 credit cap mismatch'; end if;
end
$r06$;
rollback;
select 'PASS' as status,5 as cases, (select count(*) from public.mitglied where name='R06-QA-TEMP') as remaining_temporary_members;
