import Foundation

enum CleanerCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case screenshots, duplicates, similar, videos, gallery
    var id: String { rawValue }
    var title: String {
        switch self {
        case .screenshots: return "Captures d’écran"
        case .duplicates: return "Doublons exacts"
        case .similar: return "Photos similaires"
        case .videos: return "Vidéos lourdes"
        case .gallery: return "Toute la galerie"
        }
    }
    var symbol: String {
        switch self {
        case .screenshots: return "viewfinder"
        case .duplicates: return "square.on.square"
        case .similar: return "photo.on.rectangle.angled"
        case .videos: return "video"
        case .gallery: return "photo.stack"
        }
    }
}

struct CleanerReference: Equatable, Hashable, Codable, Sendable {
    let id: String
    let modified: Date?
}

struct CleanerEntry: Equatable, Identifiable, Codable, Sendable {
    let id: String
    let category: CleanerCategory
    let bytes: Int64?
    let created: Date?
    let modified: Date?
    let keeper: CleanerReference?

    func withBytes(_ bytes: Int64?) -> CleanerEntry {
        CleanerEntry(id: id, category: category, bytes: bytes, created: created, modified: modified, keeper: keeper)
    }
}

struct CleanerFingerprint: Codable, Sendable {
    let id: String
    let digest: String
    let bytes: Int64
    let created: Date?
    let modified: Date?
    let favorite: Bool
}

// A compact visual signature limits expensive machine-learning comparisons.
// Only distinct, non-exact candidates are passed by the caller.
struct CleanerVisualCandidate {
    let photo: CleanerFingerprint
    let pixels: Int64
    let aspect: Double
    let hash: UInt64
    let colorGrid: [UInt8]
}

extension CleanerLogic {
    static let visualLimit = 1_000
    static let visualDistanceLimit: Float = 0.18
    static let visualMaxComparisons = 24

    // Feature prints and grayscale hashes can confuse flat colors and repeated
    // textures. Require close local RGB content before considering the ML score.
    static let visualGridSide = 32
    static func visualColorCompatible(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        let count = visualGridSide * visualGridSide
        guard a.count == count * 3, b.count == count * 3 else { return false }
        let maxTotal = Int(Double(count * 3 * 255) * 0.08)
        let maxChanged = Int(Double(count) * 0.18)
        var total = 0, changed = 0
        for i in stride(from: 0, to: a.count, by: 3) {
            let r = abs(Int(a[i]) - Int(b[i]))
            let g = abs(Int(a[i + 1]) - Int(b[i + 1]))
            let blue = abs(Int(a[i + 2]) - Int(b[i + 2]))
            total += r + g + blue
            if max(r, max(g, blue)) > 64 { changed += 1 }
            if total > maxTotal || changed > maxChanged { return false }
        }
        return true
    }

