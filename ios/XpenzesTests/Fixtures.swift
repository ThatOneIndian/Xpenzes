import Foundation

/// Loads the golden test files from `shared/fixtures/`, which is copied into the test bundle
/// as a folder reference. Logic ports decode the file they need and assert against its cases.
enum Fixtures {
    private final class BundleToken {}

    static var directory: URL {
        guard let url = Bundle(for: BundleToken.self).url(forResource: "fixtures", withExtension: nil) else {
            fatalError("shared/fixtures is not in the test bundle")
        }
        return url
    }

    /// Every `*.json` fixture file name, sorted.
    static var fileNames: [String] {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: directory.path())) ?? []
        return contents.filter { $0.hasSuffix(".json") }.sorted()
    }

    static func data(_ fileName: String) throws -> Data {
        try Data(contentsOf: directory.appending(path: fileName))
    }

    /// Decode a fixture file. Money values are strings in the fixtures; decode them as `String`
    /// and convert to `Decimal` yourself. Never decode money as `Double`.
    static func decode<T: Decodable>(_ type: T.Type, from fileName: String) throws -> T {
        try JSONDecoder().decode(type, from: data(fileName))
    }
}
