import Foundation

enum CleanerCategory: String, CaseIterable, Identifiable {
    case screenshots, duplicates, videos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screenshots: return "Captures d’écran"
        case .duplicates: return "Doublons exacts"
        case .videos: return "Vidéos lourdes"
        }
    }
    var symbol: String {
        switch self {
        case .screenshots: return "viewfinder"
        case .duplicates: return "square.on.square"
        case .videos: return "video"
        }
    }
}

struct CleanerReference: Equatable, Hashable {
    let id: String
    let modified: Date?
}

struct CleanerEntry: Equatable, Identifiable {
    let id: String
    let category: CleanerCategory
    let bytes: Int64?
    let created: Date?
    let modified: Date?
    let keeper: CleanerReference?
}

struct CleanerFingerprint {
    let id: String
    let digest: String
    let bytes: Int64
    let created: Date?
    let modified: Date?
    let favorite: Bool
}

enum CleanerLogic {
    static let largeVideoBytes: Int64 = 50_000_000

    // Only identical, complete resource hashes are classified as duplicates.
    // Keep a favorite first, otherwise the most recent copy. Retain every favorite.
    static func duplicates(_ fingerprints: [CleanerFingerprint]) -> [CleanerEntry] {
        let unique = Dictionary(fingerprints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let groups = Dictionary(grouping: unique.values.filter { !$0.digest.isEmpty && $0.bytes > 0 }) {
            "\($0.digest):\($0.bytes)"
        }
        let result = groups.values.flatMap { group -> [CleanerEntry] in
            guard group.count > 1 else { return [] }
            let ordered = group.sorted {
                if $0.favorite != $1.favorite { return $0.favorite }
                let first = $0.created ?? .distantPast, second = $1.created ?? .distantPast
                if first != second { return first > second }
                return $0.id < $1.id
            }
            guard let keeper = ordered.first else { return [] }
            let reference = CleanerReference(id: keeper.id, modified: keeper.modified)
            return ordered.dropFirst().filter { !$0.favorite }.map {
                CleanerEntry(id: $0.id, category: .duplicates, bytes: $0.bytes, created: $0.created,
                             modified: $0.modified, keeper: reference)
            }
        }
        return result.sorted { $0.id < $1.id }
    }

    static func estimatedBytes(_ entries: [CleanerEntry]) -> Int64 {
        var seen = Set<String>(), total: Int64 = 0
        for item in entries where seen.insert(item.id).inserted {
            let value = max(0, item.bytes ?? 0)
            let (next, overflow) = total.addingReportingOverflow(value)
            total = overflow ? Int64.max : next
        }
        return total
    }

    static func deletionPreflight(_ selected: [CleanerEntry], available: [String: CleanerReference], favorites: Set<String>) -> Bool {
        guard !selected.isEmpty, Set(selected.map(\.id)).count == selected.count else { return false }
        let ids = Set(selected.map(\.id))
        return selected.allSatisfy { item in
            guard let current = available[item.id], current.modified == item.modified,
                  !favorites.contains(item.id) else { return false }
            if item.category == .duplicates {
                guard let keeper = item.keeper, !ids.contains(keeper.id), available[keeper.id] == keeper else { return false }
            }
            return true
        }
    }
}

// Swiping only changes a reversible in-memory selection, never the Photos library.
struct CleanerDeck {
    enum Decision: Equatable { case keep, mark }
    private(set) var items: [CleanerEntry]
    private(set) var index = 0
    private(set) var selectedIDs = Set<String>()
    private var history: [(String, Decision)] = []

    init(items: [CleanerEntry]) {
        var seen = Set<String>()
        self.items = items.filter { seen.insert($0.id).inserted }
    }
    var current: CleanerEntry? { items.indices.contains(index) ? items[index] : nil }
    var selected: [CleanerEntry] { items.filter { selectedIDs.contains($0.id) } }
    var canUndo: Bool { !history.isEmpty }

    @discardableResult
    mutating func choose(_ decision: Decision) -> Bool {
        guard let item = current else { return false }
        switch decision {
        case .mark: selectedIDs.insert(item.id)
        case .keep: selectedIDs.remove(item.id)
        }
        history.append((item.id, decision))
        index += 1
        return true
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let last = history.popLast(), index > 0 else { return false }
        selectedIDs.remove(last.0)
        index -= 1
        return true
    }

    mutating func unmark(_ id: String) { selectedIDs.remove(id) }
}
