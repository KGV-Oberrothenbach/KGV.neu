-- AP08-R4: the admin supplementary role must provide every catalogued read right.
-- Keep the existing system administration rights, other role mappings, and overrides unchanged.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.zusatzrolle WHERE code = 'admin' AND aktiv) THEN
        RAISE EXCEPTION 'AP08-R4: active admin supplementary role missing';
    END IF;
    IF (SELECT count(*) FROM public.fachrecht WHERE aktiv AND operation = 'lesen') <> 11
       OR (SELECT count(*) FROM public.fachrecht WHERE aktiv AND operation = 'lesen' AND code IN (
          'arbeitsstunden.lesen', 'auswertung.lesen', 'benutzer.lesen',
          'berechtigungen.lesen', 'dokument.lesen', 'finanzen.lesen',
          'mitglied.lesen', 'parzelle.lesen', 'vereinsdaten.alle_lesen',
          'vorgang.lesen', 'zaehler.lesen')) <> 11 THEN
        RAISE EXCEPTION 'AP08-R4: unexpected read-right catalogue';
    END IF;
END $$;

INSERT INTO public.zusatzrolle_fachrecht (zusatzrolle_code, fachrecht_code)
SELECT 'admin', code
FROM public.fachrecht
WHERE aktiv AND operation = 'lesen' AND code IN (
    'arbeitsstunden.lesen', 'auswertung.lesen', 'dokument.lesen', 'finanzen.lesen',
    'mitglied.lesen', 'parzelle.lesen', 'vorgang.lesen', 'zaehler.lesen'
)
ON CONFLICT DO NOTHING;
