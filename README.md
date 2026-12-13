# PLING

PLING ist ein nativer Messenger für macOS und iPhone. Der gemeinsame Posteingang lädt Unterhaltungen von einem eigenen Matrix-Server. Auf dem Mac können zusätzlich Web-Konten in getrennten WebKit-Sitzungen geöffnet werden.

Diese Ausgabe enthält den Swift-Quelltext der beiden Clients. Für einen ersten Blick auf den Anmeldebildschirm ist kein Konto erforderlich.

## Lokal bauen

Du brauchst einen Mac mit Xcode 27.2, den iOS-Simulator für den iPhone-Bau und [XcodeGen 2.46.0](https://github.com/yonaskolb/XcodeGen/releases/tag/2.46.0). Die Zielversionen sind macOS 15 und iOS 18. Beim ersten Bau lädt Swift Package Manager das in [Package.swift](Packages/MessingNoKit/Package.swift) festgelegte Matrix-SDK.

1. Lade den Quellstand herunter und öffne das entpackte Verzeichnis im Terminal.
2. Erzeuge das Xcode-Projekt und baue die Mac-Fassung.

```sh
xcodegen generate
xcodebuild -project PlingSource.xcodeproj -scheme PlingMac -configuration Release \
  -destination 'platform=macOS' -derivedDataPath DerivedData \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES DEVELOPMENT_TEAM= build
open DerivedData/Build/Products/Release/PlingMac.app
```

3. Öffne für das iPhone `PlingSource.xcodeproj`, wähle das Schema `PlingPhone` und einen iPhone-Simulator. Starte die App über „Product → Run“. Für eine reine Übersetzungsprüfung genügt dieser Befehl.

```sh
xcodebuild -project PlingSource.xcodeproj -scheme PlingPhone -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO build
```

Die Mac-App läuft direkt aus dem Build-Ordner. Sie hat eine eigene Kennung und verwendet unter Application Support das Verzeichnis `PlingSource`. Für die Installation auf einem eigenen iPhone brauchst du eine eigene Signierung. Die Bundle-IDs und die Freigabe für den Schlüsselbund in `MNAccess/SchluesselSpeicher.swift` müssen zusammenpassen.

## Erster Start

Öffne den Posteingang. Die Felder für Server, Benutzer und Passwort sind leer. Nutze für einen Test einen eigenen Matrix-Testaccount und die direkte HTTPS-Adresse eines vertrauenswürdigen Matrix-Homeservers, etwa `https://matrix.example.org`. Ein bloßer Domainname reicht nicht. Die Anmeldung setzt einen Server mit Passwortanmeldung voraus. Nach erfolgreicher Anmeldung siehst du die Räume dieses Kontos.

PLING betreibt für diese Ausgabe keinen Server. Andere Messenger erscheinen erst mit passenden, selbst betriebenen Bridges. Ein QR-Dialog ist für kompatible WhatsApp- und Signal-Bridges enthalten. Weitere Verbindungen richtest du auf deinem Server ein. Verknüpfe nur Konten und Geräte, denen du vertraust. Eine Bridge kann Nachrichten verarbeiten und benötigt Zugriff auf das verknüpfte Konto.

## Was in dieser Ausgabe anders ist

| Bereich | Öffentliche Quellfassung |
| --- | --- |
| App-Daten | Eigene Bundle-IDs, Speicherorte und Schlüsselbundnamen trennen diese Ausgabe von der installierten App. Der Anmeldedialog enthält keine voreingestellte Serveradresse und keine Kontodaten. |
| Apple-Nachrichten | Der Mac-Client enthält keinen Leser für die lokale Nachrichten-Datenbank. Der Bereich „Nachrichten“ kann weiterhin sichtbar sein. Ein Festplattenvollzugriff ist für den Test unnötig. |
| Matrix und Bridges | Du stellst den Server und die Bridges selbst bereit. Die Clients enthalten nur die QR-Verknüpfung für passende WhatsApp- und Signal-Bridges. Sie übernehmen keine Web-Anmeldungen in eine Bridge. Weitere Dienste richtest du serverseitig ein. Hinweise der Bridge erscheinen als Klartext. Nimm Einladungen in Räume einzeln an. |
| Web-Konten | Der Mac kann die jeweilige Website in einer eigenen WebKit-Sitzung öffnen. Verwende als Startadresse die Website ohne Anmeldedaten, Abfrage (`?`) oder Fragment (`#`). Melde dich auf der Seite an. |
| Systemintegration | Push-Registrierung, Siri, App-Erweiterungen und automatische Updates sind deaktiviert. Die Programme für die lokale MCP- und Cockpit-Anbindung sind nicht enthalten. Die Einrichtung dieser beiden Verbindungen ist daher nicht verfügbar. Die zugehörigen Bedienelemente können weiterhin sichtbar sein. |
| Ressourcen und Bau | Dienstlogos, Töne, GIF-Schlüssel, Signierprofile und Verteilungsskripte fehlen. Die GIF-Suche bleibt ohne Schlüssel inaktiv. Die beiden Xcode-Ziele und die ausgewählten Swift-Tests lassen sich lokal bauen. |

## Datenschutz beim Erproben

- Nutze Testdaten. Die App speichert Einstellungen, Sitzung und Verlauf lokal. Matrix-Daten gehen an den gewählten Server. Die Vertraulichkeit einer Verbindung über eine Bridge hängt auch von deren Betreiber und dem Zielnetz ab.
- Das Laden der Räume installiert keine globalen Push-Regeln. Wenn du die Mitteilungseinstellungen selbst änderst, können die Regeln für dein Matrix-Konto auch auf anderen Geräten gelten.
- Web-Konten laden die jeweilige Website. Dienste können dabei Kontodaten und Nutzungsinformationen erhalten.
- Die optionalen Cloud-Funktionen des Assistenten verwenden Amazon Bedrock mit deinem eigenen Zugang. Die Prüfung des Schlüssels kann bereits Kosten verursachen. Die Übermittlung von Fragen und ausgewählten Nachrichtenausschnitten erfordert den Schalter „Externe KI verwenden“. Frühere Assistentenantworten werden nicht als Gesprächsverlauf mitgeschickt. Richte den Schlüssel auf jedem Gerät separat ein.
- Diese Anleitung beschreibt den lokalen Test. Für den produktiven Einsatz musst du unter anderem Serverbetrieb, Berechtigungen und die Signierung selbst prüfen.

## Im Code

| Pfad | Inhalt |
| --- | --- |
| [App/Sources](App/Sources) | Mac-Fenster, Posteingang, Konten und Einstellungen |
| [iOS/Sources](iOS/Sources) | iPhone-App und Navigation |
| [App/Shared](App/Shared) | Gemeinsame Chatansichten und Medien |
| [MessingNoKit](Packages/MessingNoKit/Sources) | Matrix-Synchronisation, Web-Konten, Speicherung, Suche und Assistent |

Mit `swift test --package-path Packages/MessingNoKit` prüfst du die enthaltenen Tests für den Schlüsselbund, Anmeldeadressen, Reaktionen und Webfilter.

## Rechte

© 2026 Christian Voss. Der Quellstand ist öffentlich einsehbar. Für das Gesamtprojekt wird keine Open-Source-Lizenz erteilt. Lies die [Copyright-Hinweise](COPYRIGHT.md) und die [Hinweise zu Drittanbietern und gesonderten Datenlizenzen](THIRD_PARTY.md).
