# KGV Software – Verbindliche technische Arbeitsregeln

**Stand:** 08.12.2026
**Geltung:** Alle neuen Chats, Startprompts, Reparaturblöcke, Fachrechte-Arbeitspakete, Prüfungen und Weiterentwicklungen der KGV-Software.

> **Verbindliche Startregel:** Vor Beginn jeder neuen Arbeit diese Datei auf `main` lesen und als technische Arbeitsgrundlage berücksichtigen. Jeder Startprompt muss auf diese Datei verweisen. Bei erkennbarem Änderungs- oder Ergänzungsbedarf den Nutzer ausdrücklich fragen, ob diese Datei erweitert oder angepasst werden soll. Regeländerungen erst nach Zustimmung durchführen.

Diese Datei beschreibt die **Arbeitsweise**, nicht den fachlichen Inhalt einzelner Arbeitspakete. Sie ersetzt weder die Kontrolle des aktuellen Iststands noch konkrete Auftrags- und Freigabeanforderungen.

## 1. Iststand, Zuständigkeiten und Sicherheit

- GitHub-Repository: `KGV-Oberrothenbach/KGV.neu`. Zu Beginn tatsächlichen Branch, HEAD-Commit, Arbeitsbaumzustand und einschlägige Dateien prüfen; frühere Chatangaben nicht ungeprüft übernehmen.
- Änderungen grundsätzlich nur im benannten Arbeitsbranch. **Direkte Änderungen an `main` nur nach ausdrücklicher Nutzeranweisung**; niemals eigenmächtig mergen oder veröffentlichen.
- DemoDB: `ymxhszxfutjnljiuciyj`. ProduktivDB/VDB: `itjcabiibuodkxayhvjq`.
- Vor Datenbankarbeiten Zielumgebung und Migrationsstand kontrollieren. **Keine produktiven Datenbankänderungen ohne ausdrückliche Freigabe.**
- Bestehende Benutzeränderungen, lokale Dateien und Git-Stände schützen. Kein ungefragtes `git reset`, `clean`, Überschreiben oder Löschen.
- WPF ist aus den laufenden Modernisierungsarbeiten ausgeschlossen, sofern nicht ausdrücklich anders beauftragt.

### Verbindliche Datenbankumgebung

- **Die DemoDB ist die verbindliche Entwicklungs-, Reparatur-, Test- und Abnahmeumgebung für sämtliche fachlichen Datenbankarbeiten.**
- Keine Verwendung einer lokalen SupabaseDB als fachliche Referenz oder als Ersatz für die DemoDB.
- Lokale Supabase-Stacks ausschließlich für ausdrücklich beauftragte, isolierte CI- und Migrations-Replay-Prüfungen verwenden.
- Auf dem PC ausgeführte HTTP-E2E-Testskripte müssen für die fachliche Abnahme die tatsächlich bereitgestellte Demo-Umgebung ansprechen.
- Schemaabweichungen eines lokalen CI-Frischaufbaus sind kein eigenständiger Auftrag zur Änderung der DemoDB. Korrekturen nur bei nachgewiesenem fachlichem oder sicherheitstechnischem Bedarf.
- Keine Wiederholung bereits abgeschlossener Reparaturblöcke ohne konkrete Regression oder fehlenden Prüfnachweis.
- Die ProduktivDB bleibt ohne ausdrückliche Freigabe unverändert.

## 2. Supabase zwingend über NPX

**Nie stillschweigend die globale Supabase-CLI benutzen.** Standardaufruf:

```powershell
npx --yes supabase@2.121.0 <befehl>
```

