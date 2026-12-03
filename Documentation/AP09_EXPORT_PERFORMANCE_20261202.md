# AP09 – Folgekorrektur: Exportperformance unter Fachrechte 2.0

Stand: 02.12.2026. Basis: `main` / `bb2b01556fcfa50e4c8106168abc750a126568b4` (Release 0.8.3). Kleine Reparatur direkt auf main gemäß ausdrücklicher Nutzerentscheidung. ProduktivDB bleibt bis zu gesonderter Freigabe auf 317 Migrationen.

## Fehler und Reproduktion

Web: Export → Zähler – Eichfälligkeit; PostgreSQL SQLSTATE 57014, 23:29:38 MEZ. Produktivbestand 112 Zähler, davon 55 fällig/bald fällig, 97 Mitglieder. Administrativer SQL-Quellenaufruf: 55 Zeilen in 77,090 ms. Im simulierten SQL-Kontext des angemeldeten Benutzers (vorhandene Session-ID, Rolle authenticated, keine echte HTTP-Anmeldung): Abbruch bei 8 s. Fehlerkette: `rpc_execute_export` → `rpc_export_zaehler_eichfaelligkeit_json` → `rpc_export_zaehler_eichfaelligkeit` → `ap08_can_read_mitglied_row` → `ap02_has_effective_right` → `ap02_calculate_user_rights`. Alle erforderlichen Fachrechte waren vorhanden. Arbeitsstundenexport im gleichen Kontext: 63 Zeilen in 2628,487 ms.

## Änderung

Migration `20261202224225_ap09_member_read_rls_performance.sql` ändert ausschließlich die SELECT-Policy `mitglied_select_authorized_scope`. Der bestehende Helper wird mit drei NULL-Argumenten einmal pro SQL-Statement für die zeilenunabhängige Lesebefugnis ausgewertet. NULL kann keinen zeilenabhängigen Eigen-, Vertreter- oder Erstellerzugriff begründen. Wenn die allgemeine Prüfung nicht erlaubt, entscheidet unverändert der ursprüngliche Helper pro Zeile. Sitzungsbindung, expliziter Entzug, Objektscope, Rollen, Grants, Helper und übrige Policies bleiben unverändert. CASE erzwingt die Auswahl des Zweigs. Die Vorbedingung sichert Helper-Body, Eigenschaften und bisherige Policy ab. Keine Timeout-Erhöhung, kein neuer SECURITY DEFINER, kein dauerhafter Berechtigungscache. Siehe [Supabase RLS performance](https://supabase.com/docs/guides/database/postgres/row-level-security#call-functions-with-select).

Lesender Produktivvergleich des bisherigen Prädikats mit dem äquivalenten InitPlan-Kandidaten (OR-Variante): identische 97 Zeilen, 526,641 ms gegenüber 12,436 ms; die tatsächlich installierte CASE-Variante wurde anschließend auf Demo geprüft. Demo und VDB hatten vor der Korrektur identische Helper-Definition und Policy. Vorabvergleich aller 76 Demo-Mitgliedszeilen in vier Kontexten (Admin, Vorstand, normales Mitglied, ungültige Sitzung): 304 Vergleiche, 0 Abweichungen.

## Ausgeführte Demo-Prüfungen

Migration auf DemoDB `ymxhszxfutjnljiuciyj` eingespielt; tatsächliche DB-seitig vergebene Version `20261202224225`, Historie 318. Die CLI-Migrationserzeugung war in der Arbeitsumgebung nicht erreichbar; die von Supabase vergebene Version und gespeicherten SQL-Statements wurden direkt aus der Migrationshistorie übernommen. SQL-Rollback-Prüfung mit zwei vorhandenen Demo-Identitäten, echter vorhandener Session-ID und simulierter SQL-Rolle authenticated; keine echten HTTP-JWT-Tests. Negativfälle vor Positivfällen. Die Demo hatte nur einen fälligen Zähler; temporär wurden 55 eindeutig markierte synthetische Zähler, Parzellen und Belegungen angelegt sowie die erforderlichen Rechte im Rollback-Block gewährt.

| Export | Zeilen | Zeit (ms) | Negativ ohne Exportrecht |
| --- | ---: | ---: | --- |
| Zähler – Eichfälligkeit | 56 | 309,31 | 42501 |
| Arbeitsstunden (Zusammenfassung 2026) | 48 | 1080,90 | 42501 |
| Mitgliederliste | 52 | 119,77 | 42501 |
| Parzellenliste | 90 | 48,40 | 42501 |
| Datenschutzliste | 52 | 54,33 | 42501 |
| Jahresablesung 2026 | 79 | 369,13 | 42501 |

Alle 55 synthetischen Zähler kamen mit nichtleerer Empfängerzuordnung zurück; ein zeilenweiser Soll-ID-Vergleich wurde nicht ausgeführt. Reale RLS-Kontrolle: Admin 76 Zeilen, normales Mitglied 1 eigene Zeile, individueller Entzug `mitglied.lesen` 0 Zeilen, ungültige Sitzung 0 Zeilen. Rollback durch PL/pgSQL-Subtransaktion; Fingerprint von Parzellen, Zählern, Belegungen und Overrides davor/danach identisch. Unabhängige Bestandsnachkontrolle: 36 Parzellen, 33 Zähler, 21 Belegungen, 1 fälliger Zähler, 0 Benutzer mit Exportrecht; temporäre Rechte und Daten vollständig entfernt. Kein produktiver Schreibzugriff.

## Restabnahme

- Zielwert <1 s für alle Exporte: fünf erreicht, Arbeitsstunden 1,081 s knapp darüber; kein Timeout. Keine weitere, unnötig breite Rechteänderung in diesem kleinen Reparaturblock.
- Offen: echte authentifizierte HTTP-E2E-Prüfung beider Demo-Identitäten (lokale DPAPI-Testgeheimnisse), HTTP-/UI-Regression Web/MAUI, PDF-/CSV-Ergebnisprüfung, produktive Migration erst nach Freigabe und erneuter Zielkontrolle. Die neue SQL-Policy benötigt für sich genommen keinen neuen AWR-Build.
- DB-Tests bestanden, kein vollständiger CI-/Build-/HTTP-E2E- oder Produktionsnachweis. Die ProduktivDB hat zum Zeitpunkt der Vorbereitung weiterhin 317 Migrationen und die ursprüngliche Policy.
