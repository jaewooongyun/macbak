import Foundation

/// Names an edition adds to the built-in list of company security and management software (`scripts/edition.sh`,
/// `MANAGED_LIST`), read from a JSON file in the bundle: `{"contains": [...], "exact": [...]}`, both required.
/// - `contains`: matches inside a name with everything but ASCII letters and digits removed, as `CacheRules.securityLong` does.
/// - `exact`: matches a whole bundle id, app name or path component, whatever its case and with or without `.app`. For names
///   short or common enough to sit inside another word: "acme" inside "MacMenu".
struct ManagedList: Sendable, Equatable {
    /// Info.plist: the file's name in the bundle's resources. The public build has no such key.
    static let infoKey = "MacbakManagedList"

    private(set) var contains: [String] = []
    private(set) var exact: Set<String> = []
    /// The build names a list that cannot be read. Everything then counts as protected, so nothing is deleted or quit
    /// by a build that does not know what it must keep.
    private(set) var isUnreadable = false

    static let none = ManagedList()
    static let unreadable: ManagedList = {
        var list = ManagedList()
        list.isUnreadable = true
        return list
    }()
    /// The running bundle's list, read once.
    static let bundled = load(info: Bundle.main.infoDictionary ?? [:], resources: Bundle.main.resourceURL)

    var isEmpty: Bool { self == .none }

    /// Whether the list protects this one name: a bundle id, an app's name or a single path component.
    func matches(_ name: String) -> Bool {
        if isUnreadable { return true }
        if isEmpty { return false }
        let compact = CacheRules.compact(name)
        return contains.contains(where: compact.contains) || exact.contains(Self.whole(name))
    }

    static func load(info: [String: Any], resources: URL?) -> ManagedList {
        guard info[infoKey] != nil else { return .none }
        return file(info, resources).flatMap(ManagedList.init) ?? .unreadable
    }

    /// `Macbak --check-managed-list`, which the build runs: what is wrong with the bundle's list, or nothing. The key, the
    /// file and its form come first, so a list that protects everything because it cannot be read never passes.
    static func problems(info: [String: Any], resources: URL?) -> [String] {
        guard info[infoKey] != nil else { return ["Info.plist에 \(infoKey) 키가 없습니다"] }
        guard let file = file(info, resources), let list = ManagedList(file) else { return ["보호 목록을 읽지 못했거나 형식이 틀립니다"] }
        return (file.contains + file.exact).filter { !list.matches($0) }.map { "목록의 이름이 맞지 않습니다: \($0)" }
            + common.filter(list.matches).map { "목록이 너무 넓어 \($0)까지 보호합니다" }
    }

    private static func file(_ info: [String: Any], _ resources: URL?) -> File? {
        guard let name = info[infoKey] as? String, let url = resources?.appending(path: name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(File.self, from: data)
    }

    /// Names no list may cover: one that does would keep every clean-up from working.
    private static let common = ["com.apple.Safari", "com.apple.dt.Xcode", "DerivedData", "Library", "Caches", "Logs", "Containers",
                                 "Group Containers", "Application Support", "Developer", "node_modules"]

    private struct File: Decodable {
        let contains: [String]
        let exact: [String]
    }

    private init() {}

    /// nil for a list with no names at all, or a name that nothing or everything would match: names are compared one path
    /// component at a time, so a path matches none, and an empty string is inside every name.
    private init?(_ file: File) {
        contains = file.contains.map(CacheRules.compact)
        exact = Set(file.exact.map(Self.whole))
        guard !(contains.isEmpty && exact.isEmpty), !contains.contains(""), !exact.contains(""),
              !(file.contains + file.exact).contains(where: { $0.contains("/") }) else { return nil }
    }

    private static func whole(_ name: String) -> String {
        let folded = PathKey.fold(name)
        return folded.hasSuffix(".app") ? String(folded.dropLast(4)) : folded
    }
}