- Für sämtliche Supabase-CLI-Aufrufe **NPX mit der expliziten Version `supabase@2.121.0`** verwenden, bis eine Änderung ausdrücklich beschlossen und geprüft ist.
- Vorhandene Supabase-Anmeldung wiederverwenden. Nicht bei jedem neuen Chat nach einem zusätzlichen Supabase Personal Access Token fragen.
- Kein automatisches CLI-Upgrade auf v3 oder andere Versionen.
- Für Datenbankarbeiten vorzugsweise einen getrennten temporären Supabase-Arbeitsordner verwenden, ohne die bestehende Repository-Verknüpfung zu verändern.
- Vor Remote-Operationen `supabase/.temp/project-ref` beziehungsweise die tatsächliche Projektverknüpfung kontrollieren und mit der vorgesehenen DemoDB/VDB abgleichen.
- SQL-Migrationen und Commits in sinnvollen, getesteten Blöcken bündeln, nicht jede kleine Änderung einzeln pushen.
- Externe Exitcodes kontrollieren; nach fehlgeschlagenem NPX-/Supabase-Aufruf abbrechen.

## 3. PowerShell-Skripte: reproduzierbar und fehlersicher

- Standardmäßig PowerShell 7 verwenden. Für ein Arbeitspaket möglichst **ein vollständiges, geprüftes `.ps1`-Skript und einen Startbefehl** liefern, nicht lange fehleranfällige Copy-and-paste-Folgen.
- **ZIP-Lieferungen immer mit automatischem Entpacken und Ausführen:** Der an den Nutzer gegebene **einzige Startbefehl** muss das heruntergeladene ZIP selbst finden, in einen temporären Ordner entpacken, die enthaltenen Dateien prüfen und das eigentliche Skript starten. **Niemals voraussetzen, dass der Nutzer zuvor manuell entpackt oder einen festen Entpackordner angelegt hat.**
- **Keinen ungeprüften Download- oder Entpackpfad behaupten.** Vor dem Ausführen per `Test-Path` kontrollieren; mögliche Browser-Dateisuffixe wie `(1)` berücksichtigen. Wenn die Datei fehlt, eine konkrete Fehlermeldung ausgeben statt mit einem nicht existierenden Skriptpfad fortzufahren.
- Paket und Startbefehl als Einheit prüfen: ZIP-Inhalt und Dateienamen müssen zum Startcode passen. Für zukünftige Pakete möglichst eine selbstentpackende PowerShell-Einstiegsroutine anbieten, die einen einzigen Copy-and-paste-Aufruf ermöglicht.
- `$ErrorActionPreference = 'Stop'` und `Set-StrictMode -Version Latest` setzen.
- **PowerShell-Ausführungsrichtlinie vor dem Start berücksichtigen:** Heruntergeladene, nicht digital signierte `.ps1`-Dateien können durch `RemoteSigned`/`AllSigned` oder die Herkunftsmarkierung (Mark-of-the-Web) blockiert werden. Deshalb muss der **gelieferte Startbefehl auch unter üblichen Windows-Standardrichtlinien ausführbar sein**. Für zuvor geprüfte, vertrauenswürdige Einmalskripte einen **separaten** PowerShell-7-Prozess mit `pwsh -NoProfile -ExecutionPolicy Bypass -File <geprüfter Pfad>` verwenden, falls nötig. Der Bypass gilt **nur für diesen Prozess**; die dauerhafte System-/Benutzerrichtlinie nicht verändern.
- Falls die Richtlinie durch `MachinePolicy` oder `UserPolicy` zentral erzwungen wird, **nicht versuchen, sie zu umgehen**; stattdessen mit konkreter Fehlermeldung abbrechen und einen zulässigen Ausführungsweg abstimmen. `Unblock-File` nur für zuvor verifizierte einzelne Downloads verwenden und nur, wenn dies die lokale Richtlinie erlaubt. Keine pauschale globale Freigabe, kein dauerhaftes `Set-ExecutionPolicy Unrestricted` oder `Bypass`.
- **Dateien vor Auslieferung auf Git-Formatierungsfehler prüfen:** Generierte Dateien müssen vor der Übergabe einen erfolgreichen `git diff --check` beziehungsweise nach dem Staging `git diff --cached --check` bestehen. Insbesondere keine nachgestellten Leerzeichen oder Tabs. Fehler bereits vor Erstellung des Downloadpakets beheben.
- **Vor Übergabe den Parser des gesamten Skripts prüfen.**
- Variablen vor Doppelpunkt korrekt begrenzen: `${File}:` statt `$File:`.
- Pfade, benötigte Programme/Dateien, Branch, erwarteten Commit, Repository- und Ziel-DB-Zustand vor Mutationen prüfen.
- Bei `git`, `npx`, `node`, `dotnet` und anderen externen Prozessen `$LASTEXITCODE` kontrollieren. Fehler verhindern Folgeaktionen.
- Quelltext nur gezielt ersetzen: erwartete Fundstellenzahl prüfen; bei Abweichungen abbrechen statt blind ersetzen.
- Neue Skript- und Quelltextdateien möglichst UTF-8 ohne BOM speichern; existierende Dateiformate respektieren.
- Skripte in Vorprüfung, Vorbereitung, Tests, Änderung, Nachkontrolle und Bericht/Bereinigung gliedern.
- Wiederholte Ausführung darf keine unkontrollierten Duplikate, Überschreibungen oder Löschungen verursachen.
- Maschinenlesbare Ergebnisse (vorzugsweise JSON) mit überprüfbaren Zuständen, Ergebnissen, Fehlern und offenen Punkten erzeugen; keine Geheimnisse protokollieren.

