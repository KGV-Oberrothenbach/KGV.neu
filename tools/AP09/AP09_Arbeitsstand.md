> V7: Real-SQL-Restore erfolgreich; siehe `AP09_Abschlussprotokoll_V7.md`. Portable Probe und verbindliche Cutover-Freigaben noch offen.

> Aktueller Stand V5: `AP09_Abschlussprotokoll_V5.md` hat Vorrang. V4-Abschluss-SQL lokal bestanden. Produktiv-Ausführung gesperrt.

> HISTORISCHER STAND V1 – Änderungen und aktueller Prüfstart in AP09_README_V2.md.

# AP09 – Komponentenprobe und Ausführungsentwurf

Stand 01.12.2026, Git main f2dfae0e3a2872167259f56924e55fadbb770668.
ProduktivDB itjcabiibuodkxayhvjq: 255 Migrationen, letzte 20261121155022, History-MD5 1e26e9b8a81757fee907547bf7d8f94f. DemoDB ymxhszxfutjnljiuciyj: 317 Migrationen, letzte 20261201171512, History-MD5 f89a4fbd4c0f5476cc364d13e4af90e5. Technische Arbeitsregeln aus main erneut gelesen, Blob 04b49dca2870233bb99631949fadf0464d1743ee.

## Abgeschlossene Nachweise

- V3-Replay: 255 Basismigrationen, synthetischer Bestand (97 Mitglieder, 80 Parzellen, 112 Zähler, 4 Dokumenteinträge, 12 Auth-Identitäten, 11 App-Benutzer); 18 Vorlagendateien echt hochgeladen/rückgelesen, 4 lokale Fixture-Objekte ersetzt, 14 neu; alle 62 ausstehenden Migrationen ausgeführt; 317 Gesamtmigrationen; Datenanzahlen, geschützter Admin, alte Masken, 55 Fachrechtzeilen je Benutzer geprüft; v6 lokal aktiviert, v5 erhalten; nur eigener Docker-Stack bereinigt. Keine echten personenbezogenen Daten wiederhergestellt.
- 9 SQL-Dumps und 32 tatsächliche Storage-Dateien lokal DPAPI-verschlüsselt, EFS-Rohablage, Entschlüsselung und SHA256 geprüft. Probe ohne Schreibruhe; keine endgültige Produktivsicherung. Keine erneute Sicherung dieser bereits geprüften Komponenten in diesem Paket.
- SMTP-Secret `smtpPassword` ist vorhanden; die drei relevanten Ziel-Funktionen unterstützen es. Keine Testempfänger-Umleitung per `SMTP_TEST_RECIPIENT` vorhanden. Kein tatsächlicher Versandnachweis.
- 13 produktive Edge Functions, 26 ausgelieferte Quelldateien, exakte Git-Blob-SHA1 und LF-normalisierte SHA1 in AP09_EdgeRollback.tsv aus Live-Connector-Auslesung. 12 Funktionen benötigen Aktualisierung; identische Funktion bleibt. Deno-Konfigurationsersatz nur bei exaktem Hashnachweis. Ein Deploy-/Rollback-Test ist nicht durchgeführt.
- Produktiver Drive-Bestand über alle 9 Referenzspalten abgeglichen: 4 Dokumente plus 221 Ablesefotos, 225 eindeutige Referenzen. Bisher nur 4 Dokumentmetadaten geprüft, keine Originalbytes gesichert. Drive-IDs verbleiben ausschließlich im lokalen verschlüsselten Manifest.

## Fachrechte und Datenübernahme

Frühere ausdrückliche Entscheidung (21.11.): keine automatische Übersetzung individueller Alt-Grants/Revokes; Altwerte behalten, spätere konkrete Anpassung nach Vorstandsdokument. Geschütztes Adminkonto bleibt. Kein automatischer Admin-Zuschlag für ungeschützte Altadmins. A09 gehört zum Bauausschuss, während Legacy-Vorstand-Fallback die falsche Hauptrolle liefert; Identitätsbindung pseudonymisiert und einmalig aus VDB lesend ermittelt. Korrekturentwurf mit Audit, Vor- und Nachbedingungen und ROLLBACK vorbereitet. Keine Ausführung im aktuellen Paket. A01/A06/A07 individuelle Altwerte bleiben unverändert. Normale Mitglieder behalten Objektscope, keine pauschalen globalen Rechte. Die aktuell wirksamen globalen Rechte wurden im synthetischen Replay ermittelt. Matrix enthält keine echten Namen/IDs.

