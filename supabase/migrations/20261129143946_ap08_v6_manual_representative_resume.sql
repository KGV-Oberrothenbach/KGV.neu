do $repair$
declare
 f text;
 old_block constant text := $old$ if v_position.unterzeichner_typ = 'gesetzlicher_vertreter'
    and p_mitglied_id is null
    and (
      nullif(btrim(v_position.unterzeichner_name_snapshot),'') is null
      or nullif(btrim(p_unterzeichner_name_snapshot),'') is distinct from
         nullif(btrim(v_position.unterzeichner_name_snapshot),'')
    ) then
    raise exception 'Der gesetzliche Vertreter stimmt nicht mit dem Signaturplan überein.' using errcode='42501';
 end if;$old$;
 new_block constant text := $new$ if v_position.unterzeichner_typ = 'gesetzlicher_vertreter' and p_mitglied_id is null then
   -- v6 binds a manual representative to the immutable, frozen draft.
   select nullif(btrim(concat_ws(' ',v.entwurf_daten#>>'{representative,vorname}',v.entwurf_daten#>>'{representative,nachname}')),'')
     into v_name from public.kommunikationsvorgang v
     where v.id=p_kommunikationsvorgang_id and v.dokumenttyp='mitgliedsantrag'
       and v.mitgliedsantrag_vorlage_version='v6' and v.status='zur_signatur'
       and v.revision=p_signatur_revision and v.signatur_revision=p_signatur_revision
       and v.entwurf_daten#>>'{representative,mode}'='manual'
       and nullif(btrim(v.entwurf_daten#>>'{representative,vorname}'),'') is not null
       and nullif(btrim(v.entwurf_daten#>>'{representative,nachname}'),'') is not null
       and p_signatur_schluessel in ('gesetzliche_vertretung.antrag','gesetzliche_vertretung.datenschutz');
   if not found then
     v_name:=nullif(btrim(v_position.unterzeichner_name_snapshot),'');
   elsif nullif(btrim(v_position.unterzeichner_name_snapshot),'') is not null
      and nullif(btrim(v_position.unterzeichner_name_snapshot),'') is distinct from v_name then
     raise exception 'Der gesetzliche Vertreter stimmt nicht mit dem Signaturplan überein.' using errcode='42501';
   end if;
   if v_name is null or nullif(btrim(p_unterzeichner_name_snapshot),'') is distinct from v_name then
     raise exception 'Der gesetzliche Vertreter stimmt nicht mit dem Signaturplan überein.' using errcode='42501';
   end if;
 end if;$new$;
 ensure_old constant text := $old$    if found then
        if v_position.sort_order <> p_sort_order$old$;
 ensure_new constant text := $new$    if found then
        -- Resume a signed v6 slot without re-defining its recorded signer.
        if v_vorgang.dokumenttyp='mitgliedsantrag' and v_vorgang.mitgliedsantrag_vorlage_version='v6'
           and v_vorgang.zugewiesen_an=auth.uid() and v_position.status='unterschrieben'
           and v_position.sort_order=p_sort_order and v_position.pflicht=p_pflicht
           and v_position.unterzeichner_typ=p_unterzeichner_typ
           and (v_position.mitglied_id is not distinct from p_mitglied_id
                or (p_unterzeichner_typ='vereinsunterzeichner' and p_mitglied_id is null))
           and (nullif(btrim(p_unterzeichner_name_snapshot),'') is null
                or v_position.unterzeichner_name_snapshot is not distinct from nullif(btrim(p_unterzeichner_name_snapshot),'')) then
          return v_position;
        end if;
        if v_position.sort_order <> p_sort_order$new$;
begin
 select replace(pg_get_functiondef('public.speichere_prepared_contract_signatur(bigint,integer,text,bigint,text,bigint,bigint,bigint,text,text,timestamptz)'::regprocedure),E'\r\n',E'\n') into strict f;
 if length(f)-length(replace(f,old_block,''))<>length(old_block) then raise exception 'Unexpected save signature source'; end if;
 execute replace(f,old_block,new_block);
 select replace(pg_get_functiondef('public.ensure_prepared_contract_signatur_position(bigint,integer,text,smallint,boolean,text,bigint,text)'::regprocedure),E'\r\n',E'\n') into strict f;
 if length(f)-length(replace(f,ensure_old,''))<>length(ensure_old) then raise exception 'Unexpected ensure signature source'; end if;
 execute replace(f,ensure_old,ensure_new);
end $repair$;
