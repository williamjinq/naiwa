import Foundation

struct SharedQueue: Codable {
    var id = UUID().uuidString
    var title: String
    var body: String
    var url: String?
    static var folder: URL? {
        let app = Bundle.main.bundleIdentifier ?? ""
        let base = Bundle.main.bundleURL.pathExtension == "appex" ? String(app.dropLast(6)) : app
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + base + ".life")
    }

    static func first() -> SharedQueue? {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        ) else { return nil }
        for file in files where file.pathExtension == "clip" {
            if let data = try? Data(contentsOf: file),
               let item = try? JSONDecoder().decode(Self.self, from: data) { return item }
        }
        return nil
    }

    func write(image: Data?) throws {
        guard let dir = Self.folder else { throw CocoaError(.fileWriteNoPermission) }
        try image?.write(to: dir.appendingPathComponent(id + ".jpg"), options: [.atomic, .completeFileProtection])
        try JSONEncoder().encode(self).write(
            to: dir.appendingPathComponent(id + ".clip"),
            options: [.atomic, .completeFileProtection]
        )
    }

    static func image(_ id: String) -> Data? {
        guard UUID(uuidString: id) != nil, let folder else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(id + ".jpg"))
    }

    static func remove(_ id: String) {
        guard UUID(uuidString: id) != nil, let folder else { return }
        for suffix in [".clip", ".jpg"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + suffix))
        }
    }
}
