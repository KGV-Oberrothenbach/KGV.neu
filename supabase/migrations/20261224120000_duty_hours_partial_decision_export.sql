-- Existing active decisions remain full exemptions (0 hours).
alter table public.pflichtstunden_beschluss add column if not exists sollstunden numeric not null default 0 check (sollstunden >= 0 and sollstunden = round(sollstunden,2));

create or replace function public.pflichtstunden_soll_beschliessen(p_id bigint,p_jahr integer,p_aktion text,p_datum date,p_grund text,p_sollstunden numeric)
returns boolean language plpgsql security definer set search_path='' as $$
declare sid bigint; bisher boolean; regulaer numeric;
begin
 if auth.uid() is null or public.ap02_has_effective_right('arbeitsstunden.bearbeiten') is not true
 or public.ap02_has_effective_right('arbeitsstunden.freigeben') is not true
 then raise exception 'Bearbeitung und Freigabe erforderlich' using errcode='42501'; end if;
 if p_id is null or public.get_hauptmitglied_id(p_id) is distinct from p_id then
 raise exception 'Bitte das Hauptmitglied auswählen'; end if;
 select id, coalesce(pflichtstunden_soll,0) into strict sid, regulaer from public.saison where jahr=p_jahr;
 if p_aktion is null or p_aktion not in ('befreien','ändern','widerrufen')
 or p_datum is null or p_datum > (now() at time zone 'Europe/Berlin')::date
 or coalesce(p_grund,'') !~ '[^[:space:]]' then raise exception 'Beschlussdaten ungültig'; end if;
 if p_aktion <> 'widerrufen' and (p_sollstunden is null or p_sollstunden < 0
 or p_sollstunden > regulaer or p_sollstunden <> round(p_sollstunden,2)) then
 raise exception 'Sollstunden müssen zwischen 0 und % liegen (maximal zwei Nachkommastellen)', regulaer using errcode='22023'; end if;
 perform pg_advisory_xact_lock(hashtextextended('pflicht:'||p_id||':'||sid,0));
 select aktiv into bisher from public.pflichtstunden_beschluss where mitglied_id=p_id and saison_id=sid order by id desc limit 1;
 if coalesce(bisher,false) <> (p_aktion <> 'befreien') then raise exception 'Status geändert. Bitte neu laden'; end if;
 insert into public.pflichtstunden_beschluss(mitglied_id,saison_id,aktiv,beschlussdatum,grund,erfasst_von,sollstunden)
 values(p_id,sid,p_aktion <> 'widerrufen',p_datum,btrim(p_grund),auth.uid(),case when p_aktion='widerrufen' then 0 else p_sollstunden end);
 return true;
end $$;
revoke all on function public.pflichtstunden_soll_beschliessen(bigint,integer,text,date,text,numeric) from public,anon;
grant execute on function public.pflichtstunden_soll_beschliessen(bigint,integer,text,date,text,numeric) to authenticated;


-- Existing app releases can still record complete exemptions.
create or replace function public.pflichtstunden_beschliessen(p_id bigint,p_jahr integer,p_aktion text,p_datum date,p_grund text)
returns boolean language sql security definer set search_path='' as $$
 select public.pflichtstunden_soll_beschliessen(p_id,p_jahr,p_aktion,p_datum,p_grund,0);
$$;

-- Preserve the existing authorization and underlying rules, including the age thresholds.
do $patch$
declare src text; ns text; fn regprocedure;
    old_decision text := $old$if coalesce((select b.aktiv from public.pflichtstunden_beschluss b
            where b.mitglied_id=v_hauptmitglied_id and b.saison_id=p_saison_id order by b.id desc limit 1),false) then
            v_pflichtstunden_soll := 0; v_ist_befreit := true; v_regelgrund := 'Vorstandsbeschluss';
        elsif v_hat_befreienden_wartungsvertrag then$old$;
    new_decision text := $new$if coalesce((select b.aktiv from public.pflichtstunden_beschluss b
            where b.mitglied_id=v_hauptmitglied_id and b.saison_id=p_saison_id order by b.id desc limit 1),false) then
            v_pflichtstunden_soll := least(v_pflichtstunden_soll,(select b.sollstunden from public.pflichtstunden_beschluss b
                where b.mitglied_id=v_hauptmitglied_id and b.saison_id=p_saison_id order by b.id desc limit 1));
            v_ist_befreit := v_pflichtstunden_soll = 0;
            v_regelgrund := 'Vorstandsbeschluss';
        end if;$new$;
begin
 fn:='public.fn_berechne_pflichtstunden_status(bigint,bigint)'::regprocedure;
 -- PostgreSQL preserves function-body line endings; normalize both templates and live source.
 old_decision:=replace(old_decision,chr(13)||chr(10),chr(10));
 new_decision:=replace(new_decision,chr(13)||chr(10),chr(10));
 src:=replace(pg_get_functiondef(fn),chr(13)||chr(10),chr(10));
 if position(old_decision in src)=0 then raise exception 'Unbekannte Pflichtstundenformel'; end if;
 src:=replace(src,old_decision,'if v_hat_befreienden_wartungsvertrag then');
 -- Apply the decision after the standard age, contract and entry-year rules,
 -- before credits and open hours are calculated. A decision cannot raise the applicable obligation.
 if position('if v_ist_befreit or v_pflichtstunden_soll <= 0 then' in src)=0 then raise exception 'Unbekannte Pflichtstunden-Gutschrift'; end if;
 src:=replace(src,'if v_ist_befreit or v_pflichtstunden_soll <= 0 then', new_decision || E'\n    if v_ist_befreit or v_pflichtstunden_soll <= 0 then');
 execute src;

 -- Select the exact primary-member row in the central view, never an arbitrary
 -- secondary-member row with potentially different age/entry rules.
 foreach ns in array array['public','fr211_export_private'] loop
 fn:=to_regprocedure(ns||'.rpc_export_arbeitsstunden_uebersicht(integer,boolean,boolean,boolean,text)');
 if fn is null then raise exception 'Arbeitsstundenexport fehlt: %',ns; end if;
 src:=replace(pg_get_functiondef(fn),chr(13)||chr(10),chr(10));
 if position('where m.aktiv' in src)=0 then raise exception 'Unbekannter Export: %',ns; end if;
 src:=replace(src,'where m.aktiv',
     'where v.mitglied_id = v.hauptmitglied_id and m.aktiv');
 src:=replace(src,'s.regelgrund in (''altersbefreiung'',''Vorstandsbeschluss'')',
     '(s.regelgrund = ''altersbefreiung'' or (s.regelgrund = ''Vorstandsbeschluss'' and s.pflichtstunden_soll = 0))');
 execute src;
 end loop;
end $patch$;