## Neue lokale Komponentenprobe

`AP09_Abschlussprobe.ps1` liest ausschließlich die ProduktivDB und produktiv bereitgestellte Komponenten; Google OAuth-Token-Erneuerung betrifft nur die vorhandene lokale Anmeldung, keine Drive-Dateien. Kein DB-Push, kein Deployment, keine Remote-SQL-Mutation, keine Storage-Uploads. Das Skript verwendet Git, Supabase CLI 2.121.0, kontrollierte Zielverknüpfung, geschützte lokale Ablage und DPAPI. Edge-Quellen werden vom tatsächlichen VDB-Deployment heruntergeladen, mit den 26 Originalhashes abgeglichen, ggf. belegte CRLF-Bytes rekonstruiert und lokal verschlüsselt. Fehlende `deno.json` nur aus fixiertem Git und nur bei exakter Prüfsumme. CLI-Inventar muss alle 13 Versionen bestätigen; Laufzeitkonfiguration/Rollback gesondert absichern. Drive-Originale werden nur mit bereits vorhandener lokaler OAuth-Anmeldung gelesen; bekannte `_secrets`-Pfade und lokale Prozessumgebung, keine Ausgabe von Secrets. Google-Größe, Provider-Prüfsumme, DB-MIME/-Größe soweit vorhanden, Versionsstabilität vor/nach Download und lokale SHA256/DPAPI prüfen. Keine Drive-Dateien oder privaten IDs im Chatbericht. Auth-Dashboard-Konfiguration nur per GET bei lokal verfügbarer bestehender Management-Anmeldung; Werte nur im lokalen verschlüsselten Backup, tatsächliche Secret-Wiederherstellung nicht bewiesen. Web `release-info.json` direkt lesen, keine Build-/Release-Aktion. BitLocker-Abfrage ist reine Vorprüfung; kein automatischer Restore echter Daten in Docker.

## Spätere Ausführungsphasen (Kandidat, keine Freigabe)

1. Vorprüfung auf festem Commit, exakte 255-Versionen-Liste direkt per SQL und Dry-Run 62, alle 317 Git-Migrationen und 18 Asset-Hashes. Keine Änderungen am Repo. Revalidierung bei jeglicher Abweichung.
2. Wirksames Wartungsfenster einschließlich alter App-Clients, Jobs, direkter API-Schreibzugriffe und laufender Vorgänge, nicht nur Web-Banner; Auth-/Konfiguration und Sperrmechanismus vorab nachweisen. Schreibruhe dokumentieren.
3. Frische konsistente vollständige Sicherung: 9 SQL-Dumps (zusätzlich kombinierter schemaübergreifender Restore-Dump, falls nötig), 32 Storage-Bytes, 225 Drive-Originale und private Referenzindexe, Edge-Quellen+Konfiguration, Auth/Storage/PostgREST-Konfiguration, lokale sichere Ablage. Unabhängige Integritäts-/Entschlüsselungsprüfung. Kein Secret-Rotation, keine Demo-Werte. Wiederherstellung nur mit eigenem sicheren Ziel und nachgewiesenen Schutzvorkehrungen; niemals automatisch zurück in VDB.
4. Explizite letzte Ausführungsfreigabe, Zielref erneut prüfen, Wartungszustand erneut bestätigen. 18 neue Vorlagenobjekte vor SQL, vorhandene ausschließlich per GET/SHA256 prüfen, bei Abweichung stoppen; kein Upsert/Blindüberschreiben in VDB. 62 geprüfte Migrationen mittels `npx --yes supabase@2.121.0 db push --linked` erst nach Freigabe. Bei Fehler sofort stoppen, tatsächlich angewendeten History-Präfix feststellen, keine History-Reparatur. Bei Wiederanlauf verbleibenden Präfix und Teilzustand gegen unabhängigen Plan prüfen, keine automatische Freigabe.
5. Kontrollierte, auditierte A09-Hauptrollenkorrektur nach Identitätsbindung und Genehmigung; keine automatische Altmasken-Übersetzung. 5 historische Katalogversionen inaktiv ergänzen (Entwurfsentscheidung, keine Demo-IDs/created_by), nur verifizierte Objektpfade; keine bestehenden Vorlagen ändern außer vorgesehenem v5→v6-Aktivierungswechsel. 27 Katalogzeilen, 50 Objekte als geplante Parität; zwei alte Entwürfe ohne Dateien unverändert. Die zwei nicht katalogisierten Demo-Objekte nicht kopieren. Entwurfs-SQL mit ROLLBACK, nicht im Probe-Skript eingebunden. Individuelle Rechte bleiben bis Vorstandsdokument ausgesetzt.
6. 12 Edge Functions einzeln aus fixiertem Git mit exakt geprüfter verify_jwt/Import-Konfiguration bereitstellen; identische Membership-Completion-Funktion nicht unnötig neu deployen. Keine Edge-Secrets kopieren oder ändern. `clever-task` nicht übernehmen. Quellen und Funktionsliste danach erneut unabhängig vergleichen; E-Mail-/Drive-Produktivkonfiguration erhalten. Keine ungefragten Mailversendungen.
7. Unabhängige Daten-, Identitäts-, Fachrechte-, RLS/ACL-, Vorlagen- und Edge-Nachkontrolle, tatsächliche Web-/MAUI-Kompatibilität. Erst danach ausdrückliche Freigabe zur Wiederöffnung. Bei Fehler Wartungsfenster offen halten und Wiederherstellung oder gezielten Forward-Fix fachlich entscheiden; keine automatische Rücksicherung/Veröffentlichung.

