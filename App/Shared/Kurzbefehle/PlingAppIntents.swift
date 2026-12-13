import AppIntents
import MNIntents

/// Both apps take the App Intents of `MNIntents` into their own bundle's metadata (A-40); without this type the
/// system would not know the intents compiled into the package.
struct PlingAppIntentsPaket: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [PlingIntentsPaket.self] }
}
