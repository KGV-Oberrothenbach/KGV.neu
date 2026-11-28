-- AP08: completed replacement retries must not update immutable predecessor rows.
do $migration$
declare v_sql text; v_old text := $old$    update public.pachtvertragsfassung
    set nicht_mehr_massgeblich_am = coalesce(nicht_mehr_massgeblich_am, now())
    where id = v_vorgang.ersetzt_pachtvertragsfassung_id;$old$;
v_new text := $new$    if not v_result.bereits_abgeschlossen then
      update public.pachtvertragsfassung
      set nicht_mehr_massgeblich_am = now()
      where id = v_vorgang.ersetzt_pachtvertragsfassung_id
        and nicht_mehr_massgeblich_am is null;
      if not found then
        raise exception 'Der gebundene Vorgänger konnte nicht historisiert werden' using errcode = '23514';
      end if;
    elsif v_vorgaenger.nicht_mehr_massgeblich_am is null then
      raise exception 'Der abgeschlossene Ersatzvorgang besitzt keinen historisierten Vorgänger' using errcode = '23514';
    end if;$new$;
begin
 select pg_get_functiondef('public.complete_prepared_pachtvertrag_vor_phase9(bigint,integer,uuid)'::regprocedure) into strict v_sql;
 if (length(v_sql)-length(replace(v_sql,v_old,'')))<>length(v_old) then raise exception 'Unexpected completion function'; end if;
 execute replace(v_sql,v_old,v_new);
end $migration$;
