# AP09 – technische Migrationsfreigabe

Status: `AP09_BLOCKIERT`

Stand: 2026-12-02. Arbeitsbranch: `work/ap09-vdb-migration`. Ausgangscommit und geprüfter `main`-Stand: `f2dfae0e3a2872167259f56924e55fadbb770668`. Der ausgelieferte Commit ist der gepushte `HEAD` dieses Branches; sein unveränderlicher Hash steht im Übergabebericht, da ein Commit seinen eigenen Hash nicht enthalten kann.

## Entscheidung

AP09 ist noch nicht technisch migrationsreif. Es wurde keine Produktivmigration, kein Produktivrelease und keine produktive Mutation ausgeführt. Der bestehende V8-Runner bleibt absichtlich doppelt gesperrt (`releaseEnabled=false` und `executionEnabled=false`) und darf nicht durch bloßes Umschalten dieser Werte freigegeben werden.

Der neu gebaute gemeinsame Wartungsablauf schützt REST/RPC einschließlich Service Role und SECURITY DEFINER, direkte nicht autorisierte DB-Sitzungen, neu angelegte Tabellen, Auth, Storage und alle 13 Ziel-Edge-Functions. Seine Abbruch- und Wiederherstellungspfade wurden real gegen die DemoDB erprobt. Der erforderliche integrierte Gesamtnachweis wurde jedoch nicht in einem einzigen vollständig grünen Lauf abgeschlossen: Ein Lauf erreichte die kombinierten Auth-Tests (Login wurde erwartungsgemäß durch die Auth-Tabellentrigger mit HTTP 500 blockiert), anschließend musste der Ablauf kontrolliert wiederhergestellt werden. Der letzte Wiederholungslauf traf unmittelbar nach dem Auth-PATCH auf verzögerte API-Konsistenz. Dafür wurde eine auf zehn reine GET-Verifikationen begrenzte Wartebehandlung ergänzt, aber nicht mehr erneut als vollständiger Lauf abgenommen.

## Übernommene Nachweise

- Migration/Recovery: VDB 255 Migrationen, Demo 317; exaktes Präfix, 62 ausstehende Migrationen, synthetischer Replay, Abschluss-SQL inklusive Rollback/Idempotenz, Real-Restore (127 Tabellen, 1.635 Datensätze, 221 FK-Prüfungen), Storage-SHA256 und portable Recovery V8.
- Bestand/Fachrechte: elf Anwendungskonten, zwölf Auth-Identitäten, geschütztes Administratorkonto, A09 ausschließlich Bauausschuss.
- Chat-31-Bausteine: REST/RPC/Service Role `4c585820ae62950c`, Storage REST/signed `8c899916d9bd0543`, Auth-Trigger `50de8a8a20032ce9`, Token-Hook/Recovery `34d651638eb0ceb5`, S3/TUS `04368290eb4bc219`, Multipart/Signed-TUS `693182920c31e476`, Edge `6d7d974c8de49e42`.

## Neu ausgeführt

- Aktuellen GitHub-`main` und technische Arbeitsregeln gegen den lokalen Ausgangsstand geprüft.
- Supabase CLI ausschließlich als `2.121.0` verwendet; Demo-Historie erneut mit 317/`20261201171512` bestätigt.
- Gemeinsame Demo-Wartung real aktiviert: 13 Edge-Ziele, DB-/Auth-/Storage-Guards sowie kontrollierte 18-Asset-Ausnahme.
- Erfolgreiche integrierte Teilkontrollen: zwei bereits ausgestellte JWTs; JWT-REST, Service-Role-REST und SECURITY-DEFINER-RPC blockiert; Persistenz unverändert; frische direkte DB-Sitzung ohne Lauf-Freigabe blockiert; während Wartung neu angelegte Tabelle automatisch geschützt und Schreibzugriff blockiert.
- Kombinierter Auth-Pfad real geprüft: Login blockiert (HTTP 500 über den bereits isoliert belegten Triggerpfad; der Hook-first-Pfad liefert isoliert HTTP 403).
- Mehrfacher realer Abbruchpfad: Auth-Hook in vorgeschriebener Reihenfolge deaktiviert und URI separat auf JSON `null` gesetzt; Edge-Zielquellen wiederhergestellt; Wartungsschema, Event-Trigger und Guards entfernt; Testtabellen, Funktionen, Policy und Bucket entfernt.
- Abschließender lesender Demo-Endzustand: Historie 317, Wartungsschema/Guards/Testobjekte abwesend, Custom-Access-Token-Hook aus und URI `null`, 14 Edge Functions insgesamt (13 Ziele plus unveränderte `clever-task`).

