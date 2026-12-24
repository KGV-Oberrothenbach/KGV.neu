-- One atomic submission for the role matrix. Keep the existing guarded,
-- audited single-cell RPC as the only implementation of each mutation.
CREATE OR REPLACE FUNCTION public.ap02_set_role_defaults(p_aenderungen jsonb,p_grund text)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER
SET search_path=pg_catalog,public
AS $fn$
DECLARE
 v_change record;
 v_count integer:=0;
BEGIN
 IF auth.uid() IS NULL OR public.ap02_can_manage_rights() IS NOT TRUE THEN
  RAISE EXCEPTION 'Keine Berechtigung zur Rollenverwaltung' USING ERRCODE='42501';
 END IF;
 IF length(btrim(coalesce(p_grund,''))) NOT BETWEEN 3 AND 250 THEN
  RAISE EXCEPTION 'Begruendung mit 3 bis 250 Zeichen erforderlich' USING ERRCODE='22023';
 END IF;
 IF p_aenderungen IS NULL OR jsonb_typeof(p_aenderungen) <> 'array' THEN
  RAISE EXCEPTION 'Ungueltige Rollenstandard-Aenderungsliste' USING ERRCODE='22023';
 END IF;
 IF jsonb_array_length(p_aenderungen) NOT BETWEEN 1 AND 385 THEN
  RAISE EXCEPTION 'Ungueltige Anzahl Rollenstandard-Aenderungen' USING ERRCODE='22023';
 END IF;
 IF EXISTS (
  SELECT 1 FROM jsonb_array_elements(p_aenderungen) e
  WHERE jsonb_typeof(e) IS DISTINCT FROM 'object'
    OR jsonb_typeof(e->'rollentyp') IS DISTINCT FROM 'string'
    OR jsonb_typeof(e->'rollencode') IS DISTINCT FROM 'string'
    OR jsonb_typeof(e->'fachrecht') IS DISTINCT FROM 'string'
    OR jsonb_typeof(e->'erlaubt') IS DISTINCT FROM 'boolean'
    OR jsonb_typeof(e->'erwartet') IS DISTINCT FROM 'boolean'
 ) THEN RAISE EXCEPTION 'Ungueltige Rollenstandard-Aenderung' USING ERRCODE='22023'; END IF;
 IF EXISTS (
  SELECT 1 FROM jsonb_to_recordset(p_aenderungen) c(rollentyp text,rollencode text,fachrecht text,erlaubt boolean,erwartet boolean)
  GROUP BY rollentyp,rollencode,fachrecht HAVING count(*)>1
 ) THEN RAISE EXCEPTION 'Doppelte Matrixzelle' USING ERRCODE='22023'; END IF;
 -- Deterministic role order ensures overlapping batch updates acquire row locks
 -- in the same order. Any error rolls back all previous changes and audits.
 FOR v_change IN
  SELECT * FROM jsonb_to_recordset(p_aenderungen) c(rollentyp text,rollencode text,fachrecht text,erlaubt boolean,erwartet boolean)
  ORDER BY rollentyp,rollencode,fachrecht
 LOOP
  IF public.ap02_set_role_default(v_change.rollentyp,v_change.rollencode,v_change.fachrecht,v_change.erlaubt,v_change.erwartet,p_grund) THEN
   v_count:=v_count+1;
  END IF;
 END LOOP;
 RETURN v_count;
END
$fn$;
REVOKE ALL ON FUNCTION public.ap02_set_role_defaults(jsonb,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.ap02_set_role_defaults(jsonb,text) TO authenticated;