### Automatische Ergebnisübergabe und Abschlussbenachrichtigung

- **Dateien direkt in die Zwischenablage:** Wenn Dateien im Chat benötigt werden, muss der äußere PowerShell-Startblock die tatsächlichen, auf Geheimnisse geprüften Ergebnisdateien des aktuellen Laufs dauerhaft als Windows-Dateiliste in die Zwischenablage kopieren. Der Nutzer soll ausschließlich Strg+V im Chat drücken müssen.
- Hierzu einen STA-Prozess mit System.Windows.Forms.DataObject.SetFileDropList und Clipboard.SetDataObject(data, true, 10, 200) verwenden. Nach Prozessende in einem separaten STA-Prozess mit Clipboard.GetFileDropList() kontrollieren, dass die erwarteten Dateien weiterhin vollständig vorhanden sind.
- Kein Explorer-Fenster, kein Dateipfad als Text und keine veralteten Ergebnisdateien als Ersatz verwenden.
- **Textprotokolle automatisch kopieren:** Wenn ein Textprotokoll benötigt wird, das aktuelle, auf Geheimnisse geprüfte Ergebnis- und Fehlerprotokoll im finally des äußeren Startblocks mit Set-Clipboard kopieren. Dies gilt auch bei Fehlern. Erfolgreich kopierte Dateien niemals anschließend mit Text überschreiben.
- **Akustische Abschlussbenachrichtigung:** Jeder äußere PowerShell-Startblock muss im finally genau einmal die WAV-Datei C:\Users\Andreas\Music\phantom_oper_benachrichtigung.wav mittels System.Media.SoundPlayer.PlaySync() synchron abspielen und den Player anschließend freigeben. Falls das fehlschlägt, ersatzweise [Console]::Beep(1000, 500) versuchen.
- Fehler der Zwischenablage oder Benachrichtigung dürfen den ursprünglichen Ausführungsstatus nicht verdecken.

## 4. Lokale Testkonten und Geheimnisse

Die zwei Demo-Testpasswörter liegen lokal mit Windows-DPAPI verschlüsselt vor. Standardpfade:

```text
%LOCALAPPDATA%\KGV\TestSecrets\admin.secret
%LOCALAPPDATA%\KGV\TestSecrets\mitglied.secret
```

