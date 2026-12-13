# Hinweise zu Daten, Software und Diensten

| Bestandteil | Herkunft und Geltungsbereich |
| --- | --- |
| Emoji-Katalog | Die Suchdaten in `Packages/MessingNoKit/Sources/MNCore/Resources/emoji-katalog.json` beruhen auf [Emoji 16.0](https://unicode.org/Public/emoji/16.0/emoji-test.txt) und den deutschen und englischen Annotationen aus [CLDR 49](https://github.com/unicode-org/cldr/tree/release-49/common/annotations). PLING gruppiert die Zeichen und kombiniert Suchbegriffe. Es gelten die vollständigen Hinweise von Unicode, Inc. zu [Unicode](Licenses/Unicode.txt) und [CLDR](Licenses/CLDR.txt). Die Darstellung der Zeichen übernimmt das Betriebssystem. |
| Webfilter | Ausschließlich für `Packages/MessingNoKit/Sources/MNWeb/Resources/werbeblocker-regeln.json` gilt die in der Quelldatei ausgewiesene [MIT-Lizenz](Licenses/Webfilter-MIT.txt). Die Liste wurde von Christian Voss für PLING zusammengestellt. |
| MatrixRustSDK | Swift Package Manager bezieht das [Swift-Paket in Version 26.11.11](https://github.com/matrix-org/matrix-rust-components-swift/tree/26.11.11) und das darin referenzierte Framework beim ersten Bau. Für das Swift-Paket gilt die [Apache License 2.0](https://github.com/matrix-org/matrix-rust-components-swift/blob/26.11.11/LICENSE). Das Repository enthält weder das SDK noch die vorgefertigte Binärdatei. Bei einer Weitergabe von Binärdateien sind die Hinweise der eingebundenen Komponenten gesondert zu prüfen. |
| Apple | SwiftUI, AppKit, UIKit, WebKit und weitere Systemframeworks stammen aus den jeweiligen Apple-SDKs. Zu deren Nutzung gelten die Bedingungen von Apple. |

Matrix-Server, Messenger-Bridges, Dienstlogos, Push-Gateways und Zugangsdaten sind nicht Bestandteil dieser Veröffentlichung. Für externe Dienste gelten die Bedingungen ihrer Betreiber. PLING ist ein eigenständiger Client.