    static func similar(_ candidates: [CleanerVisualCandidate], exact: [CleanerEntry],
                        distance: (String, String) -> Float?) -> [CleanerEntry] {
        let excluded = Set(exact.map(\.id) + exact.compactMap { $0.keeper?.id })
        let distinct = Dictionary(candidates.map { ($0.photo.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = distinct.values.filter { !excluded.contains($0.photo.id) && $0.aspect.isFinite && $0.aspect > 0 }
            .sorted {
                if $0.photo.favorite != $1.photo.favorite { return $0.photo.favorite }
                if $0.pixels != $1.pixels { return $0.pixels > $1.pixels }
                if $0.photo.created != $1.photo.created { return ($0.photo.created ?? .distantPast) > ($1.photo.created ?? .distantPast) }
                return $0.photo.id < $1.photo.id
            }
        var anchors: [CleanerVisualCandidate] = [], result: [CleanerEntry] = []
        for candidate in ordered {
            let photo = candidate.photo
            // Never prescribe removal of a favorite. Every suggestion has its
            // own confirmed visual match with an anchor, not a transitive chain.
            if photo.favorite { anchors.append(candidate); continue }
            let possible = anchors.compactMap { anchor -> (CleanerVisualCandidate, Int)? in
                guard (photo.digest.isEmpty || anchor.photo.digest.isEmpty || photo.digest != anchor.photo.digest),
                      abs(log(candidate.aspect / anchor.aspect)) <= 0.33 else { return nil }
                let bits = (candidate.hash ^ anchor.hash).nonzeroBitCount
                let nearby = photo.created.flatMap { date in anchor.photo.created.map { abs(date.timeIntervalSince($0)) <= 600 } } ?? false
                guard bits <= 8 || (nearby && bits <= 20) else { return nil }
                return (anchor, bits)
            }.sorted {
                if $0.1 != $1.1 { return $0.1 < $1.1 }
                return $0.0.photo.id < $1.0.photo.id
            }
            var best: (CleanerVisualCandidate, Float)?
            for (anchor, _) in possible.prefix(visualMaxComparisons) {
                guard visualColorCompatible(candidate.colorGrid, anchor.colorGrid),
                      let score = distance(photo.id, anchor.photo.id), score.isFinite, score >= 0,
                      score <= visualDistanceLimit else { continue }
                if best == nil || score < best!.1 { best = (anchor, score) }
            }
            if let (anchor, _) = best {
                result.append(CleanerEntry(id: photo.id, category: .similar, bytes: photo.bytes > 0 ? photo.bytes : nil,
                    created: photo.created, modified: photo.modified,
                    keeper: CleanerReference(id: anchor.photo.id, modified: anchor.photo.modified)))
            } else { anchors.append(candidate) }
        }
        return result.sorted { ($0.keeper?.id ?? "", $0.id) < ($1.keeper?.id ?? "", $1.id) }
    }
}

#if canImport(Vision)
import Vision
import CoreGraphics
import ImageIO

enum CleanerVisualMatcher {
    // Pin the model revision so our conservative cutoff does not silently change.
    static func observation(_ image: CGImage, orientation: CGImagePropertyOrientation = .up) -> VNFeaturePrintObservation? {
        guard #available(iOS 17, macOS 14, *) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        #if targetEnvironment(simulator) || os(macOS)
        request.usesCPUOnly = true
        #endif
        request.imageCropAndScaleOption = .scaleFit
        do {
            try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([request])
            return request.results?.first
        } catch { return nil }
    }

    static func colorGrid(_ image: CGImage) -> [UInt8]? {
        let side = CleanerLogic.visualGridSide
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: raw.baseAddress, width: side, height: side,
                    bitsPerComponent: 8, bytesPerRow: side * 4, space: colorSpace,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            return true
        }
        guard rendered else { return nil }
        var rgb = [UInt8](); rgb.reserveCapacity(side * side * 3)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            rgb.append(rgba[i]); rgb.append(rgba[i + 1]); rgb.append(rgba[i + 2])
        }
        return rgb
    }

    static func hash(_ image: CGImage) -> UInt64? {
        var bytes = [UInt8](repeating: 0, count: 72)
        let rendered = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: 9, height: 8,
                bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard rendered else { return nil }
        var result: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 {
            if bytes[y * 9 + x] > bytes[y * 9 + x + 1] { result |= (UInt64(1) << (y * 8 + x)) }
        } }
        return result
    }

    static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var value: Float = 0
        do { try a.computeDistance(&value, to: b); return value }
        catch { return nil }
    }
}
#endif

// Coverage describes what was actually checked, separately from the number
// of removal suggestions. Identifiers are already local PhotoKit identifiers.
struct CleanerCoverage: Codable, Equatable, Sendable {
    var exactExpected = Set<String>()
    var exactVerified = Set<String>()
    var videoExpected = Set<String>()
    var videoVerified = Set<String>()
    var visualExpected = Set<String>()
    var visualVerified = Set<String>()
    var visualAttempted = Set<String>()
    var originalRetried = Set<String>()
    var visualWindows = 0

    enum State: Equatable { case verified, partial, unverified }

    func status(_ category: CleanerCategory) -> State {
        let expected: Set<String>, verified: Set<String>
        switch category {
        case .duplicates: expected = exactExpected; verified = exactVerified
        case .videos: expected = videoExpected; verified = videoVerified
        case .similar:
            expected = visualExpected; verified = visualVerified
            // A collection compared in separate windows does not guarantee
            // matches across every window, even if all thumbnails were read.
            if visualWindows > 1 && !verified.isEmpty { return .partial }
        default: return .verified
        }
        let count = verified.intersection(expected).count
        if count == expected.count { return .verified }
        return count == 0 ? .unverified : .partial
    }

    var hasMoreWork: Bool {
        !exactExpected.subtracting(exactVerified).subtracting(originalRetried).isEmpty ||
        !videoExpected.subtracting(videoVerified).subtracting(originalRetried).isEmpty ||
        !visualExpected.subtracting(visualAttempted).isEmpty
    }

