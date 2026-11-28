-- A caller must reload a stale revision before attempting completion again.
-- Preserve 40001 for the separate, transient failure to update a locked row.
do $migration$
declare
  target constant regprocedure := 'public.complete_prepared_pachtvertrag_vor_b3(bigint,integer,uuid)'::regprocedure;
  old_guard constant text := $guard$if v_vorgang.revision<>p_expected_revision then raise exception 'Der Vertragsvorgang wurde zwischenzeitlich geändert' using errcode='40001'; end if;$guard$;
  new_guard constant text := replace(old_guard, '''40001''', '''22023''');
  definition text := pg_get_functiondef(target);
begin
  if (length(definition) - length(replace(definition, old_guard, ''))) <> length(old_guard) then
    raise exception 'Expected exactly one stale revision guard in %', target;
  end if;
  execute replace(definition, old_guard, new_guard);
end
$migration$;
