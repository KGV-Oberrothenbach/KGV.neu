# Portable Recovery-Kopie KGVREC01

Die Datei `.kgvrec` enthält ein authentifiziert verschlüsseltes ZIP im RAM erzeugt; kein normales ZIP und keine DPAPI-Abhängigkeit bei der Entschlüsselung. Standardkryptografie: AES-256-GCM; 16-Byte-Tag; zufällige 96-Bit-Nonce; 128-Bit-Salt; PBKDF2-HMAC-SHA256, 600.000 Iterationen, 32-Byte-Schlüssel, Passphrase UTF-8. Keine Kompressions-/Verschlüsselungssoftware zusätzlich erforderlich (PowerShell 7 auf Windows, .NET 8 oder neuer). Mindestens 20 Zeichen, besser eine zufällige lange Passphrase aus einem Passwortmanager. Separat aufbewahren. Nicht im Chat oder neben dem Archiv speichern. Kein Token erforderlich.

## Byteformat (alle Offsets 0-basiert)
- 0..7 ASCII `KGVREC01`
- 8..23 Salt
- 24..35 Nonce
- 36..51 GCM-Tag
- ab 52 Ciphertext des ZIP (max. 512 MiB)
- GCM Additional Authenticated Data = Byte 0..35
- Verschlüsseltes ZIP enthält `inventory.json` mit Projektreferenz, Commit, Modus, Lauf-ID, Quellmanifest-Zweck und SHA256 sämtlicher Dateien. 74 Probe-Dateien bzw. 75 frische Dateien plus Inventar.

Die drei mit der Archivdatei auf den externen Datenträger kopierten Leser-/Formatdateien haben denselben Lauf-ID-Präfix. Zur reinen Prüfung auf einem BitLocker-geschützten Windows-PC PowerShell 7 als Administrator öffnen, nach überprüfter Skriptintegrität den Leser mit `-ArchivePath '<Pfad zur .kgvrec-Datei>'` aufrufen. Der Leser benötigt weder Original-PC noch DPAPI. Optional `-ExportZipPath 'C:\private\neue-datei.zip'` erzeugt nach Bestätigung eine neue Klartext-ZIP-Datei. Nur in einem ausschließlich autorisierten Benutzern zugänglichen, verschlüsselten lokalen Ordner, nie in Git oder Cloud; danach geschützt verarbeiten. Keine DB wird automatisch verändert. Alternativ ist das Format mit jeder AES-GCM/PBKDF2-kompatiblen Bibliothek entschlüsselbar.

Die Probe verwendet vorhandene, zu unterschiedlichen Prüfzeitpunkten entstandene Sicherungen und ersetzt keine konsistente Sicherung im Wartungsfenster. Frisch-Modus wird nur im später ausdrücklich freigegebenen Runner verwendet, mit exakt dessen Lauf-ID. Die 314 manuell gesicherten Drive-Originale sind NICHT Teil dieses Archivs. Drive-IDs sind enthalten; externe Kopie der Drive-Originale separat vorhalten, ebenso Secret-Quellen und Zugang zum Supabase-Konto. Keine Secret-Werte erneut exportieren oder rotieren. Die portable Kopie ersetzt nicht die ursprüngliche DPAPI-Sicherung.
