import Foundation
import MatrixRustSDK
import MNCore
import Testing
@testable import MNMatrix

/// Why the key comes from the event and not from the SDK handle.
///
/// `MediaSource.toJson()` returns **only** the `mxc://` URI — the decryption key never leaves the Rust
/// core there. A source taken from the handle would therefore look "plain" and play ciphertext. This
/// test pins that behaviour, so a future SDK that does expose the key gets noticed here instead of
/// silently streaming encrypted media as garbage.
@Suite struct MedienQuelleSDKTests {
    static let verschluesselt = """
    {"url":"mxc://lab.local/xyz","key":{"kty":"oct","key_ops":["encrypt","decrypt"],
    "alg":"A256CTR","k":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","ext":true},
    "iv":"EBESExQVFhcYGRobHB0eHw",
    "hashes":{"sha256":"q83vASNFZ4mrze8BI0VniavN7wEjRWeJq83vASNFZ4m"},"v":"v2"}
    """

    @Test func theSdkHandleNeverExposesTheKey() throws {
        let source = try MediaSource.fromUrl(url: "mxc://lab.local/xyz")
        let json = source.toJson()
        #expect(!json.contains("key"))
        #expect(!json.contains("hashes"))
        #expect(json.contains("mxc://lab.local/xyz"))
    }

    /// The event JSON is the path that works: it carries `content.file` with key, IV and hash.
    @Test func theEventJsonCarriesTheKey() throws {
        let event = """
        {"content":{"msgtype":"m.video","file":\(Self.verschluesselt),"size":4096}}
        """
        let roh = try #require(MedienRoh.ausEventJSON(event))
        #expect(roh.mxc == "mxc://lab.local/xyz")
        #expect(roh.schluessel?.key == Data((0..<32).map { UInt8($0) }))
        #expect(roh.schluessel?.iv == Data((16..<32).map { UInt8($0) }))
        #expect(roh.schluessel?.sha256?.count == 32)
    }
}

@Suite struct MedienQuelleSicherheitsTests {
    /// The hash is the only integrity check on this path; without it the SDK refuses the file, and so
    /// does the parser — the caller then keeps the verified full download.
    @Test func anEncryptedFileWithoutHashIsRefused() {
        let json = """
        {"content":{"file":{"url":"mxc://lab.local/xyz",
        "key":{"k":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"},
        "iv":"EBESExQVFhcYGRobHB0eHw","v":"v2"}}}
        """
        #expect(MedienRoh.ausEventJSON(json) == nil)
    }

    @Test func onlyVersionTwoIsAccepted() {
        let json = """
        {"content":{"file":{"url":"mxc://lab.local/xyz",
        "key":{"k":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"},
        "iv":"EBESExQVFhcYGRobHB0eHw",
        "hashes":{"sha256":"q83vASNFZ4mrze8BI0VniavN7wEjRWeJq83vASNFZ4m"},"v":"v1"}}}
        """
        #expect(MedienRoh.ausEventJSON(json) == nil)
    }

    /// An event with neither `url` nor `file` (a redaction, a text message) yields nothing.
    @Test func anEventWithoutMediaYieldsNothing() {
        #expect(MedienRoh.ausEventJSON(#"{"content":{"msgtype":"m.text","body":"hallo"}}"#) == nil)
    }
}
