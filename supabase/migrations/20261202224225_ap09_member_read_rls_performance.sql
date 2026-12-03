-- Performance-only fix for the existing AP08 member SELECT policy.
-- The existing helper owns all authorization logic, including session validity,
-- explicit denial and object scope. NULL arguments cannot satisfy a row-specific
-- branch: only a valid actor with global member read access may pass that call.
-- Evaluate this row-independent branch once per statement; otherwise use the
-- unchanged row-specific helper. No new privileges or SECURITY DEFINER functions.
DO $guard$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = 'kgv_private.ap08_can_read_mitglied_row(bigint,uuid,uuid)'::regprocedure
      AND p.provolatile = 's' AND p.prosecdef AND NOT p.proisstrict
      AND md5(p.prosrc) = 'e671b26c72819b430998cf5afed9abcd'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policy p
    JOIN pg_catalog.pg_class c ON c.oid = p.polrelid
    WHERE p.polrelid = 'public.mitglied'::regclass
      AND p.polname = 'mitglied_select_authorized_scope'
      AND p.polcmd = 'r' AND p.polpermissive AND c.relrowsecurity
      AND p.polroles = ARRAY[(SELECT oid FROM pg_catalog.pg_roles WHERE rolname = 'authenticated')]
      AND pg_catalog.pg_get_expr(p.polqual,p.polrelid) =
          'kgv_private.ap08_can_read_mitglied_row(id, auth_user_id, erstellt_von_auth_user_id)'
  ) THEN
    RAISE EXCEPTION 'AP09_MEMBER_READ_PERF_PRECONDITION';
  END IF;
END
$guard$;

ALTER POLICY mitglied_select_authorized_scope ON public.mitglied
USING (
  CASE
    WHEN (SELECT kgv_private.ap08_can_read_mitglied_row(NULL::bigint, NULL::uuid, NULL::uuid))
    THEN true
    ELSE kgv_private.ap08_can_read_mitglied_row(id, auth_user_id, erstellt_von_auth_user_id)
  END
);
