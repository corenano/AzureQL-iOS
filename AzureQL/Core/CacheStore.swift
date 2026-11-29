import Foundation

/// Cache-first list storage (AzureQL: cache-priority loading).
/// Last fetched lists are persisted per profile so screens render instantly
/// and refresh in the background.
enum CacheStore {
    private static func dir(profileID: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Cache/\(profileID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func save<T: Encodable>(_ value: T, profileID: String, key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: dir(profileID: profileID).appendingPathComponent("\(key).json"))
    }

    static func load<T: Decodable>(_ type: T.Type, profileID: String, key: String) -> T? {
        guard let data = try? Data(contentsOf: dir(profileID: profileID).appendingPathComponent("\(key).json")) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func clear(profileID: String) {
        try? FileManager.default.removeItem(at: dir(profileID: profileID))
    }
}
