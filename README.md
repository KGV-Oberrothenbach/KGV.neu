# KGV – aktive Entwicklungsbasis

Dieses Repository ist die aktuelle Arbeitsbasis für den Wiederaufbau und die Weiterentwicklung der KGV-Software.

## Schnellüberblick

### Aktive Projekte
- `KGV.Core` – gemeinsame Modelle, Interfaces, Sicherheits-/Rechtebasis
- `KGV.Infrastructure` – Supabase-, Auth- und Infrastruktur-Anbindung
- `KGV.Maui` – mobile App auf .NET MAUI
- `KGV.Web` – Browser-Anwendung
- `KGV.Tests` – reguläres Testprojekt für Core-, Infrastructure- und Workflowtests

### Archiv- und Referenzbereiche
- `_Archiv` – gebündelter Archivbereich für nicht mehr aktive Root-Bereiche
  - `_Archiv/_Recovery` – rekonstruierte Referenzlisten, PDB-Spuren und Recovery-Metadaten; nicht produktiv
  - `_Archiv/_RecoveredArtifacts` – wiedergefundene Build-/App-Artefakte als Referenz; nicht produktiv
  - `_Archiv/KGV.Tests` – archivierte ältere Testkopie; nicht Teil der aktiven Lösung/CI
- `README_RETTUNG.md` – Herkunft und Recovery-Kontext des Bestands; nicht der primäre Einstieg für die Entwicklung

## Empfohlener Einstieg
1. `KGV.slnx` in Visual Studio öffnen.
2. Zuerst die Root-Dokumente lesen:
   - `README.md`
   - `ARCHITECTURE.md`
   - `Documentation/DEVELOPMENT.md`
   - `DEV_LOG.md`
3. Danach lokal mindestens diese Builds prüfen:
   - `dotnet build KGV.Maui/KGV.Maui.csproj -c Debug`

## Aktueller Stand
- MAUI und Web sind die aktiven Benutzeroberflächen.
- `KGV.Core` und `KGV.Infrastructure` bilden die gemeinsame .NET- und Supabase-Basis der MAUI-Anwendung.
- Archiv- und Recovery-Material bleibt bewusst im Repository, ist aber nur Referenz für Wiederaufbau und Abgleich.
- Nicht alle ursprünglich vorhandenen Funktionen sind bereits belastbar rekonstruiert; offene Stellen werden im `DEV_LOG.md` dokumentiert.

## Wichtige Hinweise
- Im Auth-/Supabase-Kontext wird mit `sb_publishable` bzw. Publishable Key gearbeitet; alte `anon key`-Annahmen sollen nicht wieder eingeführt werden.
- Demo-/Play-Store-Testdaten dürfen fachliche Auswertungen nicht verfälschen.
- MAUI und Web sollen fachlich konsistent auf derselben Vereinslogik und demselben Supabase-Backend aufbauen.

## Merge-Gate für Supabase-Migrationen

Vor jedem Merge nach `main` müssen alle vorhandenen und neu hinzugekommenen Supabase-Migrationen geprüft werden: SQL-Syntax, Klammerung, Reihenfolge und Abhängigkeiten, Wiederholbarkeit/Idempotenz, sowie unbeabsichtigte Datenänderungen bei erneutem Ausführen. `CREATE POLICY` benötigt ein geeignetes vorheriges `DROP POLICY IF EXISTS`, Trigger ein `DROP TRIGGER IF EXISTS`, Constraints eine Existenzprüfung bzw. vorheriges Entfernen; Tabellen und Spalten verwenden, wo sinnvoll, `IF NOT EXISTS`, Funktionen und Views möglichst `CREATE OR REPLACE`.

Der reale lokale und Remote-Migrationsstand ist Teil dieses Gates. Ist ein Supabase-Projekt verknüpft, müssen mindestens diese Befehle erfolgreich geprüft werden:

```powershell
npx supabase migration list --linked
npx supabase db push --linked --dry-run
```

Ein Merge nach `main` ist nur zulässig, wenn keine unerwarteten Migrationen auftauchen, neue Migrationen syntaktisch plausibel sind, keine bekannte nicht-idempotente Migration unkontrolliert erneut laufen würde und der Dry-Run erfolgreich ist. Ein echtes `npx supabase db push --linked` gehört ausdrücklich nicht zum automatischen Merge-Check; produktive Migrationen werden bewusst und separat ausgeführt.

## Dokumente
- `ARCHITECTURE.md` – reale Projektarchitektur und Rollen der Projekte
- `DECISIONS.md` – aktuelle technische Leitentscheidungen
- `Documentation/DEVELOPMENT.md` – pragmatischer Build-/Entwicklungsleitfaden
- `DEV_LOG.md` – laufendes Entwicklungslog
- `Documentation/RELEASE_NOTES_HISTORY.md` – historisierte Release-Texte
- `_Archiv/README.md` – Einordnung der archivierten Root-Bereiche

## Android-Testveröffentlichungen

Der lokale AWR-Releaseprozess kann nach erfolgreichem Android-Build einen signierten AAB in den internen Google-Play-Testkanal übertragen. Der Upload benötigt eine ausdrückliche Freigabe, prüft die Versionsnummer und Dateiprüfsumme und berücksichtigt native Debug-Symbole sowie eine vorhandene Mapping-Datei. Ein bereits identischer interner Build wird nicht erneut hochgeladen. Die produktive Veröffentlichung bleibt ein separater manueller Vorgang.

Die Google-Play-Zugangsdaten sind ausschließlich lokal und verschlüsselt zu verwalten; sie gehören weder in Git noch in den gemeinsamen Quellcode-Arbeitsstand. Die Fotoarchivierung bleibt davon getrennt.