    // One foreground request advances successive bounded windows for up to
    // eight minutes. No-progress windows, cancellation and poor device thermal
    // conditions stop immediately; completed checkpoint work is never repeated.
    static let foregroundSessionLimit: TimeInterval = 480
    static func shouldContinue(previous: CleanerCoverage?, current: CleanerCoverage,
                               elapsed: TimeInterval, active: Bool, thermalOK: Bool, cancelled: Bool) -> Bool {
        guard current.hasMoreWork, active, thermalOK, !cancelled,
              elapsed < foregroundSessionLimit else { return false }
        if let previous { return previous != current }
        return true
    }

    func retryOriginalIDs(limit: Int) -> [String] {
        let videos = videoExpected.subtracting(videoVerified).subtracting(originalRetried).sorted()
        let photos = exactExpected.subtracting(exactVerified).subtracting(originalRetried).sorted()
        return Array((videos + photos).prefix(max(0, limit)))
    }

    mutating func remove(_ ids: Set<String>) {
        exactExpected.subtract(ids); exactVerified.subtract(ids)
        videoExpected.subtract(ids); videoVerified.subtract(ids)
        visualExpected.subtract(ids); visualVerified.subtract(ids)
        visualAttempted.subtract(ids); originalRetried.subtract(ids)
    }
}

enum CleanerLogic {
    // Reuse a measured size only for the same asset revision. Existing valid
    // measurements survive; a failed retry cannot erase or turn them into zero.
    static func fillingMissingSizes(_ entries: [CleanerEntry], from measured: [CleanerEntry]) -> [CleanerEntry] {
        let known = Dictionary(measured.compactMap { item -> (CleanerReference, Int64)? in
            guard let size = item.bytes, size > 0 else { return nil }
            return (CleanerReference(id: item.id, modified: item.modified), size)
        }, uniquingKeysWith: { first, _ in first })
        return entries.map { item in
            if let bytes = item.bytes, bytes > 0 { return item }
            let reference = CleanerReference(id: item.id, modified: item.modified)
            return item.withBytes(known[reference])
        }
    }

    // Metadata discovery is independent of original-byte reads. Pick each
    // unmeasured revision once per pass so unavailable originals cannot stall
    // the entire gallery or silently become zero-byte files.
    static func pendingSizeEntries(_ entries: [CleanerEntry], attempted: Set<String>, limit: Int) -> [CleanerEntry] {
        guard limit > 0 else { return [] }
        var seen = Set<String>()
        var result: [CleanerEntry] = []
        for item in entries where (item.bytes ?? 0) <= 0 && !attempted.contains(item.id) {
            guard seen.insert(item.id).inserted else { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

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
            if item.category == .duplicates || item.category == .similar {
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

// Decide only when the finger is released. Reversing towards the center or
// vertical scrolling cannot accidentally advance the deck.
enum CleanerSwipePolicy {
    static func decision(horizontal x: Double, vertical y: Double,
                         predicted: Double, cardWidth: Double) -> CleanerDeck.Decision? {
        guard x.isFinite, y.isFinite, predicted.isFinite, cardWidth.isFinite,
              cardWidth > 0, abs(x) > abs(y) * 1.15 else { return nil }
        let threshold = min(115, max(70, cardWidth * 0.25))
        let sameDirection = (x > 0 && predicted > 0) || (x < 0 && predicted < 0)
        let deliberate = abs(x) >= threshold
        let flick = abs(x) >= 38 && sameDirection && abs(predicted) >= threshold * 1.35
        guard deliberate || flick else { return nil }
        return x > 0 ? .mark : .keep
    }
}


// A single reversible selection for every scope, keyed by Photos asset ID.
// Suggestions take precedence over generic entries so keeper constraints survive
// crossing into the full library. Keepers and favorites are viewable but protected.
struct CleanerSession {
    private struct Change {
        let id: String
        let previous: CleanerDeck.Decision?
    }
    private struct Batch {
        let scope: CleanerCategory
        let changes: [Change]
    }
    private var scopes: [CleanerCategory: [CleanerEntry]]
    private let protectedIDs: Set<String>
    private var canonical: [String: CleanerEntry]
    private let orderedIDs: [String]
    private let ranks: [String: Int]
    private var markedIDs = Set<String>()
    private var decisions: [String: CleanerDeck.Decision] = [:]
    private var history: [Batch] = []
    private(set) var scope: CleanerCategory
    private(set) var index = 0

    init(candidates: [CleanerEntry], gallery: [CleanerEntry], protectedIDs: Set<String>, scope: CleanerCategory) {
        let measuredCandidates = CleanerLogic.fillingMissingSizes(candidates, from: candidates + gallery)
        let canonical = Dictionary(measuredCandidates.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            first.keeper != nil ? first : (second.keeper != nil ? second : first)
        })
        var seen = Set<String>()
        let resolvedGallery = CleanerLogic.fillingMissingSizes(gallery, from: measuredCandidates)
            .filter { seen.insert($0.id).inserted }.map { item in
                guard let preferred = canonical[item.id], preferred.modified == item.modified else { return item }
                return preferred
            }
        var groups = Dictionary(grouping: measuredCandidates, by: \.category)
        groups[.gallery] = resolvedGallery
        self.scopes = groups
        self.protectedIDs = protectedIDs.union(candidates.compactMap { $0.keeper?.id })
        self.canonical = canonical.merging(Dictionary(resolvedGallery.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })) { first, _ in first }
        seen.removeAll()
        let ordered = (candidates + resolvedGallery).map(\.id).filter { seen.insert($0).inserted }
        self.orderedIDs = ordered
        self.ranks = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, $0.offset) })
        self.scope = scope
        refreshIndex()
    }

