import Foundation
import MNAccess
import MNCore
import MNTestSupport
@testable import MNMatrix

/// Gives a model its own throw-away caches.
///
/// The product defaults (`MedienCache.shared`, `AbschriftAblage.geteilt`) point at the real account: `logout()`
/// clears the media cache and resets the transcript store, and a media or transcript path would write there too.
/// A suite that reaches those paths calls this right after construction, so a test never touches the cache of the
/// machine running it.
extension InboxModel {
    @discardableResult
    func mitEigenenCaches() -> InboxModel {
        medienCache = MedienCache(ordner: Testcache.ordner("medien"))
        abschriftAblage = AbschriftAblage(directory: Testcache.ordner("abschrift"), secrets: MemorySecretStorage())
        return self
    }
}

extension ConversationModel {
    @discardableResult
    func mitEigenenCaches() -> ConversationModel {
        standbildCache = MedienCache(ordner: Testcache.ordner("standbild"))
        abschriftAblage = AbschriftAblage(directory: Testcache.ordner("abschrift"), secrets: MemorySecretStorage())
        return self
    }
}