- Für auf dem PC ausgeführte HTTP-E2E-Tests gegen die Demo-Umgebung diese Dateien beim Ausführen der PowerShell-Skripte unter **demselben Windows-Benutzerkonto auf demselben PC** einlesen und mittels `ConvertTo-SecureString` entschlüsseln. **Nicht erneut im Chat nach den Testpasswörtern fragen.**
- Für den HTTP-Login benötigter Klartext nur kurzzeitig im lokalen Arbeitsspeicher; erhaltene JWTs ebenfalls kurzlebig behandeln.
- ChatGPT selbst kann die lokalen verschlüsselten Dateien nicht direkt auslesen. Entschlüsselung erfolgt beim lokalen Skriptlauf.
- Passwörter, JWTs, Service-Role-Keys, Access-Tokens und vollständige Auth-Antworten niemals im Chat, Git, Testbericht, Debug-Log oder Commit ausgeben.
- Fehlermeldungen vor Ausgabe auf mögliche Geheimnisse prüfen; keine Auth-Header protokollieren.
- Reguläre Anwendungstests mit Publishable-/Anon-Key und echten Benutzer-JWTs, **nicht** mit Service-Role-Key als Ersatz für Fachberechtigungen.
- DPAPI-Dateien nicht in Git oder Cloud-Synchronisierung aufnehmen. Diese Schutzmethode ist an Windows-Konto und PC gebunden und schützt nicht vor Schadsoftware im selben Benutzerkontext.

## 5. Teststufen konsequent unterscheiden

1. **Statische/Contract-Prüfung:** Quellcode, erwartete Aufrufe, Schnittstellen – kein Laufzeitnachweis.
2. **SQL-/RLS-/RPC-Prüfung:** Datenbankrechte und Rollenwirkung; nach Möglichkeit transaktional mit `BEGIN`/`ROLLBACK`.
3. **Unauthentifizierter HTTP-Smoke:** fehlendes oder ungültiges JWT wird korrekt abgelehnt, beispielsweise HTTP 401. **Allein kein E2E-Nachweis.**
4. **Authentifizierter negativer HTTP-Test:** echte Demo-Benutzer ohne Fachrecht, mit fremdem Objekt oder unzulässigem Zustand werden korrekt abgelehnt.
5. **Authentifizierter positiver HTTP-Test:** berechtigter Demo-Benutzer führt die **echte erfolgreiche Fachoperation** am bereitgestellten Endpunkt durch.
6. **Unabhängige Persistenzprüfung:** DB-/Storage-Zustand, Objektbezug, Revision und Metadaten prüfen; bei Dateien nach Möglichkeit Download samt SHA-256-Abgleich. Fehlerfälle, Retry und Idempotenz berücksichtigen.
7. **Echter UI-E2E-Test:** soweit für das Arbeitspaket erforderlich den Ablauf in Web/MAUI mit realer Benutzerinteraktion testen.

**Wichtig:** Ein 401-/403-Smoke, bestandener Contract-Test, Build oder Deployment ist **kein Ersatz** für einen erfolgreichen authentifizierten HTTP-E2E-Test. Unerwartete 5xx, Timeouts und ungewollte 403 im positiven Test sind Fehler.

### PL/pgSQL-RPCs: Rückgabe, Retries und Fehlercodes

- **`RETURN QUERY` beendet eine PL/pgSQL-Funktion nicht.** Bei erwarteter sofortiger Beendigung nach Rückgabe von Ergebniszeilen ausdrücklich ein anschließendes `RETURN;` verwenden; alle nachfolgenden Kontrollpfade und insbesondere den erneuten Aufruf eines bereits abgeschlossenen Vorgangs prüfen. `RETURN QUERY` ohne `RETURN` ist nur zulässig, wenn die weitere Ausführung fachlich beabsichtigt ist.
- **SQLSTATE `40001` ausschließlich für tatsächliche, vorübergehende Serialisierungs-/Konkurrenzkonflikte verwenden.** Dauerhaft ungültige Fachzustände, fehlende Vorbedingungen oder endgültige Ablehnungen dürfen nicht als `40001` signalisiert werden; hierfür einen passenden nicht-retrybaren Fehlercode nutzen. Sonst können automatische PostgREST-/Client-Retries Fehler vervielfachen oder in HTTP 504 enden.
- **Idempotenz nicht allein über Unit-/Contract-Tests behaupten:** Wiederholungsaufrufe mit derselben Revision/demselben Vorgang auch unmittelbar nach erfolgreichem Teilschritt und vor nachgelagerten Schreibvorgängen authentifiziert per HTTP prüfen. Ergebnis-ID, unveränderte Datenmenge, Datenbankpersistenz und das Fehlen unbeabsichtigter Duplikate separat kontrollieren.

