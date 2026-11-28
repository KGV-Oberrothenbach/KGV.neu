# AP08 – Prüf- und Abschlussprotokoll

Stand 28.11.2026. **AP08 bleibt offen.** Der PV-Retry ist abgenommen. Der Mitgliedsantrag v6 und die vollständige Vertrags-UI-Abnahme stehen aus.

## Rahmen und geprüftes Git-Artefakt

- Repository `KGV-Oberrothenbach/KGV.neu`, Reparaturbranch `work/ap08-jae-perf-20261127`.
- Ausgangs-HEAD `c89698248bb9b4fd37f10e71e54fe30ee7df7acf`. Lokal und auf GitHub abgeglichen, Arbeitsbaum zu Beginn sauber.
- Geprüfter Implementierungs-HEAD `683bff2dec47037134715daa775a4273f4df9732` mit PV-Migration und CI-Reparatur. Das vorliegende Protokoll wird separat versioniert.
- [Technische Arbeitsregeln aus main](https://github.com/KGV-Oberrothenbach/KGV.neu/blob/main/Documentation/KGV_TECHNISCHE_ARBEITSREGELN.md), geprüfter Blob `04b49dca2870233bb99631949fadf0464d1743ee`.
- Die 21 Einträge aus `SHA256SUMS.txt` im Archiv `CX_AP08_Uebergabe_20261128.zip` stimmen bytegenau. AP07, ProduktivDB, `main`, WPF und der separate Menü- und Altvertragserfassungsumbau lagen außerhalb der Änderungen.

## A – Pachtvertrag und DemoDB

Die DemoDB `ymxhszxfutjnljiuciyj` und Git wiesen anfangs 308 Migrationen bis `20261128215705` mit Inventar-SHA-256 `24d8dcf691515e1b6552e347182353464a05746855b104d497f7d6f5ad239f13` aus. Der vorliegende HTTP-Bericht `Nachweise/AP08_CompletionRetry.json` endete nach dem Negativtest mit HTTP 403 und dokumentierte die Ausnahme nicht.

Der instrumentierte Lauf reproduzierte für Revision 1 einen `TimeoutError` nach 15.003 ms. Drei berechtigte Aufrufe mit Revision 2 waren bereits zu diesem Zeitpunkt erfolgreich. Die installierte Funktion `complete_prepared_pachtvertrag_vor_b3` signalisierte die dauerhaft veraltete erwartete Revision mit `40001`. `20261128221143_ap08_reject_stale_lease_revision.sql` ändert genau diese Vorbedingung auf `22023`. Der separate Aktualisierungskonflikt behält `40001`. Der Zeitgewinn belegt die Wirkung der Änderung. Die Anzahl etwaiger interner PostgREST-Retries wurde nicht isoliert gemessen.

Migration mit `npx --yes supabase@2.121.0` erzeugt. Separater CLI-Arbeitsordner, Projekt-Ref vor Dry-Run und Push kontrolliert. Dry-Run und Push meldeten jeweils ausschließlich die neue Migration. Danach melden DemoDB und Git **309 Migrationen**, letzte Version `20261128221143`, SHA-256 `d4e7d77744fcf14d30804a2781d0b0bbe8d1bf116aa7e41229d30f9f49adcf84`. Fingerabdruck jeweils über die aufsteigend sortierten, mit Komma verbundenen Versionsnummern in UTF-8.

### Authentifizierter HTTP-Nachtest

Zwei getrennte echte Demo-Sitzungen mit Demo-Anon-Key und Benutzer-JWT, beide Identitäten und Fachrechte bestätigt. Aufruf `POST /functions/v1/kgv-complete-prepared-lease-contract` für Vorgang 32.

| Test | Ergebnis |
| --- | --- |
| A, Mitglied 910001, ohne PV-Fachrecht, Revision 2 | HTTP 403, `FORBIDDEN` |
| D, Mitglied 910040, mit PV-Fachrecht, Revision 1 | HTTP 409, `COMPLETE_FAILED`, 375 ms |
| D, Revision 2, drei Wiederholungen | Je HTTP 200, Pachtverhältnis 18, Fassung 7, `bereits_abgeschlossen=true` |
| Authentifizierter Download Dokument 33 | HTTP 200, PDF, 2.861.666 Bytes, SHA-256 `960c26710d9aaaf15cf0547c5221ee8a49fbed35a9b5abdff7e20487ecd95f56` |
| Logouts | Beide HTTP 204 |

Unabhängige SQL-Nachprüfung in UTC ergab `AP08RETRY_STATE_OK_NEW`. Vorgang 32 hat Status `erledigt`, Revision und Signaturrevision 2. Für Pachtverhältnis 18 existieren genau Fassungen 6 und 7, nur 7 ist aktuell. Historienhash `ae857e73a6cf730ecddb38e007741da881a377a153e38169e1cb7236a45156cc`. Genau drei Signaturbilder mit passendem Storage-Hash und ein Finaldokument, ID 33. Vorgängerfassung 6 und verworfener Ersatz 31 bleiben erhalten. Interne Abschlussfunktionen haben kein EXECUTE für `anon` oder `authenticated`, `service_role` behält EXECUTE. Keine PV-Testrechte vergeben.

## B – Mitgliedsantrag v6

Der Demo-Katalog meldet aktiv und veröffentlicht MA v5, PV v11, WV v3 und WVV v3. MA v6 ist Quellmaterial. Geprüfte SHA-256-Werte der lokalen v6-Dateien:

- `template.pdf`: `26a41188c00f4efdefa9a66b448ef21f34354ae79d2d734690edcd8e13e4a5ac`
- `field-spec.json`: `ddab85527e4a6a728ac93e6f75c4cee7affdd61460855dab3bf8f1b48eb464a6`

Die Field-Spec trennt die antragstellende Person, die drei Antragsarten, Bezugsmitglied/Bezugsparzelle, die Vertretungspositionen und den Entscheidungsblock. Der aktuelle MA-Generator akzeptiert v2/v4/v5 und lädt die aktive Vorlage. Im v5-Pfad ist der Nebenmitgliedsbezug noch als optionale zweite private Partei modelliert, und ein eigener Nebenmitgliedsantrag wird abgelehnt. Die Aufnahmedokumentation beschreibt die Finalisierung des unterschriebenen Antrags vor der Entscheidung, danach bei Aufnahme eine getrennte Bestätigung. Für v6 ist offen, ob nach dem Beschluss zusätzlich ein eigenes v6-Dokument mit ausgefülltem Entscheidungsblock entsteht oder die Entscheidung ausschließlich getrennt vom unveränderlichen Antrag dokumentiert wird. Relevant sind [Aufnahmeablauf und Nummern](NB2A_MITGLIEDSNUMMER_PDF_AUDIT.md) sowie [Retry und Entscheidung](E2E_WORKFLOW_RESUME_RETRY.md).

Demo-Kontrolle des v5-Bestands: Vorgänge 8 und 9 in `zur_signatur`, Revision und Signaturrevision 1, mit 0 bzw. 4 Signaturen. Vorgang 10 ist `erledigt`, Revision und Signaturrevision 1, vier Signaturen und Finaldokument 23. Diese Vorgänge wurden nur lesend kontrolliert.

Offen sind die fachliche Entscheidung, die durchgängige Vorlagenbindung einschließlich Altvorgängen sowie die v6-Integration in Web, MAUI, Generator, RPCs und Signaturplan. Danach sind die synthetischen HTTP- und UI-Fälle für aktiv/passiv/Nebenmitglied/Vertretung, Entscheidung, Wiederaufnahme, Konkurrenz, RLS, PDF-Hashes und unveränderliche Storage-Veröffentlichung zu prüfen. MA v6 wurde nicht aktiviert.

## C – Browser, Builds, CI und Testdeployment

Der Browserlauf verwendete frische Playwright-/Chrome-Kontexte auf `https://test-app.a-b-i.net`. Der bereits ausgewählte Vereinskontext wurde in den Testprofilen mit validierter Demo-Projekt-Ref und Demo-Anon-Key vorbelegt. Die Vereinsregister-Eingabemaske war nicht Teil des erfolgreichen Prüflaufs. Login, Navigation, sichtbare Rechte, Klicks und Downloads liefen über die tatsächlich ausgelieferte Anwendung.

| Browsercheck | Mitglied 910001 | Mitglied 910040 |
| --- | --- | --- |
| Parzellenliste | 35 sichtbare Zeilen, 547 ms, CSV 1.615 Bytes | 35 sichtbare Zeilen, 657 ms, CSV 1.615 Bytes |
| Exportdefinition Arbeitsstunden | Sichtbar | Nicht angeboten |
| JAE-XLSX | Aktiv, heruntergeladen und geöffnet, 1.130 ms | Deaktiviert |
| Metadaten-403 / sonstige HTTP 403 / Konsolenfehler | 0 / 0 / 0 | 0 / 0 / 0 |

XLSX 15.777 Bytes, SHA-256 `0e8e983cf46707edb38c4b9f1cbb872cc4cb397d479e4753a0ed26f0b7593798`. Tabellen `Tabelle1`, `JAE erweitert`, `Haupt-Unterzähler`; Kopfzellen `Garten`, `Verbrauch` und `Abrechnungsjahr` geprüft. Drei eng begrenzte Export-Overrides für den Browserlauf entfernt. Unabhängige SQL-Abfrage bestätigt null zurückgebliebene Overrides und die ursprünglichen Auswertungs-, Export-, Arbeitsstunden- und Zählerrechte beider Testkonten. Die Sichtbarkeitsprüfung ersetzt keinen separaten Negativtest mit einem fremden Objekt.

- Lokale Prüfungen am Implementierungsstand: Web 317/317, Node/Supabase inklusive Renderer 224/224, .NET Release 462/462, Web- und MAUI-Android-Release-Build erfolgreich. Vorhandene Buildwarnungen blieben bestehen.
- [GitHub Actions auf 683bff2](https://github.com/KGV-Oberrothenbach/KGV.neu/actions/runs/46196209122), sechs von sechs Jobs erfolgreich. Der isolierte CI-Replay prüft die echten Storage-Bytes vor der Vorlagenaktivierung und verwendet für den historischen CX02-Test ausdrücklich PV v9. Anwendungstests für die Demo-Abnahme liefen gegen die DemoDB.
- Öffentliche Release-Metadaten bestätigen `kgv-web-test`, Web 0.8.2.15 / Revision 1, ausgelieferter Web-Commit `009f4cf0764255272b983fd17671693770e7064a`, Test / Zwischenstand, Nur Web. Live Edge-Versionen: `kgv-generate-contract` v17, `kgv-complete-prepared-lease-contract` v6, `kgv-send-contract-documents` v7. Der neue Fix ist eine DemoDB-Migration. Ein neues Web- oder Edge-Deployment war für diese Änderung nicht erforderlich.
- Offene reale UI-Nachweise: Pachtvorschau samt gebundenem Vorgang, MA v5-Wiederaufnahme, v6-Endablauf und separater Fremdobjektfall. Der vorhandene HTTP-Nachweis zur PV-Vorschau bleibt gültig für seinen damaligen Prüfstand. MAUI-Android: Release-Build bestanden. Der isolierte API-36-Emulator meldete für ADB `device unauthorized`; Installation und App-Interaktion konnten in dieser Sitzung nicht nachgewiesen werden.

## D – Abnahmestand

| Umfang | Status | Nachweis oder Freigabegrenze |
| --- | --- | --- |
| A · PV-Abschlussidempotenz | PASS | Authentifizierter Negativ- und Positivtest, HTTP-PDF-Hash, unabhängige SQL-Persistenz und ACL |
| B · MA v6 | OFFEN | Entscheidungsdokument klären, Kompatibilität und Integration umsetzen, danach Demo-Abnahme |
| C · Web-Export/JAE, Builds, isolierter CI-Replay | PASS | Live-Browser-Nachweis, zwei Release-Builds und sechs grüne CI-Jobs |
| C · Vertrags-UI und vollständiger Objektscope | OFFEN | PV-/MA-Vertragsabläufe und eigener Fremdobjektfall fehlen |
| C · MAUI-Fachabläufe | OFFEN | Android-Release-Build vorhanden, authentifizierte UI-Abnahme fehlt |
| D · Protokoll und Reparaturbranch | PASS | Migration und CI-Änderungen nachprüfbar gepusht, Protokoll versioniert |
| AP08 gesamt | OFFEN | B und die offenen UI-Nachweise aus C fehlen |

Ausgangsnachweise: [AP08 R1/R2](AP08_R1_R2_20261127.md), [Vorlagenintegration](AP08_TEMPLATE_REPAIR_20261127.md), [AP07-Abschluss](AP07_ABSCHLUSS_20261128.md) und die Prüfnachweise aus dem Übergabearchiv. Die dort belegten WV-/WVV-Endabläufe (22/23, Dokumente 31/32), der abgeschlossene PV und AP07 wurden nicht erneut angelegt oder versendet. Eine Produktivfreigabe bleibt ein separater Auftrag.
