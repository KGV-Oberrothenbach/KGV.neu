create schema kgv_private;
revoke all on schema kgv_private from public, anon, authenticated, service_role;
grant usage on schema kgv_private to authenticated;

create function kgv_private.ap08_can_read_mitglied_row(
  p_mitglied_id bigint, p_auth_user_id uuid, p_creator_id uuid
) returns boolean
language sql stable security definer
set search_path to 'pg_catalog', 'public'
as $function$
WITH actor AS (
  SELECT a.user_id, a.mitglied_id
  FROM public.app_user a
  JOIN public.mitglied own_member
    ON own_member.id = a.mitglied_id
   AND own_member.auth_user_id = a.user_id
  WHERE a.user_id = auth.uid() AND public.fr212_actor_session_valid()
)
SELECT EXISTS (
  SELECT 1
  FROM actor a
  WHERE NOT EXISTS (
    SELECT 1
    FROM public.app_user_fachrecht_override o
    WHERE o.user_id = a.user_id
      AND o.fachrecht_code = 'mitglied.lesen'
      AND o.entscheidung = 'deny'
  )
  AND (
    (a.mitglied_id = p_mitglied_id AND p_auth_user_id = a.user_id)
    OR EXISTS (
      SELECT 1
      FROM public.mitglied_gesetzlicher_vertreter v
      WHERE v.vertreter_mitglied_id = a.mitglied_id
        AND public.ap03_has_current_membership(a.user_id)
        AND v.minderjaehriges_mitglied_id = p_mitglied_id
        AND v.gueltig_ab <= current_date
        AND (v.gueltig_bis IS NULL OR v.gueltig_bis >= current_date)
    )
    OR public.ap02_has_effective_right('mitglied.lesen')
    OR public.ap02_has_effective_right('mitglied.bearbeiten')
    OR public.ap02_has_effective_right('vereinsdaten.alle_lesen')
    OR (
      p_creator_id = a.user_id
      AND public.ap02_has_effective_right('mitglied.anlegen')
    )
  )
)
$function$;
revoke all on function kgv_private.ap08_can_read_mitglied_row(bigint,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function kgv_private.ap08_can_read_mitglied_row(bigint,uuid,uuid) to authenticated;
alter policy mitglied_select_authorized_scope on public.mitglied
using (kgv_private.ap08_can_read_mitglied_row(id,auth_user_id,erstellt_von_auth_user_id));
