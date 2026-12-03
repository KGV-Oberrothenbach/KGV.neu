# Granulare Menüberechtigungen – Reparatur 03.12.2026

Basis: `ad89d91a9df69ddfff9f86d352a7889f84f17e1b`, main, Demo 320 Migrationen vor Änderung. WPF und ProduktivDB ausgeschlossen. Technische Arbeitsregeln unverändert.

## Umsetzung

Die RPC `fr209_my_communication_areas` liefert die zulässigen sieben Vorgangsbereiche anhand der wirksamen Fachrechte und der objektbezogenen Vorstandsberechtigung. Web und beide MAUI-Shells verwenden die serverseitige Liste; unbekannte oder doppelte Bereichscodes werden abgewiesen. Ein leeres Menü wird nicht angezeigt. Ablesung, Zählerwechsel, RFID und Freigabe werden getrennt geprüft. Die 55 Fachrechte bleiben unverändert. Fachrechte-Refresh berücksichtigt auch die Bereichsliste; MAUI nutzt den vorhandenen kontrollierten Anmeldewechsel.

Vorstandsübersicht: schmale RPC-Projektion aus der bestehenden View, begrenzt auf die tatsächlich zulässigen Fälle (`darf_mitgliedsaufnahme_lesen`), ohne allgemeine Mitglieder- oder Dokumentrechte zu gewähren. Bestehende Abstimmungs-Snapshots bleiben erhalten. Endgültige Aufnahmeentscheidung erfordert jetzt gültige Sitzung, aktuelle Mitgliedschaft, aktuelle Amtsberechtigung UND `mitgliedschaft.entscheiden`. Claim/Release und die drei Kommunikations-RLS-Policies prüfen zusätzlich die gültige Sitzung. Objektprädikate bleiben unverändert.

## Demo-Nachweis

Migration `20261203150309_granular_communication_navigation.sql`, MD5 der installierten SQL: `67c95d8d0e64eb75c6b143e82e6a4276`. SQL-Laufzeitprüfung in zurückgerollter Testtransaktion: Mitglied ohne Menü/Daten, reines Druckrecht, reines Versandrecht, Leserecht ohne fremde Objekte und Schreibrecht, positiver Claim/Release von synthetischer Fixture 17, ungültige Sitzung, vier berechtigte Vorstandsfälle, fehlendes Entscheidungsrecht bzw. fehlende Amtsberechtigung; alle erfolgreich. Fingerprint vor/nach Rollback identisch. Dies ist kein authentifizierter HTTP-Test.

HTTP-Testskript verwendet Admin und synthetisches Konto C (990000401), bestehende Fixture 17 (ap07_close_claim_test_20261127). Vorbedingungen, positive und negative HTTP-Aufrufe, alte JWTs nach Rechteänderung und unabhängige REST-Persistenzkontrollen; Rechte und Zuweisung werden wiederhergestellt, Audit und Bearbeitungszeit bleiben erhalten. Keine Änderung der Konten 910029 und 910040. HTTP-Ausführung und lokale Builds stehen bei Paketauslieferung noch aus.

## Grenzen und Folgearbeiten

Das reine Druckrecht eröffnet die Druckliste. Der bestehende Druckabschluss per PATCH verlangt serverseitig zusätzlich `vorgang.bearbeiten`; eine eigenständige, sichere Druckabschlussoperation mit positivem HTTP-Nachweis bleibt offen. Ebenso bleiben tatsächliche Versandoperation, vollständige Transport-/Serverzugriffsmatrix und UI-Laufzeittests offen. Kein Anspruch auf vollständige FR2-09-Abnahme. Bei Konto 910040 können echte Amts-/Snapshotrechte weiterhin Vorstandszugang erlauben, auch nach Entfernen individueller Rechte. Keine Amtslöschung vorgenommen. Serienbrief-PDF/Archiv/Ausgabe bleiben Folgearbeiten.

Demo nach Migration: 321, Git main vor lokaler Übernahme: 320. ProduktivDB nicht verändert. Paket stagiert nach exakter Basisprüfung, kein Commit/Push vor erfolgreicher Abnahme.

## Abschlussnachweis 03.12.2026

Die zuvor als ausstehend beschriebenen Builds und HTTP-Tests sind für diesen Paketstand abgeschlossen. Der lokale Benutzerbericht weist folgenden geprüften Stand nach:

- Basis: `ad89d91a9df69ddfff9f86d352a7889f84f17e1b`; getesteter Git-Index-Tree: `5d117d45117b21aebde09b4c558c1413c459eb02`.
- Menü-Vertragstests, Core-Kommunikationstests, Web-Build und MAUI-Debug-Build bestanden; lokaler Buildbericht vom 03.12.2026, 16:26:37 UTC.
- Authentifizierter HTTP-E2E-Test `COMMUNICATION_NAVIGATION_HTTP_E2E`: `HTTP_TESTS_OK`, 03.12.2026, 16:26:57 UTC, DemoDB `ymxhszxfutjnljiuciyj`, Testmitglied 990000401. Alle gemeldeten Prüfungen erfolgreich.
- Positive Aufrufe: echte Anmeldungen, serverseitige Bereichsliste und Vorstandsfälle, individuelle Gewährungen/Entzüge, Übernahme und Freigabe der synthetischen Fixture 17. Negative Aufrufe: unberechtigter Claim/Release (403), fehlende Amts- bzw. Entscheidungsberechtigung (403), fremde Daten nicht sichtbar. Bestehende JWTs wurden nach Rechteänderung erneut benutzt.
- Unabhängige SQL-Kontrolle nach HTTP: Konto C wieder Hauptrolle `mitglied`, null Zusatzrollen, Ausnahmen und effektive Fachrechte. Fixture 17 (`ap07_close_claim_test_20261127`, Mitglied 990000420) wieder `vorbereitet`, Revision 1, ohne Zuweisung. Audit erhalten: sechs Gewährungen und fünf Resets. Bearbeitungszeit der Fixture aktualisiert. Konten 910029 und 910040 hinsichtlich der geprüften Rollen/Rechte unverändert.
- DemoDB: 321 Migrationen, jüngste Version `20261203150309`; MD5 des installierten SQL-Textes entspricht dem Paket (`67c95d8d0e64eb75c6b143e82e6a4276`). ProduktivDB nicht verändert, zuletzt bestätigter Stand 318 Migrationen. Kein Release.

Die vorher genannten Grenzen bleiben bestehen: kein tatsächlicher UI-E2E-Nachweis, kein positiver endgültiger Aufnahmebeschluss in dieser Testreihe, kein eigenständiger Druckabschluss mit ausschließlich `druck.verwalten`, keine vollständige Versandabnahme. Amts-/Snapshotrechte wurden nicht gelöscht. Dieser Abschluss dokumentiert ausschließlich den getesteten Teilblock, nicht die vollständige Produktionsreife.
