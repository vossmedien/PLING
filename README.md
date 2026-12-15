# PLING

PLING ist ein nativer Swift-Multimessenger für macOS und iPhone auf Basis eines eigenen Matrix-Homeservers – kombiniert mit isolierten Web-Konten auf dem Mac.

[Pling für Mac](https://pling.vossmedien.de/) · [Chat-Assistent ausprobieren](https://pling.vossmedien.de/#live) · [English](https://pling.vossmedien.de/?lang=en)

## Download (macOS)

Fertig gepackte, Apple Developer ID signierte und notarisierte `.dmg`-Installer stehen unter **[GitHub Releases](https://github.com/vossmedien/PLING/releases/latest)** bereit:

1. `Pling-<version>-macOS-arm64.dmg` herunterladen (Prüfsumme in `SHA256SUMS.txt`).
2. DMG öffnen und **Pling.app** in den Ordner **Programme** (`Applications`) ziehen.
3. App starten – alle Server-, Konto- und Passwortfelder sind beim ersten Start leer. Für Matrix-Chats gibst du die HTTPS-Adresse deines eigenen Matrix-Homeservers (z. B. `https://matrix.example.org`) und deine Zugangsdaten ein.

## Aus dem Quellcode bauen

Voraussetzungen: macOS 15+ (bzw. iOS 18+ für die iPhone-App), Xcode 27+, Swift 6 und [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/vossmedien/PLING.git
cd PLING
xcodegen generate
xcodebuild -project Pling.xcodeproj -scheme PlingMac -configuration Release \
  -destination 'platform=macOS' -derivedDataPath DerivedData \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES DEVELOPMENT_TEAM= build
open DerivedData/Build/Products/Release/Pling.app
```

Für iOS öffnest du `Pling.xcodeproj`, wählst das Schema `PlingPhone` und ergänzt für echte Geräte dein eigenes Apple Developer Team und eigene Bundle-Identifier.

## Mitwirken & Forks

Forks, Issues und Pull-Requests sind unter den Bedingungen der **GPL-3.0-or-later** herzlich willkommen. Das öffentliche Repository wird automatisiert und ohne private Historie, private Serveradressen, Secrets oder Zugangsdaten aus dem Entwicklungsstand synchronisiert.

## Lizenz

PLING steht unter der **GNU General Public License v3.0 oder neuer (GPL-3.0-or-later)**. Siehe [LICENSE](LICENSE) und [THIRD_PARTY.md](THIRD_PARTY.md).