## 6. HTTP-E2E-Testskripte – Mindeststandard

- Gegen die **tatsächlich bereitgestellte Demo-Umgebung** testen, nicht nur gegen lokale Quellen.
- Mindestens zwei reale Demo-Identitäten in getrennten Sessions verwenden. Aktuelle effektive Fachrechte und Objektscope prüfen, nicht veraltete Rollenbits oder historische Berechtigungsannahmen.
- Negative Varianten vor der berechtigten positiven Operation prüfen.
- Für jeden Aufruf Methode, Ziel, Soll-/Ist-Status und fachlich relevanten Response-Inhalt bewerten.
- Schreiboperationen zusätzlich **unabhängig** in der Datenbank nachprüfen; Erfolg nie nur am HTTP-Status festmachen.
- Bei Datei-, Signatur- und Dokumentoperationen Storage-Metadaten, authentifizierten Download, Dateityp und gegebenenfalls SHA-256-Bytevergleich prüfen.
- Ausschließlich synthetische, eindeutig gekennzeichnete Testobjekte verwenden. Vorher Zustand/IDs erfassen. **Sinnvolle, wiederverwendbare Demo-Testdaten grundsätzlich dauerhaft behalten**, damit die DemoDB realistische, zusammenhängende Bestände und Abläufe abbildet (z. B. Mitglieder, Parzellen, Belegungen, Verträge, Protokolle und Dokumente). Bestehende Testdaten nach Möglichkeit wiederverwenden; Wiederholungen idempotent gestalten und Testkennungen/Objektbezüge dokumentieren.
- **Kein pauschales Löschen von Demo-Testdaten in `finally`.** Nur flüchtige Hilfsdaten, versehentlich erzeugte Duplikate, ungültige oder sicherheitskritische Zwischenzustände gezielt bereinigen. Temporär entzogene oder gewährte Fachrechte und Änderungen an bestehenden Testobjekten bei Bedarf zuverlässig wiederherstellen; das Ergebnis unabhängig kontrollieren. Keine echten Vereinsdaten löschen oder überschreiben.
- Tests mit notwendiger Bestandsänderung vorab absichern. Bei bewusst dauerhaft angelegten Demo-Testdaten statt eines Rollbacks den fachlich korrekten Persistenzzustand unabhängig nachweisen; bei temporären Änderungen die Wiederherstellung nachweisen.
- Keine Passwörter/JWTs in JSON-Berichten. Testname, Erwartung, Istwert, Status, Testobjekt-IDs und den **Aufbewahrungs- beziehungsweise Bereinigungsstatus** erfassen.
- Teilprüfungen ausdrücklich als **teilweise geprüft** kennzeichnen, wenn positiver Schreibaufruf, Speicherung oder nachgelagerter UI-Schritt fehlen.

## 7. Arbeitsabschluss, Git und Deployment

- Zusammenhängende Änderungen zunächst durch Quellcode- und CI-Prüfungen sowie fachliche Prüfungen auf der DemoDB absichern und anschließend als nachvollziehbares Paket committen und pushen.
- Build-, Test- und CI-Ergebnisse dem **tatsächlich geprüften Commit** zuordnen.
- Nach Architekturwechseln Tests an den neuen Sollzustand anpassen, nicht die Anwendung an veraltete Testannahmen.
- Abhängig vom Umfang Web, MAUI, Core, Infrastructure, Supabase und gemeinsame Dienste prüfen.
- Anwendungscode nach erfolgreich überprüftem Test- und Commitstand bei Bedarf mittels AWR als **`Test / Zwischenstand`** bereitstellen. **Kein Produktionsrelease ohne Freigabe.**
- Abschlussprotokoll mit Branch/SHA, geänderten Dateien, Migrationen, DB-/Deploymentstand, tatsächlich ausgeführten Teststufen, HTTP-E2E-Nachweisen, Bereinigung und offenen Punkten.
- **Nur nachgewiesene Ergebnisse als erfolgreich melden.** Nicht ausgeführte Prüfungen und verbleibende Risiken benennen.