Maschinenlesbare Laufdetails stehen in `tools/AP09/Nachweis_IntegrierteWartung_Demo.json`; der nach manueller Notfallbereinigung nochmals unabhängig gelesene Endzustand steht in `tools/AP09/Nachweis_IntegrierteWartung_Demo_Wiederherstellung.json`.

## Geänderte beziehungsweise übernommene Dateien

- Unverändertes rekonstruiertes V8-Paket unter `tools/AP09/` einschließlich Runner, Sicherungs-, Replay-, Recovery- und Zielkontrollskripten.
- Neu: `AP09_Wartungssteuerung.ps1`, drei Wartungs-SQL-Dateien und `AP09_DemoIntegrierteWartungsprobe.mjs`.
- Neu: dieses Abschlussprotokoll und die beiden Demo-Nachweise.
- `AP09_Zielkontrolle.sql` enthält die verbindlichen Zielwerte 317 Migrationen, 11/12 Konten, geschützten Admin, Fachrechte, 50 Storage-Objekte und 27/7 Vorlagen; der Komponentenplan enthält 13 Edge-Ziele.

## Verbleibende Blocker und Freigaben

1. Die gehärtete Wartungssteuerung muss nochmals als ein einziger vollständig grüner Demo-Lauf einschließlich Storage/S3/TUS, aller 13 HTTP-503-Prüfungen, kontrollierter Wiederöffnung und Positivkontrollen abgenommen werden.
2. Der neue Wartungscontroller ist noch nicht verbindlich in `AP09_1Klick.ps1` verdrahtet. Der V8-Runner enthält weiterhin die manuelle Wartungsbestätigung und bleibt deshalb absichtlich nicht ausführbar.
3. Drive-Bytes desselben späteren Laufs, frische Produktivsicherungen und eine portable Recovery-Kopie desselben Laufs müssen automatisiert beziehungsweise unabhängig verifiziert werden.
4. Veröffentlichte Web-/MAUI-Versionen, Vereinsregister-Auflösung und Altclient-Sperre müssen vor Wiederöffnung belegt werden. Es wurde nichts veröffentlicht.
5. Für die spätere Produktivausführung sind getrennte ausdrückliche Freigaben für Mutation und Wiederöffnung sowie eine ausreichend berechtigte, lokal DPAPI-geschützte Management-Berechtigung erforderlich. Vorhandene Berechtigungen wurden nicht erweitert.

## Migrationsstände und spätere Befehle

- VDB: 255 Migrationen, letzter Stand `20261121155022`, Fingerprint `1e26e9b8a81757fee907547bf7d8f94f`.
- DemoDB: 317 Migrationen, letzter Stand `20261201171512`, Fingerprint `f89a4fbd4c0f5476cc364d13e4af90e5`.

Aktuell zulässig ist ausschließlich die lesende Kandidatenprüfung:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\tools\AP09\AP09_1Klick.ps1 -Mode Pruefung -ResultPath "$env:LOCALAPPDATA\KGV\AP09\pruefung.json"
```

Der spätere produktive Startbefehl wäre nach Behebung aller fünf Blocker und einer neu geprüften Runner-Auslieferung derselbe Aufruf mit `-Mode Migration`. Mit diesem Commit ist dieser Modus absichtlich technisch gesperrt und darf nicht gestartet werden.
