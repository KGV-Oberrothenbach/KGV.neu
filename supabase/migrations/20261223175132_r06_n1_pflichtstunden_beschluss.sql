-- Append-only decisions. Only the latest decision for a season applies.
create table public.pflichtstunden_beschluss (
 id bigint generated always as identity primary key,
 mitglied_id bigint not null references public.mitglied(id),
 saison_id bigint not null references public.saison(id),
 aktiv boolean not null,
 beschlussdatum date not null,
 grund text not null check(length(btrim(grund)) between 1 and 500),
 erfasst_von uuid not null,
 erfasst_am timestamptz not null default now()
);
create index on public.pflichtstunden_beschluss(mitglied_id,saison_id,id desc);
alter table public.pflichtstunden_beschluss enable row level security;
revoke all on public.pflichtstunden_beschluss from public,anon,authenticated;

create function public.pflichtstunden_beschliessen(p_id bigint,p_jahr integer,p_aktion text,p_datum date,p_grund text)
returns boolean language plpgsql security definer set search_path='' as $$
declare sid bigint; bisher boolean;
begin
 if auth.uid() is null or public.ap02_has_effective_right('arbeitsstunden.bearbeiten') is not true
 or public.ap02_has_effective_right('arbeitsstunden.freigeben') is not true
 then raise exception 'Bearbeitung und Freigabe erforderlich' using errcode='42501'; end if;
 if p_id is null or public.get_hauptmitglied_id(p_id) is distinct from p_id then
 raise exception 'Bitte das Hauptmitglied auswählen'; end if;
 select id into strict sid from public.saison where jahr=p_jahr;
 if p_aktion is null or p_aktion not in ('befreien','ändern','widerrufen')
 or p_datum is null or p_datum > (now() at time zone 'Europe/Berlin')::date
 or coalesce(p_grund,'') !~ '[^[:space:]]' then raise exception 'Beschlussdaten ungültig'; end if;
 perform pg_advisory_xact_lock(hashtextextended('pflicht:'||p_id||':'||sid,0));
 select aktiv into bisher from public.pflichtstunden_beschluss where mitglied_id=p_id and saison_id=sid order by id desc limit 1;
 if coalesce(bisher,false) <> (p_aktion <> 'befreien') then raise exception 'Status geändert. Bitte neu laden'; end if;
 insert into public.pflichtstunden_beschluss(mitglied_id,saison_id,aktiv,beschlussdatum,grund,erfasst_von)
 values(p_id,sid,p_aktion <> 'widerrufen',p_datum,btrim(p_grund),auth.uid());
 return true;
end $$;
revoke all on function public.pflichtstunden_beschliessen(bigint,integer,text,date,text) from public,anon;
grant execute on function public.pflichtstunden_beschliessen(bigint,integer,text,date,text) to authenticated;

do $patch$
declare src text; ns text; fn regprocedure;
begin
 fn:='public.fn_berechne_pflichtstunden_status(bigint,bigint)'::regprocedure;
 src:=pg_get_functiondef(fn);
 if position('if v_hat_befreienden_wartungsvertrag then' in src)=0 then raise exception 'Unbekannte Pflichtstundenformel'; end if;
 execute replace(src,'if v_hat_befreienden_wartungsvertrag then',$new$if coalesce((select b.aktiv from public.pflichtstunden_beschluss b
            where b.mitglied_id=v_hauptmitglied_id and b.saison_id=p_saison_id order by b.id desc limit 1),false) then
            v_pflichtstunden_soll := 0; v_ist_befreit := true; v_regelgrund := 'Vorstandsbeschluss';
        elsif v_hat_befreienden_wartungsvertrag then$new$);
 foreach ns in array array['public','fr211_export_private'] loop
 fn:=to_regprocedure(ns||'.rpc_export_arbeitsstunden_uebersicht(integer,boolean,boolean,boolean,text)');
 if fn is null and ns <> 'public' then continue; end if;
 src:=pg_get_functiondef(fn);
 if fn is null or position('s.regelgrund = ''altersbefreiung''' in src)=0 then raise exception 'Unbekannter Export'; end if;
 execute replace(src,'s.regelgrund = ''altersbefreiung''','s.regelgrund in (''altersbefreiung'',''Vorstandsbeschluss'')');
 end loop;
end $patch$;