## Grenzen und Entscheidungen

- Synthetisches Replay beweist die SQL-Migrationskette, nicht die tatsächliche Datenwiederherstellung und nicht die vollständige produktive Schema-/Datenparität. Die bekannte VDB-Dokument-Owner-Constraint ist strenger als Demo und der zusätzliche Drive-ID-Index ist nützlich; nicht kosmetisch ändern. Der zusätzliche VDB-Ablesungs-FK auf Mitglied-ID muss bei Nachkontrolle berücksichtigt werden; keine unbegründete Entfernung.
- Wiederherstellung: gesondertes, abgesichertes PostgreSQL/Supabase-Ziel (kein Demo-/Produktivziel), alle erforderlichen Extensions, schemaübergreifende Abhängigkeiten, Plattformrollen, Auth-/Storage-Anpassungen, Migrationshistorie, Storage-Bytes und Drive-Originale separat berücksichtigen. Keine automatische Rücksicherung in die VDB; Restore erst nach nachweisbarer Verschlüsselung des Docker-/WSL-Datenträgers einschließlich Swap bzw. einer separaten geschützten Umgebung. DPAPI allein an PC und Benutzer gebunden, nicht Disaster-Recovery für Rechnerverlust; EFS-Key-/Recovery- und unabhängige verschlüsselte Kopie der Sicherungen separat sichern.
- Keine PowerShell-Laufzeit im Erstellungscontainer; Parser auf PC im Startblock vor Ausführung. ZIP/Hash-/Pfad-/Git-Formatprüfung erfolgt vor Auslieferung. Kein neuer Git-Commit, kein Produktiv-/Demo-Schreibzugriff, kein WPF, kein AWR.
- Dieses Paket enthält die zusätzliche lesende Komponentenprobe und SQL-/Phasenentwürfe, noch keinen final freigegebenen 1-Klick-Migrationsrunner. Auth-Konfiguration, vollständige Edge-/Drive-Sicherung, sichere Restore-Probe, wirksames Wartungsfenster, Postcutover-SQL-Laufzeitprüfung und finaler Runner offen. Kein Start des Chats 31 vor Abschluss von AP09.

## Fortschreibung nach Abschlussprobe

13 Edge Functions und 26 Quelldateien erfolgreich bytegenau gesichert. 225 Drive-Referenzen bestätigt, Originaldateien und Auth-Konfiguration mangels lokaler Anmeldung nicht gesichert. Demo-Web 0.8.2.20, Produktiv-Web 0.8.2. Kein Nachweis des Docker-Datenträgerschutzes. Neuer gesperrter Runner-Kandidat erstellt; siehe AP09_README.md. Keine produktive Ausführung.

## V4 – 02.12.2026

Fortschritt geschätzt 89 %. V3: Altbestand einschließlich Foto-Schutz erfolgreich, Storage-Fixture 42501, keine Abschluss-SQL-Ausführung. V4 ersetzt Storage-Fixture-DDL durch lokale API; Nachweis in AP09_README_V4.md. Keine Remote-Änderung.