    var items: [CleanerEntry] { scopes[scope] ?? [] }
    var current: CleanerEntry? { items.indices.contains(index) ? items[index] : nil }
    var next: CleanerEntry? { items.dropFirst(min(index + 1, items.count)).first { decisions[$0.id] == nil } }
    var selected: [CleanerEntry] { markedIDs.sorted { (ranks[$0] ?? 0) < (ranks[$1] ?? 0) }.compactMap { canonical[$0] } }
    var selectedCount: Int { markedIDs.count }
    mutating func updateSizes(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        for (id, bytes) in sizes where bytes > 0 {
            if let item = canonical[id] { canonical[id] = item.withBytes(bytes) }
        }
        for scope in CleanerCategory.allCases {
            if let items = scopes[scope] { scopes[scope] = items.map { item in sizes[item.id].flatMap { $0 > 0 ? item.withBytes($0) : nil } ?? item } }
        }
    }
    private mutating func refreshIndex() {
        let scoped = items
        index = scoped.firstIndex { decisions[$0.id] == nil } ?? scoped.count
    }
    var keptCount: Int { items.filter { decisions[$0.id] == .keep }.count }
    var canUndo: Bool { !history.isEmpty }
    var canMarkCurrent: Bool { current.map { canMark($0.id) } ?? false }
    func canMark(_ id: String) -> Bool { canonical[id] != nil && !protectedIDs.contains(id) }
    func isMarked(_ id: String) -> Bool { decisions[id] == .mark }
    var allEligibleMarked: Bool {
        let eligible = items.filter { canMark($0.id) }
        return !eligible.isEmpty && eligible.allSatisfy { isMarked($0.id) }
    }
    var hasEligible: Bool { items.contains { canMark($0.id) } }

    mutating func switchScope(_ scope: CleanerCategory) { self.scope = scope; refreshIndex() }

    @discardableResult
    private mutating func apply(_ decision: CleanerDeck.Decision, to ids: [String]) -> Bool {
        var changed: [Change] = []
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            guard canonical[id] != nil, decision != .mark || canMark(id),
                  decisions[id] != decision else { continue }
            changed.append(Change(id: id, previous: decisions[id]))
            decisions[id] = decision
            if decision == .mark { markedIDs.insert(id) } else { markedIDs.remove(id) }
        }
        guard !changed.isEmpty else { return false }
        history.append(Batch(scope: scope, changes: changed))
        refreshIndex()
        return true
    }

    @discardableResult
    mutating func choose(_ decision: CleanerDeck.Decision) -> Bool {
        guard let item = current else { return false }
        return apply(decision, to: [item.id])
    }

    @discardableResult
    mutating func toggle(_ id: String) -> Bool {
        guard items.contains(where: { $0.id == id }), canMark(id) else { return false }
        return apply(isMarked(id) ? .keep : .mark, to: [id])
    }

    @discardableResult
    mutating func markAllInScope() -> Bool {
        let ids = items.map(\.id).filter { canMark($0) }
        return apply(.mark, to: ids)
    }

    @discardableResult
    mutating func clearMarksInScope() -> Bool {
        let ids = items.map(\.id).filter { isMarked($0) }
        return apply(.keep, to: ids)
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let last = history.popLast() else { return false }
        scope = last.scope
        for change in last.changes {
            decisions[change.id] = change.previous
            if change.previous == .mark { markedIDs.insert(change.id) } else { markedIDs.remove(change.id) }
        }
        refreshIndex()
        return true
    }

    mutating func unmark(_ id: String) {
        if decisions[id] == .mark { decisions[id] = .keep; markedIDs.remove(id) }
    }
}



