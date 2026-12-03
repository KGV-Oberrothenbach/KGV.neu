# Serienbriefe – Produktionsreife: CI- und Migrationsvorprüfung

Basis `6eebbd15ac895e8274a1d899b38c8fb2d9113708`, CI 47204732435: .NET/MAUI erfolgreich, Node 195/227, 32 fehlgeschlagen (31 unbekannter Serienbrief-Import, 1 veraltete Anzahl der Identitätsprüfungen); lokaler Supabase-Replay `NAVIGATION_PRECONDITION`.

AWR-Test/Zwischenstand 0.8.3.1 wurde anschließend als `c7e0f190e6448da8f351ed4bc03b0cf3c018d0f4` direkt auf dem genannten Basiscommit veröffentlicht. GitHub bestätigt ausschließlich `KGV.Maui/KGV.Maui.csproj` mit den Versionsänderungen 0.8.3 → 0.8.3.1 und Android-Code 232 → 233. Der neue Prüflauf ist an diesen Commit gebunden; alle fünf Reparatur-Basisblobs und die unveränderten PDF-Assets werden weiterhin geprüft.

## Reparaturumfang

- Tatsächliche Serienbrief-Module im vorhandenen Node-Edge-Harness laden, keine Scheinimplementierung oder geänderte fachliche Assertions. Tests für ungültige Sitzung und Edge-Authentifizierung ergänzen.
- Identitäts- und Zustandsprüfungen für Claim, Release und Druckabschluss gezielt je Funktion kontrollieren statt Anzahl 2 zu verlangen; zusätzliche Reservierung vor SMTP für Serienbriefe prüfen.
- **Einzige Änderung an einer bereits in Demo installierten Migration** `20261203150309`: Funktionskörper bei der Vorprüfung LF-normalisieren und für `entscheide_mitgliedsaufnahme` den kanonischen LF-MD5 `2850528e53db04aee2006c58cc784629` verwenden. Der zuvor auf Demo passende CRLF-MD5 lautet `1dbe32909ed221c94e4e19972c28c9d7`. Der unveränderte Git-Funktionskörper aus `20261128225417` und der produktive Istkörper haben den LF-Hash; LF/CRLF sind nachweislich inhaltlich identisch. Andere Hash-, Anker- und Policy-Prüfungen bleiben wirksam. Kein Replay der bereits installierten Demo-Migration; keine Änderung ihrer gespeicherten Historie. Diese eng begrenzte Abweichung des Migrationsquelltextes ist bewusst dokumentiert. Alle sechs vorhergesagten normalisierten Funktions-Endhashes sind im Nur-Lese-Vergleich identisch mit Demo: `d229099ea3fa9b709c42667c9711ccb4`, `ab8bdbc489d352ae98f0121baef414ae`, `7173ad3261d95b72695433c1c0d56c1a`, `bbba246e279e4484c93942d366d0ce82`, `d91e1b9344310f9be0aefa51eae7e629`, `ae26f4d78461d85a20f31efbf0d1ae31`.
- CI-Replay stellt zusätzlich die unveränderten v2-Assets bereit. Unabhängige Web-Prüfungen laufen auch bei einem fehlgeschlagenen Node-Regressionstest; abhängige Schritte bleiben gesperrt.

## Sammellauf und gezielte Nachprüfung

Erster Sammellauf auf Index `b426802dcccb7ae66c5b2d60e8c7c3808e1c8fba`: 10 Prüfblöcke erfolgreich, 4 fehlgeschlagen, 0 übersprungen. SQL/Node 230/230, Serienbrief 31/31, Core/Contract 10/10, MAUI Contract 27/27, .NET und beide Builds bestanden. Web-Sicherheit 180/182, übrige Web-Fachtests 150/155, beide Deno-Aufrufe scheiterten an npm-Auflösung. 104 eindeutige CS8603-Stellen werden separat bearbeitet. Die ursprünglichen Testergebnisse bleiben erhalten.

Die beiden veralteten Contract-Assertions prüfen nun ausdrücklich unabhängige benannte Rechte und serverseitig geladene Menübereiche sowie die Trennung von Lese-Navigation und Schreibrecht für Saison/Vereinskonfiguration. Ein ausschließlich in Node-Tests verwendeter, eng auf lokale Erweiterungsauflösung beschränkter Resolver unterstützt die vorhandenen extensionless TypeScript-Imports; die fachlichen Tests bleiben unverändert. CI führt die vollständige Web-Testdateiliste aus. Deno prüft bytegetreu aus dem Index kopierte Edge-Quellen in einem isolierten Ordner mit `--node-modules-dir=auto --no-lock`.

Visuelle Sichtprüfung der synthetischen PDFs: Hashes `c4438ef4b98798ad8071348fff222a456c93dbff3d0240c7d7f7bd1af651bce4` und `c705ddc657116c8aad951dd70081f8cf99bd74d92f0e236fc8a14142e8105058` stimmen. Einseitiger Brief und zweitseitiger Brief mit allen 45 Absätzen, Kopf-/Fußzeile und Seitennummern ohne sichtbare Überlappungen oder abgeschnittene Texte. Der relativ kleine feste Textbereich auf Seite 1 bleibt bewusst unverändert. Physischer Druck und Umschlagfenster sind nicht geprüft.

## Nachweis und Grenzen

Die bisherige 131/131 authentifizierte Serienbrief-Demo-Abnahme bleibt gültig, da keine fachliche Anwendungs- oder Edge-Logik geändert wird. Der vollständige neue CI-Lauf und die praktische Web-/MAUI-/PDF-Abnahme sind getrennte Freigabekriterien. Keine neue Migration, keine Änderungen an Demo- oder ProduktivDB, kein Edge-Deployment, kein Release. WPF ausgeschlossen. Die ProduktivDB wurde ausschließlich gelesen (318 Migrationen, fünf fehlen, v2 noch nicht vorhanden, Rollenmatrix 55/5/2, Rollen-Funktionshashes und drei Policy-Hashes passend). Die Prüfung aller Produktionsvorbedingungen ist erst mit grünem vollständigen Replay und kontrolliertem späteren Rollout abgeschlossen.


## Abschliessende Web-Nachpruefung - 377 Tests

- Ergebnis: 377 von 377 Tests bestanden.
- Exitcode: 0.
- Fehlgeschlagen: 0.
- Uebersprungen: 0.
- Abgebrochen: 0.
- TODO: 0.
- Gepruefter Index-Tree:
  d1b4b1cd71fb28276808ecb3646c338d151a06d0
- Die beiden veralteten Exporttests wurden korrigiert.
- Der geschuetzte Export-Gateway bleibt unveraendert.
- Seit dem vorherigen Nachpruefungsindex wurde
  ausschliesslich export-service.test.ts geaendert.
- Bisherige unveraenderte Pruefnachweise bleiben
  als solche gekennzeichnet.
- CS8603-Warnungen bleiben zurueckgestellt.
- GitHub-CI-Replay und praktische UI-Abnahme
  stehen weiterhin aus.
- Keine Produktivfreigabe.
- Keine Datenbankaenderung durch diese Nachpruefung.
