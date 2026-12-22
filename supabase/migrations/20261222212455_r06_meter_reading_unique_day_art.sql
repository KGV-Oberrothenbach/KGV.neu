-- R06: Enforce one non-rejected reading per meter, local date and workflow kind.
-- Normalize historical annual-reading aliases without changing stored data.
-- Some databases contain the legacy uppercase JEA enum label, fresh databases do not.
-- Build the same immutable enum expression using only labels actually present.
-- Do not modify PA/PE contract handover readings or existing occupancy data.
-- Existing duplicates cause atomic failure; do not delete data.
DO $r06$
DECLARE
  annual_labels text;
BEGIN
  SELECT string_agg(quote_literal(e.enumlabel::text), ', ' ORDER BY e.enumlabel)
  INTO annual_labels
  FROM pg_catalog.pg_enum e
  WHERE e.enumtypid = 'public.ablesung_art'::regtype
    AND e.enumlabel IN ('JEA', 'jae', 'jea');

  EXECUTE format($index$
    CREATE UNIQUE INDEX IF NOT EXISTS uq_zaehler_ablesung_active_day_art
    ON public.zaehler_ablesung (
      zaehler_id,
      (ablesedatum::date),
      (CASE WHEN art IN (%s) THEN 'jea'::public.ablesung_art ELSE art END)
    )
    WHERE pruefstatus <> 'abgelehnt'
      AND art IN ('normal', 'einbau', 'ausbau', %s)
  $index$, annual_labels, annual_labels);
END
$r06$;