### Verbindliche GitHub-Kontotrennung und PAT-Authentifizierung

- KGV verwendet ausschliesslich das GitHub-Konto `KGV-Oberrothenbach`; DGS verwendet ausschliesslich `braendy97`.
- Getrennte lokale GitHub-CLI-Profile unter `%LOCALAPPDATA%\KGV\GitHubCLI` und `%LOCALAPPDATA%\DGS\GitHubCLI`. Niemals Token, Konten oder Konfigurationen vermischen.
- KGV verwendet ein Fine-grained Personal Access Token fuer die eigenen Repositories, Contents Read and write sowie Metadata Read-only. Weitere Rechte nur nach gesonderter Freigabe.
- Das KGV-Token wird ausschliesslich lokal mittels Windows-DPAPI in `%LOCALAPPDATA%\KGV\GitHubCLI\KGV-Token.dpapi` gespeichert. Keine Token in Git, Chat, Protokollen, URLs oder dauerhaft gesetzten Umgebungsvariablen.
- Vor Git-Arbeiten den zentralen Sicherheitskontext `%LOCALAPPDATA%\KGV\GitHubCLI\KgvGitAccess.ps1` laden und `Invoke-KgvGitContext` mit dem erwarteten Branch und vollstaendigen Ausgangscommit verwenden.
- Konto, Repository, Fetch- und Push-Remote, lokale und effektive Commit-Identitaet, Branch, HEAD, Arbeitsbaum und Sicherheitskonfiguration vor Mutationen pruefen.
- Der Credential-Helper `KgvGitCredential.ps1` verwendet automatisch das DPAPI-Token und ist auf das freigegebene KGV-Repository begrenzt.
- Git-Diagnosevariablen vor Authentifizierung deaktivieren. Unbekannte Git-Umgebungsvariablen nicht ungeprueft uebernehmen. Urspruengliche Prozessumgebung nach der Arbeit wiederherstellen.
- Keine globalen Git-Einstellungen aendern, vorhandene Hook- oder Signaturvorgaben nicht umgehen, TLS-Pruefung nicht deaktivieren.
- Jeder erfolgreiche Entwicklungsblock mit Dateiaenderungen endet nach den erforderlichen Tests mit Commit, Push und unabhaengigem GitHub-API-Abgleich des Commit-SHA. Hierfuer `Complete-KgvDevelopmentBlock` verwenden.
- Fehlgeschlagene Tests, offene Bereinigungen oder ungeklaerte Dateiaenderungen verhindern den erfolgreichen Arbeitsabschluss. Reine Diagnose- und Lesebloecke benoetigen keinen kuenstlichen Commit.
- AWR und CPT verwenden `tools/Git/Invoke-KgvGitWorkflow.ps1`. CPT pusht ausschliesslich den geprueften aktuellen Arbeitsbranch und niemals pauschal main.
- Die bisherigen Freigabegrenzen fuer main, Produktionsreleases und Produktivdatenbank bleiben uneingeschraenkt bestehen.

## 8. Pflicht für neue Chats und Startprompts

1. **Vor jeder Arbeit die aktuelle Datei auf `main` lesen:** `Documentation/KGV_TECHNISCHE_ARBEITSREGELN.md`.
2. Diese Regeln sind die **verbindliche Grundlage jedes neuen Startprompts**. Parallel den tatsächlichen Arbeitsbranch und Iststand überprüfen.
3. Technische Entscheidungen eigenständig und reproduzierbar umsetzen; bereits geklärte Fragen nicht wiederholen.
4. **Bei erkanntem Ergänzungs- oder Änderungsbedarf ausdrücklich fragen, ob die Regeldatei erweitert oder angepasst werden soll.** Keine Regeländerung ohne Zustimmung.
5. Freigaben für Produktivänderungen, Releases oder fachliche Entscheidungen bleiben notwendig.
