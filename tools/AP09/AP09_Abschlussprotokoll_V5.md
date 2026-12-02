# AP09 – Abschlussprotokoll / Freigabestand

Stand 02.12.2026. **Vorbereitung weit fortgeschritten, produktive Ausführung NICHT freigegeben.**

## Unabhängig kontrollierter Ausgangsstand
- GitHub main `f2dfae0e3a2872167259f56924e55fadbb770668`; technische Arbeitsregeln Blob `04b49dca2870233bb99631949fadf0464d1743ee` erneut gelesen.
- VDB `itjcabiibuodkxayhvjq`: 255 Migrationen, letzte `20261121155022`, History-MD5 `1e26e9b8a81757fee907547bf7d8f94f`.
- DemoDB `ymxhszxfutjnljiuciyj`: 317, letzte `20261201171512`, History-MD5 `f89a4fbd4c0f5476cc364d13e4af90e5`.
- Live Web 0.8.2, Test-Web 0.8.2.20: erwartete Zustände. MAUI Git 0.8.2.20/231; tatsächlicher Release-/Installationsstand nicht belegt.
- Keine Git-Änderung, keine VDB-/Demo-Mutation, kein Deployment, kein WPF/AWR.

## Nachweise und Grenzen
- Dry-Run exakt 62 Migrationen, Liste `AP09_Migrationsliste.tsv`; alle 317 Migrationen sowie 365 Git-Dateien im Kandidatenlauf bytegeprüft.
- V4 lokaler synthetischer Replay: 255 + 62 erfolgreich, 97 Mitglieder, 80 Parzellen, 112 Zähler, 221 künstliche Foto-Referenzen, 4 Dokumente, 12 Auth-Identitäten, 11 App-Benutzer. Negativtest Foto-Provenance erfolgreich, Service-Kontext zurückgesetzt. 18 neue Asset-Uploads inklusive Rückdownload, Storage-Trigger unverändert. Von den 32 alten Storage-Pfaden nur 2 echte lokale Altdateien, 30 Metadaten-Fixtures; keine vollständige Wiederherstellung alter Originale.
- Abschluss-SQL lokal erfolgreich: 5 historische inaktive Katalogversionen, 27 Katalogzeilen, 50 Storage-Metadaten, 7 aktive Vorlagen, Mitgliedsantrag v6, A09 Bauausschuss. Absichtlich später Fehler führt zu Rollback; Wiederholung unverändert; falsche Identität abgelehnt. Identitätsanker synthetisch, produktiver SQL-Entwurf separat unverändert. `postSqlRuntimeVerified` auf true gesetzt; sämtliche Ausführungsgates einschließlich interner Sperre bleiben geschlossen.
- 9 SQL-Dumps, 32 echte Storage-Dateien, 13 Edge-Funktionen mit 26 Quelldateien, Auth/DataAPI/Storage-Konfigurationsdaten DPAPI-verschlüsselt, Integrität/Entschlüsselung nachgewiesen. Secrets nicht exportiert; keine tatsächliche Wiederherstellung. Zwei zusätzliche kombinierte Dumps (10/11) sind neu und werden im gezielten lesenden Zusatztest geprüft, nicht als bestandener Test behauptet.
- Manuelle Drive-Kopie: 314 Dateien SHA256-geprüft laut Bedienerausgabe, `H:\Meine Ablage\KGV-APP_Sicherung_20261202_000703`. Referenzen: 225 (4 Dokumente + 221 Fotos). Abdeckung aller Referenzen und abgeschlossener Cloud-Sync nicht unabhängig nachgewiesen. Kopie im selben Konto keine unabhängige Disaster-Recovery-Sicherung. Keine Google-Tokens.
- Produktive Konfigurationsprobe: Access-Token-Hook deaktiviert, keine Hook-URI, Konfiguration gesichert; Wiederherstellung etwaiger redigierter Secrets nicht belegt. SMTP `smtpPassword` vorhanden; kein tatsächlicher Mailversand getestet.

