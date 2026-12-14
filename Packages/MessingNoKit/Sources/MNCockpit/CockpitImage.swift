import CryptoKit
import Foundation

public enum CockpitImageBufferResult: Equatable, Sendable {
    case pending
    case complete(Data)
    case rejected
}

/// Non-persistent, per-sending-device reassembly for cockpit image fragments. A complete image is returned only
/// after every bounded part arrived and its SHA-256 matches the order target supplied by the already trusted engine.
public struct CockpitImageBuffer: Sendable {
    public static let maximumConcurrentImages = 4

    private struct Key: Hashable, Sendable {
        let requestID: String
        let deviceID: String
    }

    private struct Entry: Sendable {
        let count: Int
        let acceptedAt: Date
        let expectedSHA256: String
        var parts: [Int: Data]
        var byteCount: Int
    }

    private var entries: [Key: Entry] = [:]

    public init() {}

    /// The caller must pass the pinned sending device from `CockpitPolicy` and the digest from the valid image order.
    public mutating func append(_ part: CockpitImagePart, from deviceID: String, expectedSHA256: String,
                                now: Date = Date()) -> CockpitImageBufferResult {
        purgeExpired(now: now)
        guard !deviceID.isEmpty, part.isValid(now: now), Self.isLowercaseSHA256(expectedSHA256) else {
            return .rejected
        }
        let key = Key(requestID: part.requestID, deviceID: deviceID)
        if var entry = entries[key] {
            guard entry.count == part.count, entry.expectedSHA256 == expectedSHA256 else {
                entries.removeValue(forKey: key)
                return .rejected
            }
            if let existing = entry.parts[part.index] {
                guard existing == part.bytes else {
                    entries.removeValue(forKey: key)
                    return .rejected
                }
            } else {
                let total = entry.byteCount + part.bytes.count
                guard total <= CockpitImagePart.maximumImageBytes else {
                    entries.removeValue(forKey: key)
                    return .rejected
                }
                entry.parts[part.index] = part.bytes
                entry.byteCount = total
                entries[key] = entry
            }
            return completeIfReady(for: key)
        }

        guard entries.count < Self.maximumConcurrentImages else { return .rejected }
        entries[key] = Entry(count: part.count, acceptedAt: now, expectedSHA256: expectedSHA256,
                             parts: [part.index: part.bytes], byteCount: part.bytes.count)
        return completeIfReady(for: key)
    }

    public mutating func purgeExpired(now: Date = Date()) {
        entries = entries.filter { _, entry in now.timeIntervalSince(entry.acceptedAt) <= CockpitImagePart.maximumAge }
    }

    private mutating func completeIfReady(for key: Key) -> CockpitImageBufferResult {
        guard let entry = entries[key] else { return .rejected }
        guard entry.parts.count == entry.count else { return .pending }
        let data = (0..<entry.count).reduce(into: Data()) { result, index in
            result.append(entry.parts[index] ?? Data())
        }
        entries.removeValue(forKey: key)
        guard data.count <= CockpitImagePart.maximumImageBytes, Self.isJPEG(data),
              Self.sha256(data) == entry.expectedSHA256 else { return .rejected }
        return .complete(data)
    }

    private static func isLowercaseSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isJPEG(_ data: Data) -> Bool {
        data.count >= 4 && data.starts(with: [0xFF, 0xD8]) && data.suffix(2) == Data([0xFF, 0xD9])
    }
}
