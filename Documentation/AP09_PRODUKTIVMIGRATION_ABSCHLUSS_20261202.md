# AP09 – Produktivmigration auf Fachrechte 2.0: Abschlussstand

Stand: 02.12.2026 (MEZ). Status: technische Migration und Wiederöffnung abgeschlossen; funktionale Produktionsabnahme weiterhin offen.

## Git und Referenzen

- Ausgangsstand: `f2dfae0e3a2872167259f56924e55fadbb770668`; veröffentlichter Release-Commit 0.8.3 MAUI/Web: `bb2b01556fcfa50e4c8106168abc750a126568b4` auf `main`.
- Die vollständige historische AP09-Vorbereitung einschließlich Migrationsliste, Sicherungs-, Recovery-, Wartungs-, Abschluss-SQL und Prüfskripten ist im separaten, gepushten Commit [`d59a18b43528f2f3fafc243860527a696e2cf2a4`](https://github.com/KGV-Oberrothenbach/KGV.neu/tree/d59a18b43528f2f3fafc243860527a696e2cf2a4/tools/AP09) erhalten. Die dortige ältere Freigabedokumentation beschreibt den damaligen gesperrten Kandidaten, nicht den jetzt erreichten Endzustand. Es wird kein gesperrter Runner auf `main` übernommen.
- [62er-Migrationsliste](https://github.com/KGV-Oberrothenbach/KGV.neu/blob/d59a18b43528f2f3fafc243860527a696e2cf2a4/tools/AP09/AP09_Migrationsliste.tsv), [Zielkontrolle](https://github.com/KGV-Oberrothenbach/KGV.neu/blob/d59a18b43528f2f3fafc243860527a696e2cf2a4/tools/AP09/AP09_Zielkontrolle.sql), [Wartungscontroller](https://github.com/KGV-Oberrothenbach/KGV.neu/blob/d59a18b43528f2f3fafc243860527a696e2cf2a4/tools/AP09/AP09_Wartungssteuerung.ps1).

## Tatsächlich ausgeführter Lauf

Ziel: ProduktivDB `itjcabiibuodkxayhvjq`; DemoDB `ymxhszxfutjnljiuciyj`. Run-ID `da401b81eba74616b84b8b954b9a5d12`.

Aus den in Chat 31 dokumentierten Laufnachweisen: Ausgang 255 Migrationen, letzter Stand `20261121155022`; Sicherung/portable USB-Recovery mit 75 Einträgen und gemeldetem Rücklesen, Drive-Nachweis übernommen. Data API abgeschaltet, SQL-Wartungsschutz aktiv, 18 fehlende Vorlagenassets übertragen. Der erste SQL-Teilstand war 26/62, die Fortsetzung endete erfolgreich (`SQL_PUSH_OK`) mit 317 Migrationen. Abschluss-SQL (`AP09FINAL_OK_END`) und 13 Ziel-Edge-Deployments wurden gemeldet; Abschlussstatus `ABSCHLUSS_SQL_UND_EDGE_OK`, Data API weiterhin HTTP 503. Die technischen Einzelberichte des lokalen Laufs wurden nicht erneut byteweise gelesen; insbesondere kein neuer Drive- oder vollständiger Plattform-Restore-Nachweis behauptet.

Nach AWR-Release 0.8.3 und Wiederaktivierung der Data API blieb die zusätzliche SQL-Wartungssperre zunächst aktiv. Auth-Log 23:00:42 MEZ: HTTP 500, `AP09_MAINTENANCE_WRITE_BLOCKED`, SQLSTATE 42501 bei Session-Erstellung. 276 aktive Wartungstrigger (auth 52, public 210, storage 14) wurden unabhängig festgestellt. Der freigegebene Wartungscontroller meldete am `2026-12-02T22:05:27.9651205Z` `WARTUNG_KONTROLLIERT_BEENDET`, `maintenanceActive=false`, `writesToProduction=true`, `guardsRemoved=true`. Der Benutzer konnte danach die Web-App praktisch testen.

## Unabhängige Nachkontrolle des produktiven Endzustands

| Kontrolle | Ergebnis |
| --- | --- |
| Migrationshistorie beim AP09-Abschluss | 317; letztes SQL `20261201171512` |
| Fingerprint der sortierten Versionsnummern | `f89a4fbd4c0f5476cc364d13e4af90e5` |
| GitHub main / DemoDB / ProduktivDB vor Folgekorrektur | Exakt dieselben 317 Versionsnummern; keine fehlenden/zusätzlichen Versionen |
| Wartungstrigger / temporäres Wartungsschema | 0 / 0 |
| Mitglieder / Parzellen / Zähler / Belegungen | 97 / 80 / 112 / 79 |
| Dokumente / App-Konten / Auth-Konten / geschützter Admin | 4 / 11 / 12 / 1 |
| Vorlagenkatalog / aktive Vorlagen / Storage-Vorlagenassets | 27 / 7 / 50 |
| Edge Functions | 13 aktiv; Inventar-Digest unabhängig aus Slug, Version, verify_jwt und ezbr_sha256 rekonstruiert |

Der unabhängig berechnete Edge-Digest stimmt mit dem Laufnachweis überein: `2d74d52834d6f5dc8579999e89b1d9772394b7a69e68f65f30a2ed71a483aa37`. Dies ist ein Metadaten-/Bundlehash-Inventarnachweis, kein erneuter Bytevergleich sämtlicher heruntergeladener Quellen/Importmaps.

## Offene Punkte und Folgearbeiten

- Vollständige funktionale Produktionsabnahme (Web und MAUI) ist nicht abgeschlossen; Web-Anmeldung und Arbeitsstundenexport wurden praktisch bestätigt. Android-Verteilung und sämtliche funktionalen Abläufe sind separat nachzuweisen. Das AWR-Release steht auf main; eine serverseitige Altclient-Sperre wird nicht behauptet.
- Bei der Produktionsprüfung wurde im Eichfälligkeitsexport ein reproduzierbarer 8-s-Timeout gefunden. Die gesonderte Folgekorrektur ist in [AP09_EXPORT_PERFORMANCE_20261202.md](AP09_EXPORT_PERFORMANCE_20261202.md) dokumentiert. Sie gehört nicht zu den ursprünglichen 317 Migrationen.
- Neues Pachtverhältnis-Modell: 0 Pachtverhältnisse und 0 Beteiligungen trotz 79 vorhandener Altbelegungen. Das ist ein noch gesondert zu klärender Altbestandsübergang, kein belegter Datenverlust und nicht Teil der Exportkorrektur.
- Lokaler Arbeitsbaum, lokale Sicherungsdateien und Android-Gerät sind in dieser Nachprüfung nicht direkt zugänglich. Keine personenbezogenen IDs, Schlüssel, Tokens oder Passwörter werden veröffentlicht.