## Komponentenplan
- 18 fehlende Vorlagenobjekte vor SQL. 5 historische Versionen inaktiv, 4 neue aktive Vorlagen (Mitgliedsantrag v6, Pachtvertrag v11, Wartungsvertrag v3, Verlängerung v3); alte gebundene Versionen behalten. 2 inaktive Entwürfe ohne Dateien unverändert. Keine Demo-Datenkopie.
- 12 Edge-Funktionen aktualisieren; `kgv-complete-prepared-membership-application` source-identisch, behalten; `clever-task` nicht übernehmen. `verify_jwt` beider Projekte stimmt je Funktion; tatsächliche Ziel-Importmap/Deno-Runtime und Deployment-/Rollback-Laufzeit noch nicht abschließend geprüft. Keine produktiven Secrets überschreiben.
- Fachrechte gemäß bisheriger Entscheidung: individuelle Altmasken behalten, nicht automatisch übertragen. A09 gezielt zum Bauausschuss, geschützter Admin bleibt. Rollenzuordnung in `AP09_Fachrechte_Replay_und_Ziel.tsv`; keine individuellen Freigaben vor Vorstandsdokument.

## Verbindliche offene Freigabepunkte
1. Kombinierte Dumps noch lokal prüfen, danach für finalen Wartungszeitpunkt frische zusammenhängende Sicherung; keine Probe als endgültige Sicherung ausgeben.
2. Tatsächlicher Restore der realen Sicherung in separatem nachweisbar geschütztem Ziel; bisherige EFS/DPAPI-Prüfung genügt nicht für Docker-Datenträger/Swap/Pagefile. Alternativ ausdrücklich genehmigte, dokumentierte Risikobehandlung, nicht als Restore-Erfolg ausgeben. Keine echten Vereinsdaten in ungeschützten Docker/WSL-Speicher oder DemoDB kopieren. Unabhängige verschlüsselte Kopie mit separat aufbewahrtem Wiederherstellungsschlüssel nötig für Rechner-/Kontoverlust.
3. Wirksames Wartungsfenster einschließlich alter Web-/MAUI-Clients, direkter API-, Auth-/Storage-/Edge-Zugriffe und Jobs. Ein Webbanner, eine Bedienerbestätigung oder unveränderte Prüfsummen allein beweisen keine Schreibsperre. Vorherige Prüfung und dokumentierter Nachweis der tatsächlichen Sperre erforderlich; alte Clients dürfen nach Cutover nicht unkontrolliert inkompatible RPCs aufrufen. Keine neue produktive Sperre ohne Genehmigung in AP09 setzen.
4. Live-/Test-Versionen nicht angleichen, bevor koordiniertes Cutover-Fenster und explizite Freigabe vorliegen. Edge-Bundle-/Importkonfiguration und Release-Commitbindung gesondert absichern. Nach Migration gezielte migrationsrelevante Auth-/RLS-/HTTP-Abnahme; kein vollständiger AP01–AP08-Retest.
5. Migrationsrunner bleibt ein gesperrter Kandidat. Produktiver Zweig nicht ausgeführt. Kein automatischer Wiederanlauf nach Fehler; Migrationspräfix und Komponentenstand feststellen, Wartungsfenster geschlossen halten, kontrollierte Wiederherstellung oder gezielten Forward-Fix entscheiden. Keine automatische Rücksicherung auf VDB.

## Paket
`AP09_1Klick.ps1`, `AP09_FinaleSicherung.ps1`, `AP09_Komponenten.ps1`, `AP09_AbschlussSQL_GESPERRT.sql`, Manifeste, Zielkontrollen und dokumentierte Prüfnachweise bleiben erhalten. V5 fügt nur den V4-Bericht, diesen Freigabestand, die gezielte Restore-Vorprüfung und den Nachweisflag für das lokal getestete Abschluss-SQL hinzu. Kein neuer Code im produktiven Runner. Alle sonstigen Freigaben false. V5 ist keine Freigabe und kein Start für Chat 31.

## Ausführung der neuen Zusatzprüfung
Nur `AP09_RestoreVorpruefung.ps1 -ResultPath <Pfad> -RunId <32 hex>` über den geprüften ZIP-Startblock. Lesender VDB-Zugriff über vorhandene CLI-Anmeldung. Zwei schemaübergreifende Dumps in geschützter EFS/DPAPI-Ablage, Verifikation der Datenanzahlen und Entschlüsselung, Geschäftsbestands-Fingerprint vor/nach Probe. Zusätzliche lesende BitLocker-WMI-Diagnose. Kein Restore, kein Deployment, keine Secrets/Backup-Dateien im Ergebnis. Bei nicht verfügbaren WMI-Rechten keine Verschlüsselung als nachgewiesen werten. Keine Administratorrechte automatisiert anfordern. Der V5-Skriptparser und Laufzeittest erfolgen auf Windows, da im Erstellungscontainer kein pwsh vorhanden.
