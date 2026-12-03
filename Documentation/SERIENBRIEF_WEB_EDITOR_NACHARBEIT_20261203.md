# Serienbrief Web – Editor, Vorlagen und gemeinsame Texteingabe

Basis: main `e4a4bed2e5383df1475fa769fa3758b8fe1326c0`. Direkte main-Reparatur nach Nutzerentscheidung. Kein Produktionsrelease, kein produktiver DB-Schreibzugriff.

## Umsetzungskandidat

- Gemeinsamer `RichTextEditor` mit sichtbarer Eingabefläche, Formatierung, Cursorverwaltung, Rückgängig/Wiederholen, vergrößerbarem Textbereich; Bekanntmachungen zusätzlich Link, Tabelle, Überschrift und HTML-Quelltext. HTML wird vor visueller Darstellung und bei Änderungen mit bestehendem DOMPurify-Verfahren bereinigt; Einfügen aus Zwischenablage erfolgt bewusst als Klartext. Keine neuen npm-Pakete.
- Serienbrief: briefähnlicher Aufbau, Feldkatalog seitlich, Vorlagenwahl und -speicherung über bestehende Tabellen/RPC, Deaktivierung statt physischer Löschung, getrennte temporäre Laufwerte, aufgelöste Vorschau und Vorbereitung aller Schreiben. Vorlagenmanagement nur mit `vorlage.verwalten`. Formularansicht ist keine maßstabgetreue PDF-Ausgabe.
- Bekanntmachungen: gleicher Texteditor; Sichtbarkeit, Sortierung, Aktivierung und bestehender Save-/Lock-Ablauf bleiben erhalten. Standard-Hinweistext, Datenschutztext und Wartungsvertragsbeschreibung verwenden den gemeinsamen Klartexteditor ohne HTML-Konvertierung. Kleine Bemerkungs- und Begründungsfelder bleiben unverändert. Vertrags-Mailtext-Snapshots sind kein frei bearbeitbarer Editor.

## SQL-/RLS-Prüfung

Migration `20261203074710_serial_template_child_read_scope.sql` auf DemoDB installiert. Zwei neue reine SELECT-Policies für Vorlagendefinitionen bei `serienbrief.erstellen` und sichtbarer Elternvorlage. Bestehende Schreibrechte bleiben unverändert. Demo-SQL-Test mit simulierten authentifizierten Sitzungen: Vorlagenanlage durch berechtigten Manager, unberechtigtes Lesen abgelehnt, reiner Serienbriefnutzer sieht Elternvorlage und beide Kinddefinitionen, direkte Änderungen und Save-RPC ohne Verwaltungsrecht verweigert, Manager aktualisiert Vorlage und Freifeld, Daten- und Rechte-Fingerprint nach absichtlichem Subtransaktionsrollback identisch. Sequenzen können durch den Test vorgerückt sein. Kein HTTP-E2E-Nachweis.

## Grenzen und Freigabe

Der bestehende Web-Ablauf hatte keine echte PDF-Erzeugung, Archivierung oder Versandübergabe. Der Kandidat stellt dies ausdrücklich dar; diese Schritte sind weiterhin offen. Es werden weder Schreiben erzeugt noch Mails versendet. PDF-Formatierung, exakter Briefbogen, Seitenumbruch, Freifelder direkt im Brief, vollständige atomare Konkurrenzprüfung der Vorlagenänderung und UI-/HTTP-E2E sind nicht abgenommen. Die Vorlagen-RPC hat keinen atomaren expected-revision-Parameter; die Clientprüfung auf Änderungsdatum ist nur ein zusätzlicher Hinweis. Keine Behauptung vollständiger G1–G15-Abnahme. Der Paketlauf führt lokale Vertragstests und Web-Build aus; tatsächliche Resultate sind erst seinem Bericht zu entnehmen. ProduktivDB verbleibt auf 318 Migrationen bis zur gesonderten Freigabe.

Lokal im Vorbereitungskontext: 11 TS-/TSX-Dateien per TypeScript-Transpiler syntaktisch geprüft, 3 isolierte Vertragstests bestanden, Node-Startskript syntaktisch geprüft. Vollständige lokale Repository-Tests und Build noch nicht ausgeführt. GitHub-Schreibzugriff war im vorangegangenen Reparaturlauf mit HTTP 403 gesperrt; Übergabe daher als kontrolliertes lokales Paket.
