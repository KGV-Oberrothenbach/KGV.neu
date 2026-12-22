-- R06: Enforce the one non-rejected reading per meter, local date and
-- workflow kind already required by capture_meter_reading/submit_own_meter_reading.
-- Normalize historical annual-reading aliases without changing stored data.
-- Do not modify PA/PE contract handover readings or existing occupancy data.
-- If pre-existing duplicates exist, index creation fails atomically; do not delete data.
CREATE UNIQUE INDEX IF NOT EXISTS uq_zaehler_ablesung_active_day_art
ON public.zaehler_ablesung (
  zaehler_id,
  (ablesedatum::date),
  (CASE WHEN art IN ('JEA', 'jae', 'jea') THEN 'jea'::public.ablesung_art ELSE art END)
)
WHERE pruefstatus <> 'abgelehnt'
  AND art IN ('normal', 'einbau', 'ausbau', 'JEA', 'jae', 'jea');
