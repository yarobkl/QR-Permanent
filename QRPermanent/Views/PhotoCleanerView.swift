import SwiftUI
import Photos
import AVFoundation
import CryptoKit
import UIKit
import Vision
import ImageIO

private enum CleanerAccess: Equatable { case notRequested, denied, granted, limited }

private final class CleanerDigestAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var hash = SHA256()
    private var bytes: Int64 = 0
    private var exceeded = false
    private let maximum: Int64 = 64_000_000

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !exceeded else { return }
        guard Int64(chunk.count) <= maximum - bytes else { exceeded = true; return }
        bytes += Int64(chunk.count)
        hash.update(data: chunk)
    }

    func finish() -> (String, Int64)? {
        lock.lock(); defer { lock.unlock() }
        guard !exceeded, bytes > 0 else { return nil }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), bytes)
    }
}

private final class CleanerSizeAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        let (next, overflow) = bytes.addingReportingOverflow(Int64(chunk.count))
        bytes = overflow ? Int64.max : next
    }
    func finish() -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return bytes > 0 ? bytes : nil
    }
}

private enum CleanerError: Error { case changed, unavailable, simulated }

// Vision's first model initialization may be slow. One dedicated serial worker
// avoids competing initializations and a deadline keeps the scan responsive.
private let cleanerVisionQueue = DispatchQueue(label: "com.yaroconsulting.qrpermanent.photo-vision", qos: .utility)

#if DEBUG && targetEnvironment(simulator)
enum CleanerStageQA {
    private static let lock = NSLock()
    static func record(_ event: String) {
        guard ProcessInfo.processInfo.arguments.contains("--cleaner-real-simulator") ||
            ProcessInfo.processInfo.arguments.contains("--cleaner-real-slow") else { return }
        lock.lock(); defer { lock.unlock() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cleaner-qa-stages.log")
        let line = Data("\(Date().timeIntervalSince1970) \(event)\n".utf8)
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: line)
        } else { try? line.write(to: url) }
    }
}
#endif


private final class CleanerImageResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var fallback: UIImage?
    init(_ continuation: CheckedContinuation<UIImage?, Never>) { self.continuation = continuation }
    func remember(_ image: UIImage) {
        lock.lock(); defer { lock.unlock() }
        guard continuation != nil, let cg = image.cgImage, cg.width >= 64, cg.height >= 64 else { return }
        let previous = fallback?.cgImage
        if previous == nil || cg.width * cg.height > (previous?.width ?? 0) * (previous?.height ?? 0) {
            fallback = image
        }
    }
    @discardableResult
    func complete(_ image: UIImage?) -> Bool {
        lock.lock()
        let pending = continuation
        let result = image ?? fallback
        continuation = nil
        fallback = nil
        lock.unlock()
        pending?.resume(returning: result)
        return pending != nil
    }
}


private final class CleanerTimedResult<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    init(_ continuation: CheckedContinuation<Value?, Never>) { self.continuation = continuation }
    var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return continuation != nil
    }
    @discardableResult
    func complete(_ value: Value?) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
        return pending != nil
    }
}

// Local scan checkpoints never contain image data. A library signature makes
// partial or completed results reusable only for the same authorized snapshot.
private struct CleanerScanCheckpoint: Codable {
    static let schemaVersion = 2
    var version = 2
    let signature: String
    var nextIndex = 0
    var entries: [CleanerEntry] = []
    var fingerprints: [CleanerFingerprint] = []
    var gallery: [CleanerEntry] = []
    var protectedIDs = Set<String>()
    var skipped = 0
    var completedEntries: [CleanerEntry]? = nil
    var visualLimited = false
    var visualSkipped = 0
    var coverage: CleanerCoverage?
}

private struct CleanerScanDelta: Sendable {
    let index: Int
    var entry: CleanerEntry? = nil
    var fingerprint: CleanerFingerprint? = nil
    var gallery: CleanerEntry? = nil
    var protectedID: String? = nil
    var skipped = false
}

private struct CleanerVisualDelta: @unchecked Sendable {
    let candidate: CleanerVisualCandidate
    let observation: VNFeaturePrintObservation
}

@MainActor
private final class PhotoCleanerModel: ObservableObject {
    @Published var entries: [CleanerEntry] = []
    @Published var gallery: [CleanerEntry] = []
    @Published var protectedIDs = Set<String>()
    @Published var access: CleanerAccess = .notRequested
    static let shared = PhotoCleanerModel()
    @Published var scanning = false
    @Published var restoring = false
    @Published var cachedResultChanged = false
    @Published var visualChecked = 0
    @Published var visualTotal = 0
    private var checkpoint: CleanerScanCheckpoint?
    private var lastCheckpointWrite = Date.distantPast
    private static let checkpointDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("QRPhotoScan", isDirectory: true)
    private static let checkpointURL = checkpointDirectory.appendingPathComponent("scan-v1.json")

    private func persistCheckpoint(force: Bool = false) {
        guard !demo, let checkpoint,
              force || Date().timeIntervalSince(lastCheckpointWrite) >= 12 else { return }
        do {
            var folder = Self.checkpointDirectory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let data = try JSONEncoder().encode(checkpoint)
            try data.write(to: Self.checkpointURL, options: [.atomic, .completeFileProtection])
            lastCheckpointWrite = Date()
        } catch { /* iOS may lock protected data; the previous checkpoint remains valid. */ }
    }

    private func discardCheckpoint() {
        checkpoint = nil
        lastCheckpointWrite = .distantPast
        try? FileManager.default.removeItem(at: Self.checkpointURL)
    }

    var hasSavedScan: Bool { !demo && FileManager.default.fileExists(atPath: Self.checkpointURL.path) }

    func resumeIfAvailable() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-qa-fresh") && !scanning && !hasResult {
            discardCheckpoint(); return
        }
        #endif
        guard !demo, !scanning, !hasResult,
              FileManager.default.fileExists(atPath: Self.checkpointURL.path) else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { discardCheckpoint(); return }
        start(resume: true)
    }

    func enteredBackground() {
        if rechecking { task?.cancel() }
        persistCheckpoint(force: true)
    }

    func becameActive() {
        guard !demo else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        // If a user previously asked to scan and granted Photos in Settings,
        // continue that request using the framework's actual authorization.
        if (status == .authorized || status == .limited), !scanning, !hasResult,
           access == .denied || permissionDelayed {
            start()
            return
        }
        if status != .authorized && status != .limited && !awaitingPermission {
            if scanning { stop() }
            coverage = nil
            if hasResult { entries = []; gallery = []; protectedIDs = []; hasResult = false }
            discardCheckpoint()
        }
        if hasResult && ((access == .limited && status == .authorized) ||
                         (access == .granted && status == .limited)) {
            entries = []; gallery = []; protectedIDs = []; hasResult = false
            discardCheckpoint()
        }
        // Never restart a live task or replace a completed result just because
        // the scene became active again.
    }
    @Published var awaitingPermission = false
    @Published var permissionDelayed = false
    @Published var checked = 0
    @Published var total = 0
    @Published var skipped = 0
    @Published var hasResult = false
    @Published var comparing = false
    @Published var visualLimited = false
    @Published var visualSkipped = 0
    @Published var coverage: CleanerCoverage?
    @Published var rechecking = false
    #if DEBUG && targetEnvironment(simulator)
    @Published var realPhotoQAEvidence: String?
    @Published var realResumeEvidence: String?
    #endif
    private var task: Task<Void, Never>?

    func verificationStatus(_ category: CleanerCategory) -> CleanerCoverage.State {
        switch category {
        case .duplicates, .similar, .videos:
            if let coverage { return coverage.status(category) }
            return demo ? .verified : .unverified
        default: return .verified
        }
    }

    // Fixture is available only in the debug simulator. It never uses PhotoKit.
    var demo: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--cleaner-fixture") }
        #else
        return false
        #endif
    }

    func start(resume: Bool = false) {
        guard !scanning else { return }
        if !resume { discardCheckpoint() }
        let savedCheckpoint: CleanerScanCheckpoint? = resume
            ? (try? Data(contentsOf: Self.checkpointURL)).flatMap { try? JSONDecoder().decode(CleanerScanCheckpoint.self, from: $0) }
            : nil
        restoring = savedCheckpoint?.completedEntries != nil
        cachedResultChanged = false
        visualChecked = 0; visualTotal = 0; coverage = nil
        scanning = true; permissionDelayed = false; checked = 0; total = 0; skipped = 0; hasResult = false; entries = []; gallery = []; protectedIDs = []; comparing = false; visualLimited = false; visualSkipped = 0
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.scanning = false; self.restoring = false; self.awaitingPermission = false; self.comparing = false; self.task = nil }
            #if DEBUG && targetEnvironment(simulator)
            if self.demo {
                if ProcessInfo.processInfo.arguments.contains("--cleaner-fixture-slow") {
                    self.total = 120
                    for i in 1...120 {
                        guard !Task.isCancelled else { return }
                        self.checked = i
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                }
                self.runFixture()
                return
            }
            #endif
            var permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if permission == .notDetermined {
                self.awaitingPermission = true
                // Ask iOS once, then observe its actual authorization state. A
                // missing framework callback must not trap the UI in an eternal scan.
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.permissionDelayed, !self.scanning, !self.hasResult else { return }
                        if status == .authorized || status == .limited { self.start() }
                        else if status != .notDetermined { self.access = .denied; self.permissionDelayed = false }
                    }
                }
                for _ in 0..<180 {
                    guard !Task.isCancelled else { return }
                    permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    if permission != .notDetermined { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard !Task.isCancelled else { return }
                self.awaitingPermission = false
                if permission == .notDetermined {
                    self.access = .notRequested
                    self.permissionDelayed = true
                    return
                }
            }
            guard !Task.isCancelled else { return }
            guard permission == .authorized || permission == .limited else { self.access = .denied; return }
            self.access = permission == .limited ? .limited : .granted
            let fetched = PHAsset.fetchAssets(with: nil)
            var result: [PHAsset] = []
            result.reserveCapacity(fetched.count)
            for index in 0..<fetched.count {
                guard !Task.isCancelled else { return }
                result.append(fetched.object(at: index))
                if index % 128 == 0 { await Task.yield() }
            }
            // Stable ordering across process launches, even for photos with the
            // same creation date.
            result.sort { $0.localIdentifier < $1.localIdentifier }
            self.total = result.count

            // Validate the ordered snapshot before reusing local work. No
            // inaccessible or modified photo may inherit an old fingerprint.
            let signature = await Self.snapshotSignature(result, permission: permission)
            guard !Task.isCancelled else { return }
            if let saved = savedCheckpoint, saved.version == CleanerScanCheckpoint.schemaVersion,
               let finished = saved.completedEntries {
                // A completed scan is a saved dashboard, not a new scan. Check
                // only current authorized metadata, remove stale suggestions and
                // keep valid results; a library change never forces a full rescan.
                var restored = saved
                let current = Dictionary(result.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
                func stillValid(_ id: String, _ modified: Date?) -> Bool {
                    guard let asset = current[id], !asset.isHidden else { return false }
                    return asset.modificationDate == modified
                }
                restored.gallery = saved.gallery.filter { stillValid($0.id, $0.modified) }
                restored.completedEntries = finished.filter { item in
                    guard stillValid(item.id, item.modified), current[item.id]?.isFavorite != true else { return false }
                    if let keeper = item.keeper { return stillValid(keeper.id, keeper.modified) }
                    return true
                }
                restored.protectedIDs.formIntersection(Set(current.keys))
                restored.protectedIDs.formUnion(result.filter { $0.isFavorite || $0.isHidden }.map(\.localIdentifier))
                let priorIDs = Set(restored.gallery.map(\.id))
                var currentCoverage = saved.coverage ?? CleanerCoverage()
                currentCoverage.remove(currentCoverage.exactExpected.union(currentCoverage.videoExpected).union(currentCoverage.visualExpected).subtracting(priorIDs))
                let expected = Self.expectedCoverage(result.filter { priorIDs.contains($0.localIdentifier) })
                currentCoverage.exactExpected = expected.exactExpected
                currentCoverage.videoExpected = expected.videoExpected
                currentCoverage.visualExpected = expected.visualExpected
                currentCoverage.visualExpected.subtract(Set(restored.completedEntries?.filter { $0.category == .duplicates }.flatMap { item in [item.id] + (item.keeper.map { [$0.id] } ?? []) } ?? []))
                // Older completed checkpoints discarded all hash evidence.
                // Keep their valid suggestions but do not claim verification.
                restored.coverage = currentCoverage
                restored.fingerprints = saved.fingerprints.filter { stillValid($0.id, $0.modified) }
                self.coverage = currentCoverage
                self.cachedResultChanged = saved.signature != signature
                self.checked = min(saved.nextIndex, result.count); self.skipped = saved.skipped
                self.checkpoint = restored
                self.entries = restored.completedEntries ?? []
                self.gallery = restored.gallery; self.protectedIDs = restored.protectedIDs
                self.visualLimited = restored.visualLimited; self.visualSkipped = restored.visualSkipped
                self.hasResult = true
                self.persistCheckpoint(force: true)
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--cleaner-real-slow") {
                    self.realResumeEvidence = "completed:\(saved.nextIndex)"
                }
                #endif
                return
            }
            if let saved = savedCheckpoint, saved.version == CleanerScanCheckpoint.schemaVersion,
               saved.signature == signature, (0...result.count).contains(saved.nextIndex) {
                self.checkpoint = saved
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--cleaner-real-slow") {
                    self.realResumeEvidence = "resumed:\(saved.nextIndex)"
                }
                #endif
            } else {
                self.discardCheckpoint()
                self.checkpoint = CleanerScanCheckpoint(signature: signature)
            }
            self.restoring = false
            guard var scan = self.checkpoint else { return }
            if scan.coverage == nil {
                scan.coverage = Self.expectedCoverage(result)
                scan.coverage?.exactVerified.formUnion(scan.fingerprints.filter { !$0.digest.isEmpty && $0.bytes > 0 }.map(\.id))
                let videos = scan.coverage?.videoExpected ?? []
                scan.coverage?.videoVerified.formUnion(scan.gallery.filter { videos.contains($0.id) && ($0.bytes ?? 0) > 0 }.map(\.id))
            }
            self.checked = scan.nextIndex
            self.skipped = scan.skipped
            // Small, bounded batches overlap local PhotoKit requests rather than
            // waiting on every file sequentially. Results are applied in order
            // and published once per batch to avoid thousands of SwiftUI redraws.
            var lastProgressUpdate = Date.distantPast
            while scan.nextIndex < result.count {
                guard !Task.isCancelled else { return }
                guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else {
                    self.discardCheckpoint(); self.access = .notRequested; return
                }
                let upper = min(scan.nextIndex + 4, result.count)
                let batch = (scan.nextIndex..<upper).map { ($0, result[$0]) }
                let deltas = await withTaskGroup(of: CleanerScanDelta.self, returning: [CleanerScanDelta].self) { group in
                    for (index, asset) in batch {
                        group.addTask { await Self.scanAsset(asset, index: index) }
                    }
                    var values: [CleanerScanDelta] = []
                    for await delta in group { values.append(delta) }
                    return values.sorted { $0.index < $1.index }
                }
                guard !Task.isCancelled else { return }
                for delta in deltas {
                    if let item = delta.entry { scan.entries.append(item) }
                    if let item = delta.fingerprint { scan.fingerprints.append(item) }
                    if let item = delta.gallery { scan.gallery.append(item) }
                    if let id = delta.protectedID { scan.protectedIDs.insert(id) }
                    if delta.skipped { scan.skipped += 1 }
                    if let fp = delta.fingerprint, !fp.digest.isEmpty, fp.bytes > 0 { scan.coverage?.exactVerified.insert(fp.id) }
                    if let item = delta.gallery, let size = item.bytes, size > 0,
                       scan.coverage?.videoExpected.contains(item.id) == true { scan.coverage?.videoVerified.insert(item.id) }
                }
                scan.nextIndex = upper
                self.checkpoint = scan
                if upper == result.count || Date().timeIntervalSince(lastProgressUpdate) >= 0.12 {
                    self.checked = upper; self.skipped = scan.skipped
                    lastProgressUpdate = Date()
                }
                self.persistCheckpoint()
                #if DEBUG && targetEnvironment(simulator)
                if upper < result.count && ProcessInfo.processInfo.arguments.contains("--cleaner-real-slow") {
                    try? await Task.sleep(for: .seconds(25))
                }
                #endif
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            self.checked = result.count; self.skipped = scan.skipped
            self.persistCheckpoint(force: true)
            let exact = CleanerLogic.duplicates(scan.fingerprints)
            self.comparing = true
            self.coverage = scan.coverage
            let similar = await self.visualSuggestions(scan.fingerprints, exact: exact)
            scan.coverage = self.coverage
            guard !Task.isCancelled else { return }
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else {
                self.discardCheckpoint(); self.access = .notRequested; return
            }
            let finished = scan.entries + exact + similar
            let bytes = Dictionary(scan.fingerprints.filter { $0.bytes > 0 }.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            let known = Dictionary(scan.entries.compactMap { item in item.bytes.map { (item.id, $0) } },
                                   uniquingKeysWith: { first, _ in first })
            scan.gallery = scan.gallery.map { item in
                CleanerEntry(id: item.id, category: .gallery, bytes: bytes[item.id] ?? known[item.id] ?? item.bytes, created: item.created,
                    modified: item.modified, keeper: nil)
            }.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            scan.protectedIDs.formUnion(finished.compactMap { $0.keeper?.id })
            scan.completedEntries = finished
            scan.visualLimited = self.visualLimited; scan.visualSkipped = self.visualSkipped
            // Keep compact hashes for cross-library exact duplicate verification.
            // No image, OCR data or Vision feature observations are persisted.
            scan.entries = []
            self.checkpoint = scan
            self.entries = finished; self.gallery = scan.gallery; self.protectedIDs = scan.protectedIDs
            self.hasResult = true
            self.persistCheckpoint(force: true)
        }
    }

    private static func expectedCoverage(_ assets: [PHAsset]) -> CleanerCoverage {
        var result = CleanerCoverage()
        for asset in assets where !asset.isHidden {
            if asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive) {
                result.exactExpected.insert(asset.localIdentifier)
                result.visualExpected.insert(asset.localIdentifier)
            } else if asset.mediaType == .video && !asset.isFavorite {
                result.videoExpected.insert(asset.localIdentifier)
            }
        }
        return result
    }

    // Recheck local-only originals in short windows without discarding findings.
    // On the next invocation remaining IDs are different, even after relaunch.
    func continueComparison() {
        guard !demo, !scanning, checkpoint?.completedEntries != nil,
              coverage?.hasMoreWork == true else { return }
        scanning = true; rechecking = true; comparing = false
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.scanning = false; self.rechecking = false; self.comparing = false
                self.task = nil; self.persistCheckpoint(force: true)
            }
            let started = Date()
            let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard permission == .authorized || permission == .limited else { return }
            while let progress = self.coverage, let saved = self.checkpoint,
                  CleanerCoverage.shouldContinue(previous: nil, current: progress,
                    elapsed: Date().timeIntervalSince(started),
                    active: UIApplication.shared.applicationState == .active,
                    thermalOK: ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair,
                    cancelled: Task.isCancelled),
                  PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission {
                self.comparing = false
                await self.continueComparisonWindow(saved: saved, progress: progress, permission: permission)
                self.persistCheckpoint(force: true)
                guard let next = self.coverage,
                      CleanerCoverage.shouldContinue(previous: progress, current: next,
                        elapsed: Date().timeIntervalSince(started),
                        active: UIApplication.shared.applicationState == .active,
                        thermalOK: ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair,
                        cancelled: Task.isCancelled) else { break }
                await Task.yield()
            }
        }
    }

    private func continueComparisonWindow(saved: CleanerScanCheckpoint, progress initial: CleanerCoverage,
                                          permission: PHAuthorizationStatus) async {
        var scan = saved
        var progress = initial
        let retry = progress.retryOriginalIDs(limit: 48)
        self.visualChecked = 0; self.visualTotal = retry.count
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: retry, options: nil)
        let current = Dictionary((0..<fetched.count).map { let a = fetched.object(at: $0); return (a.localIdentifier, a) }, uniquingKeysWith: { first, _ in first })
        let knownGallery = Dictionary(scan.gallery.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var hashes = Dictionary(scan.fingerprints.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let started = Date()
        var offset = 0
        while offset < retry.count {
            guard !Task.isCancelled, PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else { return }
            let upper = min(offset + 4, retry.count)
            let batch = Array(retry[offset..<upper])
            let deltas = await withTaskGroup(of: CleanerScanDelta.self, returning: [CleanerScanDelta].self) { group in
                for (index, id) in batch.enumerated() {
                    guard let asset = current[id], !asset.isHidden, let old = knownGallery[id], old.modified == asset.modificationDate else { continue }
                    group.addTask { await Self.scanAsset(asset, index: index) }
                }
                var result: [CleanerScanDelta] = []
                for await delta in group { result.append(delta) }
                return result
            }
            guard !Task.isCancelled, PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else { return }
            var measured: [String: Int64] = [:]
            for delta in deltas {
                if let fp = delta.fingerprint {
                    hashes[fp.id] = fp
                    if !fp.digest.isEmpty && fp.bytes > 0 { progress.exactVerified.insert(fp.id) }
                    if fp.bytes > 0 { measured[fp.id] = fp.bytes }
                }
                if let item = delta.gallery, let bytes = item.bytes, bytes > 0 {
                    if progress.videoExpected.contains(item.id) { progress.videoVerified.insert(item.id) }
                    measured[item.id] = bytes
                }
                if let item = delta.entry, item.category == .videos, !self.entries.contains(where: { $0.id == item.id && $0.category == .videos }) { self.entries.append(item) }
            }
            if !measured.isEmpty {
                // A 15k library must not write its entire checkpoint for each
                // measured original. Batch publication and throttled checkpoint
                // writes below preserve progress without redundant forced I/O.
                scan.gallery = scan.gallery.map { item in measured[item.id].map { item.withBytes($0) } ?? item }
                self.gallery = scan.gallery
                self.entries = self.entries.map { item in measured[item.id].map { item.withBytes($0) } ?? item }
            }
            progress.originalRetried.formUnion(batch)
            offset = upper; self.visualChecked = offset
            scan.fingerprints = Array(hashes.values); scan.coverage = progress
            scan.completedEntries = self.entries
            self.coverage = progress; self.checkpoint = scan; self.persistCheckpoint()
            if Date().timeIntervalSince(started) >= 45 ||
                ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical { break }
            await Task.yield()
        }

        // Keep pre-upgrade exact pairs unless newly verified hashes replace
        // them; never discard an existing keeper or merge contradictory pairs.
        let newExact = CleanerLogic.duplicates(Array(hashes.values))
        let existingExact = self.entries.filter { $0.category == .duplicates }
        let oldExactCandidates = Set(existingExact.map(\.id))
        let oldExactKeepers = Set(existingExact.compactMap { $0.keeper?.id })
        let extraExact = newExact.filter {
            !oldExactCandidates.contains($0.id) && !oldExactKeepers.contains($0.id) &&
            !oldExactCandidates.contains($0.keeper?.id ?? "")
        }
        let allExact = existingExact + extraExact
        let exactIDs = Set(allExact.map(\.id) + allExact.compactMap { $0.keeper?.id })
        self.entries.removeAll { $0.category == .similar && (exactIDs.contains($0.id) || exactIDs.contains($0.keeper?.id ?? "")) }
        self.entries.append(contentsOf: extraExact)
        self.protectedIDs.formUnion(self.entries.compactMap { $0.keeper?.id })
        scan.completedEntries = self.entries; scan.protectedIDs = self.protectedIDs
        self.checkpoint = scan; self.persistCheckpoint(force: true)

        guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
              ProcessInfo.processInfo.thermalState != .serious, ProcessInfo.processInfo.thermalState != .critical else { return }
        // Older caches have no fingerprint for each photo. Local metadata
        // is sufficient to request a thumbnail, but never to prove exactness.
        let visualIDs = progress.visualExpected.subtracting(progress.visualAttempted)
        let visualAssets = PHAsset.fetchAssets(withLocalIdentifiers: Array(visualIDs), options: nil)
        var visualPhotos: [CleanerFingerprint] = []
        for index in 0..<visualAssets.count {
            let asset = visualAssets.object(at: index), id = asset.localIdentifier
            guard !asset.isHidden, let old = knownGallery[id], old.modified == asset.modificationDate else { continue }
            visualPhotos.append(hashes[id] ?? CleanerFingerprint(id: id, digest: "", bytes: old.bytes ?? 0, created: old.created, modified: old.modified, favorite: asset.isFavorite))
        }
        let existingSimilar = self.entries.filter { $0.category == .similar }
        progress.visualAttempted.formUnion(visualIDs.subtracting(Set(visualPhotos.map(\.id))))
        self.coverage = progress
        self.comparing = true
        // Exclude previously suggested and protected pairs, preventing
        // cross-window keeper chains. The coverage stays visibly partial.
        let similar = await self.visualSuggestions(visualPhotos, exact: allExact + existingSimilar, limit: 300, timeBudget: 90)
        guard !Task.isCancelled, PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else { return }
        self.entries.append(contentsOf: similar)
        self.protectedIDs.formUnion(self.entries.compactMap { $0.keeper?.id })
        scan.coverage = self.coverage; scan.fingerprints = Array(hashes.values); scan.gallery = self.gallery
        scan.completedEntries = self.entries; scan.protectedIDs = self.protectedIDs
        scan.visualLimited = self.visualLimited; scan.visualSkipped = self.visualSkipped
        self.checkpoint = scan
    }

    private static func snapshotSignature(_ result: [PHAsset], permission: PHAuthorizationStatus) async -> String {
        var hash = SHA256()
        hash.update(data: Data("\(permission.rawValue):\(result.count)".utf8))
        for index in 0..<result.count {
            guard !Task.isCancelled else { return "" }
            let a = result[index]
            let data = "\(a.localIdentifier)|\(a.modificationDate?.timeIntervalSince1970 ?? -1)|\(a.isFavorite)|\(a.isHidden)|\(a.mediaType.rawValue)|\(a.mediaSubtypes.rawValue)|\(a.pixelWidth)x\(a.pixelHeight)\n"
            hash.update(data: Data(data.utf8))
            if index % 128 == 0 { await Task.yield() }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func scanAsset(_ asset: PHAsset, index: Int) async -> CleanerScanDelta {
        var delta = CleanerScanDelta(index: index)
        guard !Task.isCancelled, !asset.isHidden else { return delta }
        if asset.mediaType == .image {
            delta.gallery = entry(asset, .gallery, bytes: nil)
            if asset.isFavorite { delta.protectedID = asset.localIdentifier }
        }
        if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot) {
            let resources = PHAssetResource.assetResources(for: asset)
            let value: (String, Int64)?
            if let resource = resources.first(where: { $0.type == .photo }), resources.count == 1 {
                value = await digest(resource)
            } else { value = nil }
            var bytes = value?.1
            if bytes == nil { bytes = await assetBytes(asset, allowNetwork: false) }
            if !asset.isFavorite { delta.entry = entry(asset, .screenshots, bytes: bytes) }
            // Screenshots participate in duplicate/visual comparison too. Only
            // complete, single-resource originals are eligible for exact matches.
            let exact = resources.count == 1 && resources.first?.type == .photo
            delta.fingerprint = CleanerFingerprint(id: asset.localIdentifier,
                digest: exact ? (value?.0 ?? "") : "", bytes: bytes ?? 0,
                created: asset.creationDate, modified: asset.modificationDate, favorite: asset.isFavorite)
            delta.skipped = value == nil || !exact
        } else if asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive) {
            let resources = PHAssetResource.assetResources(for: asset)
            if resources.count == 1, let resource = resources.first, resource.type == .photo,
               let (hash, bytes) = await digest(resource) {
                delta.fingerprint = CleanerFingerprint(id: asset.localIdentifier, digest: hash, bytes: bytes,
                    created: asset.creationDate, modified: asset.modificationDate, favorite: asset.isFavorite)
            } else {
                delta.skipped = true
                // iCloud-optimized and edited photos may still have thumbnails.
                // No digest and no byte size: never classify them as exact copies.
                let bytes = await assetBytes(asset, allowNetwork: false)
                delta.fingerprint = CleanerFingerprint(id: asset.localIdentifier, digest: "", bytes: bytes ?? 0,
                    created: asset.creationDate, modified: asset.modificationDate, favorite: asset.isFavorite)
            }
        } else if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive) {
            delta.gallery = entry(asset, .gallery, bytes: await assetBytes(asset, allowNetwork: false))
        } else if asset.mediaType == .video {
            let bytes = await assetBytes(asset, allowNetwork: false)
            delta.gallery = entry(asset, .gallery, bytes: bytes)
            if asset.isFavorite { delta.protectedID = asset.localIdentifier }
            else if let bytes, bytes >= CleanerLogic.largeVideoBytes { delta.entry = entry(asset, .videos, bytes: bytes) }
            else if bytes == nil { delta.skipped = true }
        }
        return delta
    }

    private func visualSuggestions(_ photos: [CleanerFingerprint], exact: [CleanerEntry], limit: Int = CleanerLogic.visualLimit, timeBudget: TimeInterval? = nil) async -> [CleanerEntry] {
        let excluded = Set(exact.map(\.id) + exact.compactMap { $0.keeper?.id })
        let eligible = photos.filter { !excluded.contains($0.id) }.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            if $0.created != $1.created { return ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            return $0.id < $1.id
        }
        visualLimited = eligible.count > limit
        let bounded = Array(eligible.prefix(limit))
        if bounded.isEmpty {
            coverage?.visualAttempted.formUnion(excluded)
            coverage?.visualExpected.subtract(Set(exact.filter { $0.category == .duplicates }.flatMap { item in [item.id] + (item.keeper.map { [$0.id] } ?? []) }))
            return []
        }
        var windowAttempted = Set<String>(), windowVerified = Set<String>()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: bounded.map(\.id), options: nil)
        let metadata = Dictionary(uniqueKeysWithValues: bounded.map { ($0.id, $0) })
        visualTotal = assets.count; visualChecked = 0
        var candidates: [CleanerVisualCandidate] = []
        var observations: [String: VNFeaturePrintObservation] = [:]
        var offset = 0
        var consecutiveTimedOutBatches = 0
        let windowStarted = Date()
        while offset < assets.count {
            guard !Task.isCancelled else { return [] }
            let upper = min(offset + 4, assets.count)
            let batch = (offset..<upper).map { assets.object(at: $0) }
            let batchStarted = Date()
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("visual-batch-start:\(offset)/\(assets.count)")
            #endif
            let results = await withTaskGroup(of: CleanerVisualDelta?.self, returning: [CleanerVisualDelta].self) { group in
                for asset in batch {
                    guard let photo = metadata[asset.localIdentifier],
                          photo.modified == asset.modificationDate, !asset.isHidden else { continue }
                    group.addTask { await Self.makeVisualCandidate(asset, photo: photo) }
                }
                var found: [CleanerVisualDelta] = []
                for await delta in group {
                    if let delta { found.append(delta) }
                }
                return found
            }
            guard !Task.isCancelled else { return [] }
            visualSkipped += batch.count - results.count
            windowAttempted.formUnion(batch.map(\.localIdentifier))
            windowVerified.formUnion(results.map { $0.candidate.photo.id })
            for result in results {
                candidates.append(result.candidate)
                observations[result.candidate.photo.id] = result.observation
            }
            offset = upper; visualChecked = upper
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("visual-batch-done:\(offset) results:\(results.count)")
            #endif
            if results.isEmpty && Date().timeIntervalSince(batchStarted) >= 29 {
                consecutiveTimedOutBatches += 1
            } else { consecutiveTimedOutBatches = 0 }
            // A stalled native Vision worker must not leave the user waiting
            // through hundreds of batches. Unverified items remain unverified.
            let thermalStop = timeBudget != nil && (ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical)
            if consecutiveTimedOutBatches >= 2 || thermalStop || (timeBudget.map { Date().timeIntervalSince(windowStarted) >= $0 } ?? false) {
                visualSkipped += assets.count - offset
                break
            }
            await Task.yield()
        }
        visualSkipped += max(0, bounded.count - assets.count)
        guard !Task.isCancelled else { return [] }
        let finalCandidates = candidates, finalObservations = observations
        let suggestions = await Task.detached(priority: .utility) {
            CleanerLogic.similar(finalCandidates, exact: exact) { a, b in
                guard let first = finalObservations[a], let second = finalObservations[b] else { return nil }
                return CleanerVisualMatcher.distance(first, second)
            }
        }.value
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-real-simulator") {
            // Identify the synthetic yellow-circle/blue-corner scene from its
            // actual PhotoKit thumbnails, not merely a nonzero similar count.
            let grids = Dictionary(uniqueKeysWithValues: finalCandidates.map { ($0.photo.id, $0.colorGrid) })
            func matchesFixture(_ colors: [UInt8]) -> Bool {
                var yellow = 0, blue = 0
                for i in stride(from: 0, to: colors.count, by: 3) {
                    let r = colors[i], g = colors[i + 1], b = colors[i + 2]
                    if r > 180 && g > 130 && b < 100 { yellow += 1 }
                    if r < 60 && g < 100 && b > 120 { blue += 1 }
                }
                return yellow > 90 && blue > 90
            }
            let valid = suggestions.allSatisfy { item in
                guard let first = grids[item.id], let keeper = item.keeper, let second = grids[keeper.id] else { return false }
                return CleanerLogic.visualColorCompatible(first, second)
            }
            let foundFixture = suggestions.contains { item in
                guard let first = grids[item.id], let keeper = item.keeper, let second = grids[keeper.id] else { return false }
                return matchesFixture(first) && matchesFixture(second)
            }
            realPhotoQAEvidence = "near-fixture:\(foundFixture ? "yes" : "no")|all-color-gates:\(valid ? "yes" : "no")"
            print("[PHOTO-VISION-QA] eligible=\(bounded.count) candidates=\(finalCandidates.count) skipped=\(visualSkipped) suggestions=\(suggestions.count) fixture=\(foundFixture)")
        }
        #endif
        guard !Task.isCancelled else { return [] }
        coverage?.visualAttempted.formUnion(windowAttempted)
        let availableIDs = Set((0..<assets.count).map { assets.object(at: $0).localIdentifier })
        coverage?.visualAttempted.formUnion(Set(bounded.map(\.id)).subtracting(availableIDs))
        coverage?.visualAttempted.formUnion(excluded)
        coverage?.visualVerified.formUnion(windowVerified)
        coverage?.visualExpected.subtract(Set(exact.filter { $0.category == .duplicates }.flatMap { item in [item.id] + (item.keeper.map { [$0.id] } ?? []) }))
        coverage?.visualWindows += 1
        return suggestions
    }

    private nonisolated static func makeVisualCandidate(_ asset: PHAsset, photo: CleanerFingerprint) async -> CleanerVisualDelta? {
        guard !Task.isCancelled else { return nil }
        var thumbnail = await localThumbnail(asset, allowNetwork: false)
        #if DEBUG && targetEnvironment(simulator)
        CleanerStageQA.record("visual-local-thumbnail:\(thumbnail != nil)")
        #endif
        // A small verified local original is an alternative when PhotoKit's
        // thumbnail cache is unavailable. Never download an original for matching.
        if thumbnail == nil, !Task.isCancelled, photo.bytes > 0, photo.bytes <= 4_000_000 {
            thumbnail = await smallLocalOriginalThumbnail(asset)
        }
        guard !Task.isCancelled, let image = thumbnail, let cg = image.cgImage else { return nil }
        let orientation: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: orientation = .up
        case .down: orientation = .down
        case .left: orientation = .left
        case .right: orientation = .right
        case .upMirrored: orientation = .upMirrored
        case .downMirrored: orientation = .downMirrored
        case .leftMirrored: orientation = .leftMirrored
        case .rightMirrored: orientation = .rightMirrored
        @unknown default: orientation = .up
        }
        let width = max(1, asset.pixelWidth), height = max(1, asset.pixelHeight)
        #if DEBUG && targetEnvironment(simulator)
        CleanerStageQA.record("visual-image-ready")
        #endif
        return await withCheckedContinuation { continuation in
            let once = CleanerTimedResult(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) {
                if once.complete(nil) {
                    #if DEBUG && targetEnvironment(simulator)
                    CleanerStageQA.record("visual-worker-timeout")
                    #endif
                }
            }
            cleanerVisionQueue.async {
                guard once.isPending else { return }
                #if DEBUG && targetEnvironment(simulator)
                CleanerStageQA.record("visual-worker-start")
                #endif
                guard let hash = CleanerVisualMatcher.hash(cg),
                      let colors = CleanerVisualMatcher.colorGrid(cg) else { once.complete(nil); return }
                #if DEBUG && targetEnvironment(simulator)
                CleanerStageQA.record("visual-pixels-ready")
                #endif
                guard let feature = CleanerVisualMatcher.observation(cg, orientation: orientation) else { once.complete(nil); return }
                #if DEBUG && targetEnvironment(simulator)
                CleanerStageQA.record("visual-feature-ready")
                #endif
                once.complete(CleanerVisualDelta(candidate: CleanerVisualCandidate(photo: photo,
                    pixels: Int64(width) * Int64(height), aspect: Double(width) / Double(height),
                    hash: hash, colorGrid: colors), observation: feature))
            }
        }
    }

    fileprivate nonisolated static func localThumbnail(_ asset: PHAsset, allowNetwork: Bool, side: CGFloat = 256) async -> UIImage? {
        // PhotoKit IPC can block even before an asynchronous request returns.
        // Keep both the request and its deadline independent of the UI actor.
        return await withCheckedContinuation { continuation in
            let once = CleanerImageResult(continuation)
            let deadline = DispatchTime.now() + (side > 512 ? (allowNetwork ? 12.0 : 4.0) : (allowNetwork ? 4.0 : 2.0))
            let queue = DispatchQueue.global(qos: .utility)
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHImageRequestOptions()
                options.deliveryMode = side > 512 ? .highQualityFormat : .opportunistic
                options.resizeMode = side > 512 ? .exact : .fast
                options.isNetworkAccessAllowed = allowNetwork
                let manager = PHImageManager.default()
                let request = manager.requestImage(for: asset, targetSize: CGSize(width: side, height: side),
                    contentMode: .aspectFit, options: options) { value, info in
                    if let image = value, let cg = image.cgImage, cg.width >= 64, cg.height >= 64 {
                        once.remember(image)
                        if info?[PHImageResultIsDegradedKey] as? Bool != true { once.complete(image) }
                    }
                    if info?[PHImageCancelledKey] as? Bool == true || info?[PHImageErrorKey] != nil {
                        once.complete(nil)
                    }
                }
                queue.asyncAfter(deadline: deadline) { manager.cancelImageRequest(request) }
            }
        }
    }

    fileprivate nonisolated static func smallLocalOriginalThumbnail(_ asset: PHAsset, side: Int = 256) async -> UIImage? {
        return await withCheckedContinuation { continuation in
            let once = CleanerImageResult(continuation)
            let queue = DispatchQueue.global(qos: .utility)
            let deadline = DispatchTime.now() + (side > 512 ? 12.0 : 3.0)
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHImageRequestOptions()
                options.version = .original
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = false
                let manager = PHImageManager.default()
                let request = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                    guard info?[PHImageCancelledKey] as? Bool != true, info?[PHImageErrorKey] == nil,
                          let data, data.count <= (side > 512 ? 24_000_000 : 4_000_000),
                          let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: side
                          ] as CFDictionary),
                          cg.width >= 64, cg.height >= 64 else { once.complete(nil); return }
                    once.complete(UIImage(cgImage: cg))
                }
                queue.asyncAfter(deadline: deadline) { manager.cancelImageRequest(request) }
            }
        }
    }

    func stop() { task?.cancel(); persistCheckpoint(force: true) }

    fileprivate nonisolated static func entry(_ asset: PHAsset, _ category: CleanerCategory, bytes: Int64?) -> CleanerEntry {
        CleanerEntry(id: asset.localIdentifier, category: category, bytes: bytes, created: asset.creationDate,
            modified: asset.modificationDate, keeper: nil)
    }

    private nonisolated static func digest(_ resource: PHAssetResource) async -> (String, Int64)? {
        let accumulator = CleanerDigestAccumulator()
        return await withCheckedContinuation { continuation in
            let once = CleanerTimedResult(continuation)
            let queue = DispatchQueue.global(qos: .utility)
            let deadline = DispatchTime.now() + 8.0
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHAssetResourceRequestOptions()
                options.isNetworkAccessAllowed = false
                let manager = PHAssetResourceManager.default()
                let request = manager.requestData(for: resource, options: options,
                    dataReceivedHandler: { accumulator.append($0) },
                    completionHandler: { error in once.complete(error == nil ? accumulator.finish() : nil) })
                queue.asyncAfter(deadline: deadline) { manager.cancelDataRequest(request) }
            }
        }
    }

    // Only public Photos APIs, never undocumented fileSize KVC. For iOS 26,
    // measure the original resource or exact original rendition. A cloud-only
    // original is not downloaded unless the user explicitly enables it.
    fileprivate nonisolated static func assetBytes(_ asset: PHAsset, allowNetwork: Bool) async -> Int64? {
        guard !Task.isCancelled else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return nil }
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let sizes = resources.compactMap { $0.dataSize }.filter { $0 > 0 }
            if sizes.count == resources.count {
                return sizes.reduce(Int64(0)) { $0.addingReportingOverflow(Int64($1)).overflow ? Int64.max : $0 + Int64($1) }
            }
        }
        #endif
        if asset.mediaType == .video && resources.count == 1 {
            if let size = await videoBytes(asset, allowNetwork: allowNetwork), size > 0 { return size }
        }
        // Request local originals directly. This handles screenshots whose
        // earlier hashing failed without inventing a compressed preview size.
        if resources.count == 1, asset.mediaType == .image, resources.first?.type == .photo {
            #if DEBUG && targetEnvironment(simulator)
            let skipRendition = ProcessInfo.processInfo.arguments.contains("--cleaner-qa-force-resource-size")
            #else
            let skipRendition = false
            #endif
            if !skipRendition, let size = await imageDataBytes(asset, allowNetwork: false) { return size }
            // The original rendition can be unavailable even when the underlying
            // resource is local. Always try the public resource stream before
            // calling the size unknown; the same opt-in controls network access.
        }
        var total: Int64 = 0
        for resource in resources {
            guard !Task.isCancelled else { return nil }
            guard let size = await resourceBytes(resource, allowNetwork: allowNetwork), size > 0 else { return nil }
            let (next, overflow) = total.addingReportingOverflow(size)
            total = overflow ? Int64.max : next
        }
        return total > 0 ? total : nil
    }

    private nonisolated static func imageDataBytes(_ asset: PHAsset, allowNetwork: Bool) async -> Int64? {
        await withCheckedContinuation { continuation in
            let once = CleanerTimedResult(continuation)
            let queue = DispatchQueue.global(qos: .utility)
            let deadline = DispatchTime.now() + (allowNetwork ? 30.0 : 3.0)
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHImageRequestOptions()
                options.version = .original; options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = allowNetwork
                let manager = PHImageManager.default()
                let request = manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                    if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                    guard info?[PHImageCancelledKey] as? Bool != true, info?[PHImageErrorKey] == nil,
                          let data, !data.isEmpty else { _ = once.complete(nil); return }
                    _ = once.complete(Int64(data.count))
                }
                queue.asyncAfter(deadline: deadline) { manager.cancelImageRequest(request) }
            }
        }
    }

    private nonisolated static func resourceBytes(_ resource: PHAssetResource, allowNetwork: Bool) async -> Int64? {
        await withCheckedContinuation { continuation in
            let once = CleanerTimedResult(continuation)
            let accumulator = CleanerSizeAccumulator()
            let queue = DispatchQueue.global(qos: .utility)
            let deadline = DispatchTime.now() + (allowNetwork ? 120.0 : 5.0)
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = allowNetwork
                let manager = PHAssetResourceManager.default()
                let request = manager.requestData(for: resource, options: options, dataReceivedHandler: { accumulator.append($0) },
                    completionHandler: { error in _ = once.complete(error == nil ? accumulator.finish() : nil) })
                queue.asyncAfter(deadline: deadline) { manager.cancelDataRequest(request) }
            }
        }
    }

    fileprivate nonisolated static func measuredSizes(_ items: [CleanerEntry], allowNetwork: Bool) async -> [String: Int64] {
        let missing = items.filter { $0.bytes == nil }
        guard !missing.isEmpty, !Task.isCancelled else { return [:] }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missing.map(\.id), options: nil)
        let expected = Dictionary(missing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: Int64] = [:]
        for start in stride(from: 0, to: fetched.count, by: 4) {
            guard !Task.isCancelled else { break }
            let batch = (start..<min(start + 4, fetched.count)).map { fetched.object(at: $0) }
            let values = await withTaskGroup(of: (String, Int64?).self) { group in
                for asset in batch where !asset.isHidden && expected[asset.localIdentifier]?.modified == asset.modificationDate {
                    group.addTask { (asset.localIdentifier, await assetBytes(asset, allowNetwork: allowNetwork)) }
                }
                var values: [(String, Int64?)] = []
                for await value in group { values.append(value) }
                return values
            }
            for (id, value) in values { if let value { result[id] = value } }
        }
        return result
    }

    private nonisolated static func videoBytes(_ asset: PHAsset, allowNetwork: Bool) async -> Int64? {
        return await withCheckedContinuation { continuation in
            let once = CleanerTimedResult(continuation)
            let queue = DispatchQueue.global(qos: .utility)
            let deadline = DispatchTime.now() + (allowNetwork ? 60.0 : 5.0)
            queue.asyncAfter(deadline: deadline) { _ = once.complete(nil) }
            queue.async {
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = allowNetwork
                options.version = .original
                let manager = PHImageManager.default()
                let request = manager.requestAVAsset(forVideo: asset, options: options) { item, _, _ in
                    let size = (item as? AVURLAsset).flatMap { try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
                    once.complete(size.map(Int64.init))
                }
                queue.asyncAfter(deadline: deadline) { manager.cancelImageRequest(request) }
            }
        }
    }

    func applyMeasuredSizes(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        entries = entries.map { item in sizes[item.id].map { item.withBytes($0) } ?? item }
        gallery = gallery.map { item in sizes[item.id].map { item.withBytes($0) } ?? item }
        if var saved = checkpoint, saved.completedEntries != nil {
            saved.completedEntries = entries; saved.gallery = gallery; checkpoint = saved
            persistCheckpoint(force: true)
        }
    }

    func remove(_ items: [CleanerEntry]) async throws {
        guard !items.isEmpty, items.allSatisfy({ !protectedIDs.contains($0.id) }) else { throw CleanerError.changed }
        #if DEBUG && targetEnvironment(simulator)
        if demo {
            if ProcessInfo.processInfo.arguments.contains("--cleaner-fixture-deny-delete") { throw CleanerError.simulated }
            let removed = Set(items.map(\.id))
            entries.removeAll { removed.contains($0.id) || $0.keeper.map { removed.contains($0.id) } == true }
            gallery.removeAll { removed.contains($0.id) }
            return
        }
        #endif
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { throw CleanerError.unavailable }
        let identifiers = Set(items.map(\.id) + items.compactMap { $0.keeper?.id })
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
        var available: [String: CleanerReference] = [:], favorites = Set<String>(), toRemove: [PHAsset] = []
        let requested = Set(items.map(\.id))
        for index in 0..<assets.count {
            let asset = assets.object(at: index)
            available[asset.localIdentifier] = CleanerReference(id: asset.localIdentifier, modified: asset.modificationDate)
            if asset.isFavorite || asset.isHidden { favorites.insert(asset.localIdentifier) }
            if requested.contains(asset.localIdentifier) { toRemove.append(asset) }
        }
        guard CleanerLogic.deletionPreflight(items, available: available, favorites: favorites),
              toRemove.count == requested.count else { throw CleanerError.changed }
        // Exactly one native system change request, after explicit review.
        let toRemoveFinal = toRemove
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(toRemoveFinal as NSArray)
        }
        entries.removeAll { requested.contains($0.id) || $0.keeper.map { requested.contains($0.id) } == true }
        gallery.removeAll { requested.contains($0.id) }
        protectedIDs.subtract(requested)
        if var saved = checkpoint, saved.completedEntries != nil {
            saved.completedEntries = entries; saved.gallery = gallery; saved.protectedIDs = protectedIDs
            coverage?.remove(requested); saved.coverage = coverage
            saved.fingerprints.removeAll { requested.contains($0.id) }
            checkpoint = saved
            persistCheckpoint(force: true)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runFixture() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--cleaner-fixture-denied") { access = .denied; return }
        access = args.contains("--cleaner-fixture-limited") ? .limited : .granted
        total = 6; checked = 6; hasResult = true
        guard !args.contains("--cleaner-fixture-empty") else { return }
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        entries = [
            CleanerEntry(id: "qa-shot-1", category: .screenshots, bytes: 1_800_000, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-shot-2", category: .screenshots, bytes: 2_500_000, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-shot-3", category: .screenshots, bytes: nil, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-duplicate", category: .duplicates, bytes: 3_000_000, created: date, modified: date,
                         keeper: CleanerReference(id: "qa-keeper", modified: date)),
            CleanerEntry(id: "qa-video", category: .videos, bytes: 64_000_000, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-similar", category: .similar, bytes: 800_000, created: date, modified: date,
                         keeper: CleanerReference(id: "qa-similar-keeper", modified: date))
        ]
        gallery = entries.filter { $0.category != .videos } + [
            CleanerEntry(id: "qa-keeper", category: .gallery, bytes: 3_000_000, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-similar-keeper", category: .gallery, bytes: 800_000, created: date, modified: date, keeper: nil),
            CleanerEntry(id: "qa-ordinary", category: .gallery, bytes: nil, created: date, modified: date, keeper: nil)
        ]
        if args.contains("--cleaner-fixture-partial-coverage") {
            entries.removeAll { $0.category == .similar || $0.category == .videos || $0.category == .duplicates }
            var fixtureCoverage = CleanerCoverage()
            fixtureCoverage.exactExpected = ["qa-shot-1", "qa-shot-2"]
            fixtureCoverage.exactVerified = ["qa-shot-1"]
            fixtureCoverage.videoExpected = ["qa-video"]
            fixtureCoverage.visualExpected = ["qa-shot-1", "qa-shot-2"]
            fixtureCoverage.visualAttempted = ["qa-shot-1"]
            fixtureCoverage.visualVerified = ["qa-shot-1"]
            coverage = fixtureCoverage
        }
        protectedIDs = Set(entries.compactMap { $0.keeper?.id })
    }
    #endif
}

@MainActor
struct PhotoCleanerView: View {
    @StateObject private var model = PhotoCleanerModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var scanReduceMotion: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-qa-stable-scan") { return true }
        #endif
        return reduceMotion
    }
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var category: CleanerCategory?
    @State private var message: String?
    @State private var showSmart = false

    private func tr(_ key: String) -> String { AppLanguage.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                #if DEBUG && targetEnvironment(simulator)
                if let evidence = model.realResumeEvidence {
                    Text(verbatim: evidence).font(.system(size: 1)).lineLimit(1)
                        .accessibilityLabel(Text(verbatim: evidence))
                        .accessibilityIdentifier("cleaner-resume-evidence")
                }
                #endif
                if !model.scanning {
                    Section {
                        Button { showSmart = true } label: {
                            HStack(spacing: 13) {
                                Image(systemName: "sparkle.magnifyingglass").font(.title2.weight(.semibold))
                                    .foregroundStyle(.white).frame(width: 48, height: 48)
                                    .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 13))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(tr("Tri intelligent")).font(.headline).foregroundStyle(.primary)
                                    Text(tr("Choisissez ce que vous recherchez.")).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                            }.padding(.vertical, 4)
                        }.buttonStyle(.plain).accessibilityIdentifier("cleaner-smart")
                    }
                }
                if model.scanning {
                    Section {
                        VStack(spacing: 16) {
                            CleanerScanningIllustration(active: scenePhase == .active && !model.awaitingPermission,
                                reduceMotion: scanReduceMotion)
                            Text(tr(model.awaitingPermission ? "Accès Photos nécessaire" :
                                (model.restoring ? "Chargement des résultats…" : (model.comparing ? "Comparaison visuelle…" : "Scan en cours…"))))
                                .font(.title3.bold())
                            let done = model.comparing || model.rechecking ? model.visualChecked : model.checked
                            let total = model.comparing || model.rechecking ? model.visualTotal : model.total
                            if total > 0 && !model.restoring {
                                ProgressView(value: Double(done), total: Double(total))
                                    .tint(.blue)
                                    .animation(scanReduceMotion ? nil : .easeOut(duration: 0.18), value: done)
                                HStack {
                                    Text("\(done.formatted()) / \(total.formatted())")
                                        .monospacedDigit().foregroundStyle(.secondary)
                                        .accessibilityIdentifier("cleaner-scan-progress")
                                    Spacer()
                                    Text(Double(done) / Double(total), format: .percent.precision(.fractionLength(0)))
                                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                                }.font(.subheadline)
                            } else {
                                ProgressView().tint(.blue)
                            }
                            if model.rechecking, let coverage = model.coverage {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(tr("Doublons exacts") + " : " + "\(coverage.exactVerified.intersection(coverage.exactExpected).count) / \(coverage.exactExpected.count)")
                                    Text(tr("Vidéos lourdes") + " : " + "\(coverage.videoVerified.intersection(coverage.videoExpected).count) / \(coverage.videoExpected.count)")
                                    Text(tr("Photos similaires") + " : " + "\(coverage.visualVerified.intersection(coverage.visualExpected).count) / \(coverage.visualExpected.count)")
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("cleaner-continuing-coverage")
                            }
                            if !model.awaitingPermission && !model.restoring {
                                Text(tr("Vous pouvez quitter l’app et reprendre le scan."))
                                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                            if !model.restoring {
                                Button(tr("Mettre en pause"), role: .cancel) { model.stop() }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("cleaner-stop")
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                    }
                } else if model.access == .denied || model.permissionDelayed {
                    Section {
                        Label(tr("Accès Photos nécessaire"), systemImage: "lock")
                        Text(tr("Vous pouvez autoriser seulement certaines photos.")).foregroundStyle(.secondary)
                        Button(tr("Ouvrir les réglages")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }.accessibilityIdentifier("cleaner-settings")
                        Button(tr("Réessayer")) { model.start() }
                    }
                } else if model.hasResult {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(tr("Espace récupérable estimé")).font(.subheadline).foregroundStyle(.secondary)
                            Text(verbatim: cleanerSizeLabel(model.entries, locale: locale))
                                .font(.largeTitle.bold()).monospacedDigit()
                                .accessibilityIdentifier("cleaner-total")
                            Text(AppLanguage.format("%lld élément(s) recensé(s)", locale: locale, Int64(model.checked)))
                                .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("cleaner-checked")
                            #if DEBUG && targetEnvironment(simulator)
                            if let evidence = model.realPhotoQAEvidence {
                                Text(verbatim: evidence).font(.system(size: 1)).lineLimit(1)
                                    .accessibilityLabel(Text(verbatim: evidence))
                                    .accessibilityIdentifier("cleaner-real-pair-evidence")
                            }
                            #endif
                            if model.entries.contains(where: { $0.bytes == nil }) {
                                Text(tr("Certaines tailles sont inconnues.")).font(.caption).foregroundStyle(.secondary)
                            }
                            if [.duplicates, .videos, .similar].contains(where: { model.verificationStatus($0) != .verified }) {
                                Text(tr("Vérification partielle")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            }
                            Text(tr("Les tailles connues ne garantissent pas la place libérée immédiatement."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 7)
                    }
                    if model.access == .limited {
                        Section { Label(tr("Accès limité aux photos autorisées"), systemImage: "lock").foregroundStyle(.secondary) }
                    }
                    Section {
                        ForEach(CleanerCategory.allCases) { group in
                            let count = group == .gallery ? model.gallery.count : model.entries.filter { $0.category == group }.count
                            Button { category = group } label: {
                                HStack {
                                    Label(tr(group == .gallery && model.access == .limited ? "Photos autorisées" : group.title), systemImage: group.symbol)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        let state = model.verificationStatus(group)
                                        if count > 0 || state == .verified {
                                            Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                                        }
                                        if state == .unverified {
                                            Text(tr("Non vérifié")).font(.caption).foregroundStyle(.secondary)
                                        } else if state == .partial {
                                            Text(tr("Vérification partielle")).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }.disabled(count == 0).foregroundStyle(.primary)
                                .accessibilityIdentifier("cleaner-category-\(group.rawValue)")
                                .accessibilityValue(model.verificationStatus(group) == .verified || count > 0 ? String(count) : tr(model.verificationStatus(group) == .partial ? "Vérification partielle" : "Non vérifié"))
                        }
                    } footer: {
                        Text(tr("Les favoris sont conservés. Une copie de chaque doublon exact est protégée."))
                    }
                    if model.entries.isEmpty && model.gallery.isEmpty { Text(tr("Aucun élément à trier")).foregroundStyle(.secondary) }
                    if model.skipped > 0 {
                        Section { Text(tr("Certains fichiers iCloud, modifiés ou indisponibles n’ont pas pu être comparés.")).foregroundStyle(.secondary) }
                    }
                    if model.verificationStatus(.similar) != .verified {
                        Section { Text(tr("Comparaison visuelle par lots de photos locales. Les correspondances entre lots ne sont pas garanties.")).foregroundStyle(.secondary) }
                    }
                    if let coverage = model.coverage {
                        Section {
                            Text(tr("Doublons exacts") + " : " + "\(coverage.exactVerified.intersection(coverage.exactExpected).count) / \(coverage.exactExpected.count)")
                            Text(tr("Vidéos lourdes") + " : " + "\(coverage.videoVerified.intersection(coverage.videoExpected).count) / \(coverage.videoExpected.count)")
                            Text(tr("Photos similaires") + " : " + "\(coverage.visualVerified.intersection(coverage.visualExpected).count) / \(coverage.visualExpected.count)")
                            if coverage.hasMoreWork {
                                Button(tr("Poursuivre la vérification locale")) { model.continueComparison() }
                                    .accessibilityIdentifier("cleaner-continue-verification")
                            }
                        } header: { Text(tr("Vérification des fichiers")) }
                    }
                    if model.visualSkipped > 0 {
                        Section { Text(tr("Certaines photos n’ont pas pu être comparées visuellement.")).foregroundStyle(.secondary) }
                    }
                    if model.cachedResultChanged {
                        Section {
                            Text(tr("Résultats sauvegardés. La photothèque a changé ; actualisez le scan si nécessaire."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section { Button(tr("Scanner à nouveau")) { model.start() }.accessibilityIdentifier("cleaner-rescan") }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44, weight: .light)).foregroundStyle(.blue)
                            Text(tr("Faites de la place")).font(.title2.bold())
                            Text(tr("Retrouvez vos captures, doublons exacts, photos similaires et vidéos lourdes.")).foregroundStyle(.secondary)
                            Button { model.resumeIfAvailable(); if !model.scanning { model.start() } } label: {
                                Text(tr(model.hasSavedScan ? "Reprendre le scan" : "Scanner mes photos")).font(.headline).frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("cleaner-scan")
                        }.padding(.vertical, 12)
                    } footer: {
                        Text(tr("Scan sur votre iPhone. Aucune suppression sans votre confirmation."))
                        Text(tr("Les aperçus iCloud peuvent nécessiter une connexion Internet."))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: tr("Nettoyer")))
            .task { model.resumeIfAvailable() }
            .onDisappear { if model.rechecking { model.stop() } }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.enteredBackground() }
                if phase == .active { model.becameActive(); model.resumeIfAvailable() }
            }
            .sheet(item: $category) { selected in
                CleanerReviewView(category: selected, candidates: model.entries, gallery: model.gallery,
                    protectedIDs: model.protectedIDs, limited: model.access == .limited,
                    demo: model.demo, onMeasured: { model.applyMeasuredSizes($0) }, delete: { try await model.remove($0) }, finished: { category = nil })
            }
            .sheet(isPresented: $showSmart) {
                CleanerSmartView(parent: model)
            }
            .alert(tr("Nettoyer"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button(tr("OK")) { message = nil }
            } message: { Text(message ?? "") }
        }
    }
}

private func cleanerSizeLabel(_ items: [CleanerEntry], locale: Locale) -> String {
    if !items.isEmpty && items.allSatisfy({ $0.bytes == nil }) {
        return AppLanguage.text("Taille inconnue", locale: locale)
    }
    let value = CleanerLogic.estimatedBytes(items).formatted(.byteCount(style: .file))
    return items.contains(where: { $0.bytes == nil }) ? "≥ " + value : value
}

private struct CleanerScanningIllustration: View {
    let active: Bool
    let reduceMotion: Bool
    private let colors: [Color] = [.red, .orange, .yellow, .green, .mint, .blue, .purple, .pink]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { timeline in
            let fraction = reduceMotion || !active ? 0.5 :
                (sin(timeline.date.timeIntervalSinceReferenceDate * .pi / 0.95) + 1) / 2
            ZStack {
                RoundedRectangle(cornerRadius: 26).fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                ZStack {
                    ForEach(0..<colors.count, id: \.self) { i in
                        Capsule().fill(colors[i].opacity(0.78)).frame(width: 20, height: 35)
                            .offset(y: -15).rotationEffect(.degrees(Double(i) * 45))
                    }
                }.frame(width: 76, height: 76)
                RoundedRectangle(cornerRadius: 17).strokeBorder(Color.blue.opacity(0.30), lineWidth: 1.5)
                    .frame(width: 88, height: 88)
                Capsule().fill(Color.blue).frame(width: 88, height: 2.5)
                    .shadow(color: .blue.opacity(0.65), radius: 5)
                    .offset(y: CGFloat(fraction - 0.5) * 78)
            }.frame(width: 118, height: 118)
        }.accessibilityHidden(true)
    }
}

@MainActor
private struct CleanerPreview: View {
    let item: CleanerEntry
    let demo: Bool
    var small = false
    var loaded: ((Bool) -> Void)? = nil
    var slate = false
    @StateObject private var loader = CleanerPreviewLoader()
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if demo {
                VStack(spacing: 8) {
                    Image(systemName: item.category.symbol).font(.system(size: small ? 20 : 54))
                    if !small { Text(AppLanguage.text("Photo de test", locale: locale)).font(.subheadline) }
                }.foregroundStyle(slate ? Color.white : Color.blue).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let image = loader.image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if loader.failed {
                VStack(spacing: 8) {
                    Label(AppLanguage.text("Aperçu indisponible", locale: locale), systemImage: "photo.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.secondary)
                    if !small {
                        Button(AppLanguage.text("Réessayer", locale: locale)) { loader.load(item.id, small: small) }
                            .buttonStyle(.bordered)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView().tint(.blue)
                    if !small { Text(AppLanguage.text("Chargement de l’aperçu…", locale: locale)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(slate ? Color(red: 0.09, green: 0.16, blue: 0.25) : Color(uiColor: .secondarySystemGroupedBackground))
        .task(id: item.id) {
            loaded?(false)
            if demo { loaded?(true); return }
            loader.load(item.id, small: small)
        }
        .onChange(of: loader.image != nil) { _, value in loaded?(value) }
        .onDisappear { loader.cancel() }
    }
}

// PhotoKit can first deliver the cached/degraded rendition of an optimized
// iCloud photo and later its sharp rendition. Show the first available image
// immediately, replace only with a real result, and cancel stale card requests.
@MainActor
private final class CleanerPreviewLoader: ObservableObject {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>(); cache.countLimit = 28; cache.totalCostLimit = 40 * 1024 * 1024; return cache
    }()
    @Published private(set) var image: UIImage?
    @Published private(set) var failed = false
    private var request: PHImageRequestID?
    private var generation = UUID()
    private var timeout: Task<Void, Never>?

    func cancel() {
        generation = UUID()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        timeout?.cancel(); timeout = nil
    }

    func load(_ id: String, small: Bool) {
        cancel()
        image = nil; failed = false
        let token = generation
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              !asset.isHidden else { failed = true; return }
        let key = "\(id)|\(small)|\(asset.modificationDate?.timeIntervalSince1970 ?? -1)" as NSString
        if let cached = Self.cache.object(forKey: key) { image = cached }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        // Only visible cards/grid cells ask the user's own Photos library for
        // a rendition. No app server or bulk iCloud-original download.
        options.isNetworkAccessAllowed = true
        let target = small ? CGSize(width: 240, height: 240) : CGSize(width: 1200, height: 1600)
        request = PHImageManager.default().requestImage(for: asset, targetSize: target,
            contentMode: .aspectFit, options: options) { [weak self] value, info in
            let degraded = info?[PHImageResultIsDegradedKey] as? Bool == true
            let cancelled = info?[PHImageCancelledKey] as? Bool == true
            Task { @MainActor in
                guard let self, self.generation == token, !cancelled else { return }
                if let value {
                    self.image = value; self.failed = false
                    if !degraded, let cg = value.cgImage { Self.cache.setObject(value, forKey: key, cost: cg.bytesPerRow * cg.height) }
                }
                if !degraded {
                    self.timeout?.cancel(); self.timeout = nil
                    self.failed = self.image == nil
                }
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            if self.image == nil { self.failed = true; self.cancel() }
        }
    }
}

private struct CleanerReviewView: View {
    let demo: Bool
    let limited: Bool
    let delete: ([CleanerEntry]) async throws -> Void
    let finished: () -> Void
    let onMeasured: ([String: Int64]) -> Void
    let restrictedScope: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var deck: CleanerSession
    @State private var completed: [CleanerEntry]? = nil
    @State private var showSuccess = false
    @State private var binProgress = false
    @State private var review = false
    @State private var gridMode = false
    @State private var drag = CGSize.zero
    @State private var dragAxis: DragAxis?
    @State private var transitionID: UUID?
    private enum DragAxis { case horizontal, vertical }
    private var transitioning: Bool { transitionID != nil }
    @State private var readyID: String?
    @State private var readyKeeperID: String?
    @State private var busy = false
    @State private var issue = false
    @State private var discard = false
    @State private var enlargedReference: CleanerEntry?
    @State private var measuring = false
    @State private var measureICloud = false
    @State private var measurementTask: Task<Void, Never>?
    @State private var measurementID: UUID?
    @State private var automaticallyTried = Set<String>()

    init(category: CleanerCategory, candidates: [CleanerEntry], gallery: [CleanerEntry],
         protectedIDs: Set<String>, limited: Bool, demo: Bool, restrictedScope: Bool = false,
         onMeasured: @escaping ([String: Int64]) -> Void = { _ in },
         delete: @escaping ([CleanerEntry]) async throws -> Void, finished: @escaping () -> Void) {
        self.demo = demo; self.limited = limited; self.delete = delete; self.finished = finished
        self.restrictedScope = restrictedScope; self.onMeasured = onMeasured
        _gridMode = State(initialValue: restrictedScope)
        _deck = State(initialValue: CleanerSession(candidates: candidates, gallery: gallery, protectedIDs: protectedIDs, scope: category))
    }

    private func tr(_ key: String) -> String { AppLanguage.text(key, locale: locale) }
    private var ready: Bool {
        guard deck.canMarkCurrent, let item = deck.current, item.id == readyID else { return false }
        return item.category != .similar || (item.keeper != nil && readyKeeperID == item.keeper?.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let completed { successPage(completed) }
                else if review { reviewList }
                else { deckPage }
            }
            .navigationTitle(Text(verbatim: tr(completed != nil ? "Nettoyage terminé" : (review ? "Vérifier la sélection" : "Trier les photos"))))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(completed != nil ? "Terminé" : (review ? "Retour" : "Fermer"))) {
                        if completed != nil { finished() }
                        else if review { review = false }
                        else if deck.selected.isEmpty { dismiss() }
                        else { discard = true }
                    }.disabled(busy || transitioning)
                }
                if !review && completed == nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            guard !transitioning, deck.undo() else { return }
                            readyID = nil; readyKeeperID = nil
                            resetDrag()
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }.disabled(!deck.canUndo || transitioning).accessibilityLabel(tr("Annuler le dernier geste"))
                            .accessibilityIdentifier("cleaner-undo")
                    }
                }
            }
            .sheet(item: $enlargedReference) { reference in
                NavigationStack {
                    CleanerPreview(item: reference, demo: demo)
                        .padding()
                        .navigationTitle(Text(verbatim: tr("Photo suggérée à conserver")))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(tr("Fermer")) { enlargedReference = nil }
                            }
                        }
                }
            }
            .sensoryFeedback(.selection, trigger: deck.index)
            .interactiveDismissDisabled(busy || transitioning || !deck.selected.isEmpty)
            .onDisappear { cancelMeasurement() }
            .onChange(of: review) { _, isReviewing in
                if !isReviewing { cancelMeasurement() }
            }
            .confirmationDialog(tr("Mesurer aussi les fichiers iCloud ?"), isPresented: $measureICloud, titleVisibility: .visible) {
                Button(tr("Mesurer avec iCloud")) { measureSelection(allowNetwork: true) }
                Button(tr("Annuler"), role: .cancel) {}
            } message: { Text(tr("Cela peut télécharger les originaux de votre sélection. Utilisez de préférence le Wi-Fi.")) }
            .confirmationDialog(tr("Abandonner la sélection ?"), isPresented: $discard, titleVisibility: .visible) {
                Button(tr("Abandonner"), role: .destructive) { dismiss() }
                Button(tr("Annuler"), role: .cancel) {}
            }
            .alert(tr("Suppression non effectuée"), isPresented: $issue) {
                Button(tr("OK")) {}
            } message: {
                Text(tr("La sélection est conservée. Vérifiez l’accès Photos ou relancez le scan si la photothèque a changé."))
            }
        }
    }

    private var deckPage: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 12) {
                    if !restrictedScope { scopePicker }
                    deckHeader
                    gridControls
                    if gridMode {
                        gridPage
                    } else {
                    ProgressView(value: Double(deck.index), total: Double(max(1, deck.items.count)))
                        .tint(.blue)
                    if let item = deck.current {
                        if item.category == .similar, let keeper = item.keeper {
                            comparisonHeader(keeper)
                        }
                        swipeCard(item, height: max(180, min(440, geometry.size.height -
                            (item.category == .similar ? 392 : 270))), width: min(620, geometry.size.width) - 32)
                        HStack(spacing: 8) {
                            if let date = item.created { Text(date, style: .date) }
                            Spacer(minLength: 4)
                            if let bytes = item.bytes { Text(bytes, format: .byteCount(style: .file)) }
                            else { Text(tr("Taille inconnue")) }
                        }.font(.caption).foregroundStyle(.secondary)
                        if item.category == .duplicates && item.keeper != nil {
                            Label(tr("Une copie identique sera conservée"), systemImage: "checkmark.shield")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 60, weight: .light)).foregroundStyle(.blue)
                                .accessibilityHidden(true)
                            Text(tr("Tri terminé")).font(.title2.bold())
                            Text(AppLanguage.format("Conservés : %lld", locale: locale, Int64(deck.keptCount)))
                                .font(.headline).accessibilityIdentifier("cleaner-kept-count")
                            Text(tr("Vérifiez les éléments sélectionnés avant de supprimer."))
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                         .frame(maxWidth: .infinity).padding(.vertical, 36).padding(.horizontal, 12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                    }
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { deckFooter(width: min(620, geometry.size.width) - 32) }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var gridControls: some View {
        HStack {
                        Button {
                            gridMode.toggle()
                            readyID = nil; readyKeeperID = nil
                        } label: {
                            Label(tr(gridMode ? "Tri par glissement" : "Sélection multiple"),
                                  systemImage: gridMode ? "rectangle.portrait.on.rectangle.portrait" : "square.grid.3x3")
                                .font(.subheadline.weight(.semibold))
                        }.buttonStyle(.borderless)
                            .accessibilityIdentifier("cleaner-grid-toggle")
                        Spacer()
                        if gridMode {
                            Button(tr(deck.allEligibleMarked ? "Tout désélectionner" : "Tout sélectionner")) {
                                if deck.allEligibleMarked { _ = deck.clearMarksInScope() }
                                else { _ = deck.markAllInScope() }
                            }.buttonStyle(.borderless).font(.subheadline.weight(.semibold))
                                .disabled(!deck.hasEligible)
                                .accessibilityIdentifier("cleaner-select-all")
                        }
                    }
    }

    private var gridPage: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
            ForEach(deck.items) { item in
                let marked = deck.isMarked(item.id)
                let eligible = deck.canMark(item.id)
                Button {
                    _ = deck.toggle(item.id)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        CleanerPreview(item: item, demo: demo, small: true)
                            .frame(height: 106)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                        Image(systemName: !eligible ? "lock.circle.fill" : (marked ? "checkmark.circle.fill" : "circle"))
                            .font(.system(size: 23, weight: .semibold))
                            .foregroundStyle(marked ? Color.red : Color.white)
                            .background(.black.opacity(0.45), in: Circle())
                            .padding(6)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(marked ? Color.red : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
                .disabled(!eligible)
                .accessibilityLabel(tr(eligible ? "À supprimer" : "Photo protégée"))
                .accessibilityAddTraits(marked ? .isSelected : [])
                .accessibilityIdentifier("cleaner-grid-\(item.id)")
            }
        }
    }

    private var scopePicker: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                scopeButton(.screenshots, "Captures")
                scopeButton(.duplicates, "Doublons")
                scopeButton(.gallery, limited ? "Photos autorisées" : "Toute la galerie")
            }
            .padding(3)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 18) {
                scopeButton(.similar, CleanerCategory.similar.title)
                scopeButton(.videos, CleanerCategory.videos.title)
            }
        }
        .disabled(transitioning)
    }

    private func scopeButton(_ scope: CleanerCategory, _ title: String) -> some View {
        Button {
            guard !transitioning else { return }
            let prior = deck.current?.id
            deck.switchScope(scope)
            if deck.current?.id != prior { readyID = nil; readyKeeperID = nil }
            resetDrag()
        } label: {
            Text(tr(title)).font(.caption.weight(deck.scope == scope ? .semibold : .regular))
                .lineLimit(2).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(deck.scope == scope ? Color.primary : Color.secondary)
                .background(deck.scope == scope ? Color(uiColor: .secondarySystemGroupedBackground) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(deck.scope == scope ? .isSelected : [])
        .accessibilityIdentifier("cleaner-scope-\(scope.rawValue)")
    }

    private var deckHeader: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(min(deck.index + 1, deck.items.count)) / \(deck.items.count)")
                    .font(.footnote.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(.secondary).accessibilityIdentifier("cleaner-progress")
                Spacer()
                Text(AppLanguage.format("À supprimer : %lld", locale: locale, Int64(deck.selected.count)))
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleaner-selected-count")
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: cleanerSizeLabel(deck.selected, locale: locale))
                    .font(.title2.bold()).monospacedDigit()
                    .accessibilityIdentifier("cleaner-selected-bytes")
                Spacer(minLength: 8)
                Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption)
                    .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            if deck.selected.contains(where: { $0.bytes == nil }) {
                Text(tr("Certaines tailles sont inconnues.")).font(.caption).foregroundStyle(.secondary)
            }
        }
         .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func comparisonHeader(_ keeper: CleanerReference) -> some View {
        let reference = CleanerEntry(id: keeper.id, category: .similar, bytes: nil,
            created: nil, modified: keeper.modified, keeper: nil)
        return VStack(alignment: .leading, spacing: 6) {
            Button { enlargedReference = reference } label: {
                HStack(spacing: 12) {
                    CleanerPreview(item: reference, demo: demo, small: true, loaded: { value in
                        if deck.current?.keeper?.id == keeper.id { readyKeeperID = value ? keeper.id : nil }
                    })
                    .id(keeper.id)
                    .frame(width: 98, height: 82).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Label(tr("Photo suggérée à conserver"), systemImage: "checkmark.shield")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(tr("Photos ressemblantes, pas identiques. Comparez avant de choisir."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption).foregroundStyle(.blue)
                }
                .padding(9).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cleaner-similar-keeper")
            Text(tr("Photo à vérifier")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func swipeCard(_ item: CleanerEntry, height: CGFloat, width: CGFloat) -> some View {
        let amount = min(1, abs(drag.width) / max(90, width * 0.55))
        let next = deck.next
        return ZStack {
            // The following card is already loading underneath, but cannot be
            // selected or marked until it becomes the current visible item.
            if let next, !reduceMotion {
                RoundedRectangle(cornerRadius: 22).fill(Color.blue.opacity(0.20))
                    .padding(.horizontal, 12).offset(y: -14)
                    .allowsHitTesting(false).accessibilityHidden(true)
                RoundedRectangle(cornerRadius: 22).fill(Color.blue.opacity(0.30))
                    .padding(.horizontal, 6).offset(y: -7)
                    .allowsHitTesting(false).accessibilityHidden(true)
                CleanerPreview(item: next, demo: demo, slate: true)
                    .id(next.id)
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.quaternary))
                    .scaleEffect(0.94 + amount * 0.06)
                    .offset(y: 8 * (1 - amount))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 24).fill(Color(red: 0.09, green: 0.16, blue: 0.25))
                CleanerPreview(item: item, demo: demo, loaded: { value in
                    if deck.current?.id == item.id { readyID = value ? item.id : nil }
                }, slate: true)
                    .id(item.id).padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.quaternary))
            .shadow(color: .black.opacity(reduceMotion ? 0 : 0.10), radius: 8, y: 3)
            .overlay(alignment: drag.width > 0 ? .topLeading : .topTrailing) {
                if abs(drag.width) > 12, drag.width < 0 || ready {
                    Label(tr(drag.width > 0 ? "À supprimer" : "Garder"),
                          systemImage: drag.width > 0 ? "xmark" : "checkmark")
                        .font(.headline.weight(.bold)).padding(10)
                        .foregroundStyle(drag.width > 0 ? Color.red : Color.green)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(drag.width > 0 ? Color.red : Color.green, lineWidth: 1.5))
                        .opacity(min(1, abs(drag.width) / 55))
                        .padding(14).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .rotationEffect(.degrees(reduceMotion ? 0 : Double(max(-12, min(12, drag.width / 24)))))
            .offset(x: drag.width, y: reduceMotion ? 0 : drag.height * 0.18)
            .contentShape(RoundedRectangle(cornerRadius: 22))
            .highPriorityGesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { value in
                    guard !transitioning else { return }
                    if dragAxis == nil {
                        dragAxis = abs(value.translation.width) > abs(value.translation.height) * 1.15 ? .horizontal : .vertical
                    }
                    guard dragAxis == .horizontal else { return }
                    // No animation while the finger moves: the card follows it.
                    drag = CGSize(width: value.translation.width, height: value.translation.height)
                }
                .onEnded { value in
                    defer { dragAxis = nil }
                    guard !transitioning, dragAxis == .horizontal,
                          let choice = CleanerSwipePolicy.decision(
                            horizontal: Double(value.translation.width), vertical: Double(value.translation.height),
                            predicted: Double(value.predictedEndTranslation.width), cardWidth: Double(width)) else {
                        if !transitioning { resetDrag() }; return
                    }
                    choose(choice, width: width)
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Aperçu"))
            .accessibilityIdentifier("cleaner-card")
            .accessibilityAction(named: Text(verbatim: tr("Garder"))) { choose(.keep, width: width) }
            .accessibilityAction(named: Text(verbatim: tr("À supprimer"))) { choose(.mark, width: width) }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }

    private func deckFooter(width: CGFloat) -> some View {
        VStack(spacing: 9) {
            if deck.current != nil && !gridMode {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 8) { actionButton(.keep, width: width); actionButton(.mark, width: width) }
                } else {
                    HStack(spacing: 26) { actionButton(.keep, width: width); actionButton(.mark, width: width) }
                        .frame(maxWidth: .infinity)
                }
                if !deck.canMarkCurrent {
                    Text(tr("Photo protégée")).font(.caption).foregroundStyle(.secondary)
                }
                Text(tr("À gauche : garder · À droite : supprimer"))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button {
                measureSelection(allowNetwork: false, automatically: true)
                review = true
            } label: {
                Text(tr("Vérifier la sélection"))
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(deck.selected.isEmpty || transitioning).accessibilityIdentifier("cleaner-review")
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func actionButton(_ choice: CleanerDeck.Decision, width: CGFloat) -> some View {
        let mark = choice == .mark
        return Button { choose(choice, width: width) } label: {
            VStack(spacing: 4) {
                Image(systemName: mark ? "xmark" : "checkmark")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 62, height: 62)
                    .background(mark ? Color(red: 0.81, green: 0.14, blue: 0.20) : Color(red: 0.07, green: 0.49, blue: 0.25), in: Circle())
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 3)
                Text(tr(mark ? "À supprimer" : "Garder"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(CleanerRoundButtonStyle())
        .disabled(transitioning || (mark && !ready))
        .accessibilityLabel(tr(mark ? "À supprimer" : "Garder"))
        .accessibilityIdentifier(mark ? "cleaner-mark" : "cleaner-keep")
    }

    private var reviewList: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(AppLanguage.format("%lld élément(s) sélectionné(s)", locale: locale, Int64(deck.selected.count)))
                        .font(.headline).accessibilityIdentifier("cleaner-review-count")
                    Text(verbatim: cleanerSizeLabel(deck.selected, locale: locale))
                        .font(.largeTitle.bold()).monospacedDigit().accessibilityIdentifier("cleaner-review-size")
                    Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption).foregroundStyle(.white.opacity(0.88))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(red: 0.03, green: 0.36, blue: 0.88), in: RoundedRectangle(cornerRadius: 18))
                if deck.selected.contains(where: { $0.bytes == nil }) {
                    Text(AppLanguage.format("%lld taille(s) inconnue(s)", locale: locale, Int64(deck.selected.filter { $0.bytes == nil }.count)))
                        .accessibilityIdentifier("cleaner-review-unknown")
                        .font(.caption).foregroundStyle(.secondary)
                    if measuring {
                        HStack { ProgressView(); Text(tr("Mesure des tailles…")); Spacer(); Button(tr("Annuler")) { cancelMeasurement() } }
                    } else if !demo {
                        Button(tr("Mesurer les tailles manquantes")) { measureSelection(allowNetwork: false) }
                        Button(tr("Mesurer avec iCloud")) { measureICloud = true }
                    }
                }
            }
            Section {
                ForEach(deck.selected) { item in
                    HStack {
                        CleanerPreview(item: item, demo: demo, small: true)
                            .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading) {
                            if let date = item.created { Text(date, style: .date) }
                            Text(tr(item.category.title)).font(.caption).foregroundStyle(.secondary)
                            if let bytes = item.bytes { Text(bytes, format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button { deck.unmark(item.id) } label: { Image(systemName: "minus.circle").font(.title2) }
                            .buttonStyle(.borderless).accessibilityLabel(tr("Retirer de la sélection"))
                            .accessibilityIdentifier("cleaner-unmark-\(item.id)")
                    }
                }
            }
            Section {
                Text(tr("Vérifiez les éléments sélectionnés avant de supprimer."))
                if deck.selected.contains(where: { $0.category == .similar }) {
                    Text(tr("Photos ressemblantes, pas identiques. Comparez avant de choisir."))
                }
                Text(tr("Si Photos iCloud est activé, la suppression peut aussi toucher vos autres appareils."))
                Text(tr("Les éléments restent généralement 30 jours dans Supprimées récemment."))
            }
        }.disabled(busy).listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack {
                if busy { ProgressView() }
                Button(role: .destructive) {
                    let selected = deck.selected
                    guard !busy, !selected.isEmpty else { return }
                    guard !measuring else { return }
                    cancelMeasurement()
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await delete(selected); completed = selected; showSuccess = true; binProgress = false }
                        catch { issue = true }
                    }
                } label: {
                    Text(tr("Confirmer dans Photos")).font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .disabled(busy || measuring || deck.selected.isEmpty).accessibilityIdentifier("cleaner-confirm")
            }.padding(16).background(.regularMaterial)
        }
    }

    private func successPage(_ items: [CleanerEntry]) -> some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 18) {
                    if showSuccess {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 76, weight: .regular))
                            .symbolEffect(.bounce, value: showSuccess)
                            .foregroundStyle(Color.green)
                            .padding(20)
                            .background(Color.green.opacity(0.09), in: Circle())
                            .accessibilityHidden(true)
                        Text(tr("Nettoyage terminé")).font(.title2.bold())
                        Text(AppLanguage.format("%lld élément(s) supprimé(s)", locale: locale, Int64(items.count))).font(.headline).accessibilityIdentifier("cleaner-success-count")
                        Text(tr("Sélection supprimée. Photos peut la conserver dans Supprimées récemment."))
                            .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Divider()
                        Text(verbatim: cleanerSizeLabel(items, locale: locale))
                            .font(.largeTitle.bold()).foregroundStyle(.blue).monospacedDigit().accessibilityIdentifier("cleaner-success-size")
                        Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption).foregroundStyle(.secondary)
                        if items.contains(where: { $0.bytes == nil }) { Text(AppLanguage.format("%lld taille(s) inconnue(s)", locale: locale, Int64(items.filter { $0.bytes == nil }.count))).font(.caption).foregroundStyle(.secondary) }
                    } else {
                        ZStack {
                            Circle().fill(Color.blue.opacity(0.09)).frame(width: 180, height: 180)
                            ForEach(0..<min(3, items.count), id: \.self) { i in
                                Image(systemName: "photo.fill").font(.system(size: 34))
                                    .foregroundStyle(.blue)
                                    .rotationEffect(.degrees(Double(i - 1) * 13))
                                    .offset(x: binProgress ? 0 : CGFloat(i - 1) * 43, y: binProgress ? 36 : -57)
                                    .scaleEffect(binProgress ? 0.32 : 1)
                                    .opacity(binProgress ? 0 : 1)
                                    .animation(.easeInOut(duration: 0.48).delay(Double(i) * 0.13), value: binProgress)
                            }
                            Image(systemName: "trash.fill").font(.system(size: 76, weight: .medium))
                                .foregroundStyle(.blue).offset(y: 32)
                        }.accessibilityHidden(true)
                        Text(tr("Nettoyage terminé")).font(.headline)
                    }
                }
                .frame(maxWidth: .infinity).padding(24)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 28))
                Text(tr("Les tailles connues ne garantissent pas la place libérée immédiatement."))
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
            }.padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) {
            Button(tr("Terminé")) { finished() }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .frame(maxWidth: .infinity).padding()
                .accessibilityIdentifier("cleaner-success-done")
        }
        .task {
            showSuccess = true
        }
    }

    private func cancelMeasurement() {
        measurementID = nil
        measurementTask?.cancel()
        measurementTask = nil
        measuring = false
    }

    private func measureSelection(allowNetwork: Bool, automatically: Bool = false) {
        guard !demo, !measuring, !busy else { return }
        var selected = deck.selected.filter { $0.bytes == nil }
        if automatically {
            // Recover a small selection promptly; bulk selections can request
            // the remaining measurements explicitly rather than blocking review.
            selected = Array(selected.filter { !automaticallyTried.contains($0.id) }.prefix(12))
            automaticallyTried.formUnion(selected.map(\.id))
        }
        guard !selected.isEmpty else { return }
        let id = UUID()
        measurementID = id
        measuring = true
        measurementTask = Task { @MainActor in
            let values = await PhotoCleanerModel.measuredSizes(selected, allowNetwork: allowNetwork)
            guard !Task.isCancelled, measurementID == id else { return }
            deck.updateSizes(values); onMeasured(values)
            measurementID = nil; measurementTask = nil; measuring = false
        }
    }

    private func choose(_ choice: CleanerDeck.Decision, width: CGFloat) {
        guard !transitioning, let current = deck.current else { return }
        if choice == .mark && !ready { resetDrag(); return }
        let token = UUID()
        transitionID = token
        let apply = {
            guard transitionID == token, deck.current?.id == current.id else { return }
            // Only here, after the outgoing card is offscreen, advance selection.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                _ = deck.choose(choice)
                drag = .zero
                dragAxis = nil
                readyID = nil
                transitionID = nil
            }
        }
        if reduceMotion { apply(); return }
        let offscreen = max(500, width * 1.55)
        withAnimation(.easeOut(duration: 0.17)) {
            drag = CGSize(width: choice == .mark ? offscreen : -offscreen, height: drag.height)
        }
        // Keep the lock bounded to the outgoing animation's duration, rather
        // than waiting for every implicit descendant animation to complete.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 185_000_000)
            apply()
        }
    }

    private func resetDrag() {
        dragAxis = nil
        if reduceMotion { drag = .zero }
        else { withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { drag = .zero } }
    }
}

private struct CleanerRoundButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}



// A targeted scan is independent from the expensive duplicate comparison. It
// never sends media or recognized text to an app server. Only IDs, categories
// and measured resource sizes are persisted, with full file protection.
private enum CleanerSmartScope: String, CaseIterable, Identifiable, Codable, Sendable {
    case screenshots, gallery, videos
    var id: String { rawValue }
    var title: String {
        switch self { case .screenshots: "Captures"; case .gallery: "Toute la galerie"; case .videos: "Vidéos" }
    }
    func includes(_ asset: PHAsset) -> Bool {
        guard !asset.isHidden else { return false }
        switch self {
        case .screenshots: return asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot)
        case .gallery: return asset.mediaType == .image || asset.mediaType == .video
        case .videos: return asset.mediaType == .video
        }
    }
}

private struct CleanerSmartHit: Codable, Identifiable, Sendable {
    var item: CleanerEntry
    let labels: Set<CleanerSmartCategory>
    var id: String { item.id }
}

private struct CleanerSmartSaved: Codable {
    let scope: CleanerSmartScope
    let all: Bool
    let filters: Set<CleanerSmartCategory>
    let allowNetwork: Bool
    var signature: String
    var checked: Int = 0
    var total: Int = 0
    var unreadable: Int = 0
    var hits: [CleanerSmartHit] = []
    var complete = false
    var favorites = Set<String>()
    var usedAI = false
    // Optional for compatibility with existing saved scans.
    var sizeAttempted: Set<String>? = nil
}

private struct CleanerSmartDelta: Sendable {
    var hit: CleanerSmartHit?
    var unreadable = false
    var favorite: String?
    var usedAI = false
}

@MainActor
private final class CleanerSmartModel: ObservableObject {
    static let shared = CleanerSmartModel()
    @Published var scope: CleanerSmartScope = .screenshots
    @Published var all = true
    @Published var filters = Set<CleanerSmartCategory>()
    @Published var allowNetwork = false
    @Published var result: CleanerSmartSaved?
    @Published var scanning = false
    @Published var denied = false
    @Published var awaitingPermission = false
    @Published var preparationFailed = false
    @Published var measuringSizes = false
    @Published var limited = false
    @Published var changed = false
    private var task: Task<Void, Never>?
    private var sizeTask: Task<Void, Never>?
    private var sizeToken: UUID?
    private var lastSave = Date.distantPast
    private static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("QRPhotoScan", isDirectory: true)
    private static let url = directory.appendingPathComponent("smart-v1.json")

    func restore() {
        guard !scanning, result == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-qa-fresh") { try? FileManager.default.removeItem(at: Self.url); return }
        #endif
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            try? FileManager.default.removeItem(at: Self.url); return
        }
        limited = status == .limited
        guard let data = try? Data(contentsOf: Self.url), var saved = try? JSONDecoder().decode(CleanerSmartSaved.self, from: data) else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: saved.hits.map(\.id), options: nil)
        var assets: [String: PHAsset] = [:]
        for index in 0..<fetched.count { let asset = fetched.object(at: index); assets[asset.localIdentifier] = asset }
        let previousCount = saved.hits.count
        saved.hits = saved.hits.filter { hit in
            guard let asset = assets[hit.id], !asset.isHidden, asset.modificationDate == hit.item.modified else { return false }
            return true
        }
        saved.sizeAttempted?.formIntersection(Set(saved.hits.map(\.id)))
        saved.favorites.formIntersection(Set(assets.keys)); saved.favorites.formUnion(assets.values.filter(\.isFavorite).map(\.localIdentifier))
        changed = saved.hits.count != previousCount
        scope = saved.scope; all = saved.all; filters = saved.filters; allowNetwork = saved.allowNetwork; result = saved
    }

    func checkAccess() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != .authorized && status != .limited && !scanning {
            stopSizes(); result = nil; try? FileManager.default.removeItem(at: Self.url)
        }
        if status == .authorized || status == .limited {
            let isLimited = status == .limited
            if limited != isLimited && !scanning { stopSizes(); result = nil; limited = isLimited; restore() }
            limited = isLimited
        }
    }

    func persist(force: Bool = false) {
        guard let result, force || Date().timeIntervalSince(lastSave) > 10 else { return }
        do {
            var folder = Self.directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
            try JSONEncoder().encode(result).write(to: Self.url, options: [.atomic, .completeFileProtection]); lastSave = Date()
        } catch { /* Existing protected checkpoint remains valid. */ }
    }

    func stop() { task?.cancel(); stopSizes() }

    func stopSizes() {
        sizeToken = nil
        sizeTask?.cancel(); sizeTask = nil
        measuringSizes = false
        persist(force: true)
    }

    var hasPendingSizes: Bool {
        guard let result else { return false }
        let attempted = result.sizeAttempted ?? []
        return result.hits.contains { ($0.item.bytes ?? 0) <= 0 && !attempted.contains($0.id) }
    }

    func reuseSizes(from entries: [CleanerEntry]) {
        guard var saved = result else { return }
        let merged = CleanerLogic.fillingMissingSizes(saved.hits.map(\.item), from: entries)
        guard zip(saved.hits, merged).contains(where: { $0.0.item.bytes != $0.1.bytes }) else { return }
        for index in saved.hits.indices { saved.hits[index].item = merged[index] }
        result = saved; persist()
    }

    // Keep result cards and selection available while measuring originals.
    // Local-only is the default; explicit iCloud opt-in belongs to this scan.
    // A turn is bounded and checkpointed, so it remains resumable after closing.
    func startSizes(retryUnknown: Bool = false) {
        guard !scanning, !measuringSizes, var saved = result, !saved.hits.isEmpty else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-qa-initial-unknown-size") { return }
        #endif
        if retryUnknown { saved.sizeAttempted = []; result = saved }
        guard hasPendingSizes else { return }
        let authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard authorization == .authorized || authorization == .limited else { return }
        let network = saved.allowNetwork
        let token = UUID(); sizeToken = token; measuringSizes = true
        sizeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.sizeToken == token {
                    self.sizeToken = nil; self.sizeTask = nil; self.measuringSizes = false
                    self.persist(force: true)
                }
            }
            let started = Date()
            while !Task.isCancelled, self.sizeToken == token,
                  Date().timeIntervalSince(started) < 480,
                  ProcessInfo.processInfo.thermalState != .serious,
                  ProcessInfo.processInfo.thermalState != .critical,
                  let current = self.result {
                guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == authorization else { return }
                let pending = CleanerLogic.pendingSizeEntries(current.hits.map(\.item),
                    attempted: current.sizeAttempted ?? [], limit: network ? 4 : 12)
                guard !pending.isEmpty else { return }
                let sizes = await PhotoCleanerModel.measuredSizes(pending, allowNetwork: network)
                guard !Task.isCancelled, self.sizeToken == token,
                      PHPhotoLibrary.authorizationStatus(for: .readWrite) == authorization,
                      var latest = self.result else { return }
                let attempted = Set(pending.map(\.id))
                latest.sizeAttempted = (latest.sizeAttempted ?? []).union(attempted)
                for index in latest.hits.indices {
                    if let size = sizes[latest.hits[index].id], size > 0 {
                        latest.hits[index].item = latest.hits[index].item.withBytes(size)
                    }
                }
                self.result = latest
                self.persist()
                #if DEBUG && targetEnvironment(simulator)
                CleanerStageQA.record("smart-progressive-sizes:known=\(latest.hits.filter { ($0.item.bytes ?? 0) > 0 }.count) total=\(latest.hits.count) bytes=\(CleanerLogic.estimatedBytes(latest.hits.map(\.item)))")
                #endif
                await Task.yield()
            }
        }
    }

    func remove(_ ids: Set<String>) {
        result?.hits.removeAll { ids.contains($0.id) }
        result?.sizeAttempted?.subtract(ids)
        persist(force: true)
    }
    func applySizes(_ sizes: [String: Int64]) {
        guard !sizes.isEmpty else { return }
        guard var saved = result else { return }
        saved.hits = saved.hits.map { hit in
            var copy = hit; if let size = sizes[hit.id], size > 0 { copy.item = hit.item.withBytes(size) }; return copy
        }
        result = saved
        persist(force: true)
    }

    func start(resume: Bool = false) {
        guard !scanning, all || !filters.isEmpty else { return }
        stopSizes()
        let chosenScope = scope, chosenAll = all, chosenFilters = filters, network = allowNetwork
        let previousMeasurements = result?.hits.map(\.item) ?? []
        let prior = resume ? result : nil
        scanning = true; denied = false; preparationFailed = false; changed = false
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.scanning = false; self.awaitingPermission = false; self.task = nil
                self.persist(force: true)
                if !Task.isCancelled, self.result?.complete == true { self.startSizes() }
            }
            var permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("smart-start-permission:\(permission.rawValue)")
            #endif
            if permission == .notDetermined {
                self.awaitingPermission = true
                // Photos may update its authorization without resuming the async
                // authorization callback. Poll the real state and bound the wait.
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in }
                for _ in 0..<180 {
                    guard !Task.isCancelled else { return }
                    permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    if permission != .notDetermined { break }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                self.awaitingPermission = false
            }
            guard !Task.isCancelled else { return }
            guard permission == .authorized || permission == .limited else { self.denied = true; return }
            self.limited = permission == .limited
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("smart-authorized-fetch")
            #endif
            guard let assets = await Self.snapshotAssets(scope: chosenScope), !Task.isCancelled else {
                if !Task.isCancelled { self.preparationFailed = true }
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("smart-assets:\(assets.count)")
            #endif
            var hasher = SHA256()
            for (index, asset) in assets.enumerated() {
                guard !Task.isCancelled else { return }
                let value = "\(asset.localIdentifier)|\(asset.modificationDate?.timeIntervalSince1970 ?? -1)|\(asset.isFavorite)\n"
                hasher.update(data: Data(value.utf8)); if index % 128 == 0 { await Task.yield() }
            }
            let signature = "\(permission.rawValue):\(assets.count):" + hasher.finalize().map { String(format: "%02x", $0) }.joined()
            var scan = CleanerSmartSaved(scope: chosenScope, all: chosenAll, filters: chosenFilters, allowNetwork: network, signature: signature, total: assets.count)
            if let prior, prior.signature == signature, prior.scope == chosenScope, prior.all == chosenAll,
               prior.filters == chosenFilters, prior.allowNetwork == network, prior.checked <= assets.count, !prior.complete { scan = prior }
            self.result = scan
            // Fast metadata-only path for all screenshots/videos. OCR is called
            // only when the user has selected semantic categories.
            let requested = chosenAll ? Set<CleanerSmartCategory>() : chosenFilters
            // A plain gallery / captures / videos scan never awaits PhotoKit
            // original reads. Publish metadata in large inexpensive batches.
            if requested.isEmpty {
                while scan.checked < assets.count {
                    guard !Task.isCancelled else { return }
                    guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else {
                        self.result = nil; try? FileManager.default.removeItem(at: Self.url); return
                    }
                    let upper = min(scan.checked + 512, assets.count)
                    for asset in assets[scan.checked..<upper] {
                        guard !asset.isHidden else { continue }
                        let category: CleanerCategory = chosenScope == .screenshots || asset.mediaSubtypes.contains(.photoScreenshot) ? .screenshots : (asset.mediaType == .video ? .videos : .gallery)
                        if asset.isFavorite { scan.favorites.insert(asset.localIdentifier) }
                        scan.hits.append(CleanerSmartHit(item: PhotoCleanerModel.entry(asset, category, bytes: nil), labels: []))
                    }
                    scan.checked = upper
                    self.result = scan; self.persist(); await Task.yield()
                }
            }
            // Semantic classification still requires thumbnails, but never
            // waits for original bytes before showing its matching results.
            while scan.checked < assets.count {
                guard !Task.isCancelled else { return }
                guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == permission else {
                    self.result = nil; try? FileManager.default.removeItem(at: Self.url); return
                }
                // Keep OCR requests serial on the simulator, whose Vision models are CPU-only.
                #if targetEnvironment(simulator)
                let batchSize = 1
                #else
                let batchSize = 3
                #endif
                let upper = min(scan.checked + batchSize, assets.count)
                let batch = Array(assets[scan.checked..<upper])
                let deltas = await withTaskGroup(of: CleanerSmartDelta.self) { group in
                    for asset in batch {
                        group.addTask { await Self.evaluate(asset, scope: chosenScope, requested: requested, network: network) }
                    }
                    var values: [CleanerSmartDelta] = []
                    for await delta in group { values.append(delta) }
                    return values
                }
                guard !Task.isCancelled else { return }
                for delta in deltas {
                    if let hit = delta.hit { scan.hits.append(hit) }
                    if let favorite = delta.favorite { scan.favorites.insert(favorite) }
                    if delta.unreadable { scan.unreadable += 1 }
                    if delta.usedAI { scan.usedAI = true }
                }
                scan.checked = upper
                self.result = scan; self.persist(); await Task.yield()
            }
            scan.hits.sort { ($0.item.created ?? .distantPast) > ($1.item.created ?? .distantPast) }
            let remeasured = CleanerLogic.fillingMissingSizes(scan.hits.map(\.item), from: previousMeasurements)
            for index in scan.hits.indices { scan.hits[index].item = remeasured[index] }
            scan.complete = true; self.result = scan; self.persist(force: true)
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("smart-progressive-count:total=\(scan.hits.count) known=\(scan.hits.filter { ($0.item.bytes ?? 0) > 0 }.count)")
            #endif
        }
    }

    // PHAsset metadata enumeration may block the Photos daemon; never hold
    // SwiftUI's main actor or spin forever if that daemon is unavailable.
    private nonisolated static func snapshotAssets(scope: CleanerSmartScope) async -> [PHAsset]? {
        await withCheckedContinuation { continuation in
            let once = CleanerTimedResult<[PHAsset]>(continuation)
            let queue = DispatchQueue.global(qos: .utility)
            queue.asyncAfter(deadline: .now() + 45) { _ = once.complete(nil) }
            queue.async {
                let fetched = PHAsset.fetchAssets(with: nil)
                var assets: [PHAsset] = []
                assets.reserveCapacity(fetched.count)
                for index in 0..<fetched.count {
                    guard once.isPending else { return }
                    let asset = fetched.object(at: index)
                    if scope.includes(asset) { assets.append(asset) }
                }
                assets.sort { $0.localIdentifier < $1.localIdentifier }
                _ = once.complete(assets)
            }
        }
    }

    private nonisolated static func evaluate(_ asset: PHAsset, scope: CleanerSmartScope,
                                             requested: Set<CleanerSmartCategory>, network: Bool) async -> CleanerSmartDelta {
        guard !Task.isCancelled, !asset.isHidden else { return CleanerSmartDelta() }
        var delta = CleanerSmartDelta()
        if asset.isFavorite { delta.favorite = asset.localIdentifier }
        var labels = Set<CleanerSmartCategory>()
        if !requested.isEmpty {
            // Videos are classified by their Photos poster frame, not their entire duration.
            var picture = await PhotoCleanerModel.localThumbnail(asset, allowNetwork: false, side: 1600)
            if picture == nil && asset.mediaType == .image {
                picture = await PhotoCleanerModel.smallLocalOriginalThumbnail(asset, side: 1600)
            }
            if picture == nil && network { picture = await PhotoCleanerModel.localThumbnail(asset, allowNetwork: true, side: 1600) }
            guard let image = picture, let cg = image.cgImage, !Task.isCancelled else {
                #if DEBUG && targetEnvironment(simulator)
                CleanerStageQA.record("smart-preview-unavailable")
                #endif
                delta.unreadable = true; return delta
            }
            let orientation: CGImagePropertyOrientation
            switch image.imageOrientation {
            case .up: orientation = .up
            case .down: orientation = .down
            case .left: orientation = .left
            case .right: orientation = .right
            case .upMirrored: orientation = .upMirrored
            case .downMirrored: orientation = .downMirrored
            case .leftMirrored: orientation = .leftMirrored
            case .rightMirrored: orientation = .rightMirrored
            @unknown default: orientation = .up
            }
            let classified = await CleanerSmartClassifier.classify(image: cg, requested: requested, orientation: orientation)
            #if DEBUG && targetEnvironment(simulator)
            CleanerStageQA.record("smart-classification: \(cg.width)x\(cg.height) ocr=\(classified.ocrSucceeded) verified=\(classified.scanSucceeded) matches=\(classified.categories.count)")
            #endif
            labels = classified.categories.intersection(requested)
            delta.unreadable = !classified.scanSucceeded
            delta.usedAI = classified.usedAppleIntelligence
            guard !labels.isEmpty else { return delta }
        }
        let category: CleanerCategory = scope == .screenshots || asset.mediaSubtypes.contains(.photoScreenshot) ? .screenshots : (asset.mediaType == .video ? .videos : .gallery)
        delta.hit = CleanerSmartHit(item: PhotoCleanerModel.entry(asset, category, bytes: nil), labels: labels)
        return delta
    }
}

@MainActor
private struct CleanerSmartView: View {
    @ObservedObject var parent: PhotoCleanerModel
    @StateObject private var model = CleanerSmartModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var scanReduceMotion: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-qa-stable-scan") { return true }
        #endif
        return reduceMotion
    }
    @State private var review = false
    @State private var editFilters = false
    private func tr(_ key: String) -> String { AppLanguage.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                if !model.scanning && (model.result == nil || editFilters) {
                Section {
                    Picker(tr("Photothèque"), selection: $model.scope) {
                        ForEach(CleanerSmartScope.allCases) { scope in Text(tr(scope.title)).tag(scope) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("smart-scope")
                    Toggle(tr("Tous les éléments"), isOn: $model.all).accessibilityIdentifier("smart-all")
                    Toggle(tr("Inclure les éléments iCloud"), isOn: $model.allowNetwork).accessibilityIdentifier("smart-icloud-sizes")
                    Text(tr("Cela peut télécharger les aperçus et les originaux depuis iCloud. Utilisez de préférence le Wi-Fi."))
                        .font(.caption).foregroundStyle(.secondary)
                    if !model.scanning {
                        Button { editFilters = false; model.start() } label: { Text(tr("Scanner")).font(.headline).frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.all && model.filters.isEmpty)
                            .accessibilityIdentifier("smart-scan")
                    }
                    Group {
                        ForEach(CleanerSmartCategory.allCases) { filter in
                            Button {
                                if model.all { model.filters = [filter]; model.all = false }
                                else if model.filters.contains(filter) { model.filters.remove(filter) } else { model.filters.insert(filter) }
                            } label: {
                                HStack {
                                    Label(tr(filter.title), systemImage: filter.symbol)
                                    Spacer()
                                    Image(systemName: !model.all && model.filters.contains(filter) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(!model.all && model.filters.contains(filter) ? Color.blue : Color.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(!model.all && model.filters.contains(filter) ? .isSelected : [])
                                .accessibilityIdentifier("smart-filter-\(filter.rawValue)")
                        }
                    }
                } header: { Text(tr("Choisissez ce que vous recherchez.")) } footer: {
                    Text(tr("Vision et Apple Intelligence si disponible. Les mots de passe et textes reconnus ne sont pas conservés."))
                    Text(tr("Pour les vidéos, seule l’image d’aperçu est classée."))
                }.disabled(model.scanning)
                }
                if model.scanning {
                    Section {
                        VStack(spacing: 12) {
                            CleanerScanningIllustration(active: scenePhase == .active && !model.awaitingPermission, reduceMotion: scanReduceMotion)
                            Text(tr(model.awaitingPermission ? "Accès Photos nécessaire" : "Scan en cours…")).font(.headline)
                            if let result = model.result, result.total > 0 {
                                ProgressView(value: Double(result.checked), total: Double(result.total))
                                Text("\(result.checked) / \(result.total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text(AppLanguage.format("%lld élément(s) trouvé(s)", locale: locale, Int64(result.hits.count))).font(.headline)
                            } else { ProgressView() }
                            Button(tr("Annuler le scan")) { model.stop() }
                        }.frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                } else {
                    Section {
                        if model.denied { Label(tr("Accès Photos nécessaire"), systemImage: "lock").foregroundStyle(.secondary) }
                        if model.preparationFailed { Label(tr("Certains éléments ou catégories n’ont pas pu être vérifiés."), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                        if model.limited { Label(tr("Accès limité aux photos autorisées"), systemImage: "lock").foregroundStyle(.secondary) }
                    }
                    if let result = model.result {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.format("%lld élément(s) trouvé(s)", locale: locale, Int64(result.hits.count))).font(.headline)
                                    .accessibilityIdentifier("smart-result-count")
                                Text(verbatim: cleanerSizeLabel(result.hits.map(\.item), locale: locale)).font(.largeTitle.bold()).monospacedDigit()
                                    .accessibilityIdentifier("smart-result-size")
                                Text(tr(result.scope.title)).font(.caption).foregroundStyle(.secondary)
                                Text("\(result.checked) / \(result.total)").font(.caption).foregroundStyle(.secondary)
                                if model.measuringSizes {
                                    HStack {
                                        ProgressView()
                                        Text(tr("Mesure des tailles…")).font(.caption)
                                        Spacer()
                                        Text("\(result.hits.filter { ($0.item.bytes ?? 0) > 0 }.count) / \(result.hits.count)")
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        Button(tr("Annuler")) { model.stopSizes() }
                                    }.accessibilityIdentifier("smart-size-progress")
                                } else if result.hits.contains(where: { $0.item.bytes == nil }) {
                                    Button(tr("Mesurer les tailles manquantes")) {
                                        model.startSizes(retryUnknown: !model.hasPendingSizes)
                                    }.accessibilityIdentifier("smart-resume-sizes")
                                }
                                if result.hits.contains(where: { $0.item.bytes == nil }) {
                                    Text(AppLanguage.format("%lld taille(s) inconnue(s)", locale: locale, Int64(result.hits.filter { $0.item.bytes == nil }.count)))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if result.unreadable > 0 { Text(tr("Certains éléments ou catégories n’ont pas pu être vérifiés.")).font(.caption).foregroundStyle(.secondary) }
                                if model.changed { Text(tr("Résultats sauvegardés. La photothèque a changé ; actualisez le scan si nécessaire.")).font(.caption).foregroundStyle(.secondary) }
                                if !result.complete { Button(tr("Reprendre le scan")) { editFilters = false; model.start(resume: true) } }
                                Button(tr(editFilters ? "Masquer les filtres" : "Modifier les filtres")) { editFilters.toggle() }.accessibilityIdentifier("smart-edit-filters")
                            }
                            if !result.hits.isEmpty {
                                Button { model.stopSizes(); review = true } label: {
                                    Label(tr("Vérifier la sélection"), systemImage: "square.grid.3x3").frame(maxWidth: .infinity)
                                }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("smart-review")
                            }
                            if !result.all {
                                ForEach(CleanerSmartCategory.allCases.filter { result.filters.contains($0) }) { filter in
                                    HStack {
                                        Label(tr(filter.title), systemImage: filter.symbol)
                                        Spacer(); Text("\(result.hits.filter { $0.labels.contains(filter) }.count)").monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } header: { Text(tr("Résultats du scan")) } footer: {
                            Text(tr("Les correspondances sont des suggestions. Vérifiez-les avant de supprimer."))
                            Text(tr("Les tailles connues ne garantissent pas la place libérée immédiatement."))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: tr("Tri intelligent"))).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Fermer")) { model.stop(); dismiss() } } }
            .task {
                model.restore()
                model.reuseSizes(from: parent.gallery + parent.entries)
                if model.result?.complete == true { model.startSizes() }
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("--cleaner-progressive-proof") {
                    if let saved = model.result, saved.complete {
                        CleanerStageQA.record("smart-progressive-restored:total=\(saved.hits.count) known=\(saved.hits.filter { ($0.item.bytes ?? 0) > 0 }.count)")
                    } else {
                        model.scope = .gallery; model.all = true
                        model.allowNetwork = false; model.start()
                    }
                }
                #endif
            }
            .onDisappear { model.stop() }
            .onChange(of: model.scanning) { _, active in
                if !active { model.reuseSizes(from: parent.gallery + parent.entries) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.stop() }
                if phase == .active { model.checkAccess() }
            }
            .sheet(isPresented: $review) {
                if let result = model.result {
                    let revisions = Set(result.hits.map { CleanerReference(id: $0.id, modified: $0.item.modified) })
                    let gallery = CleanerLogic.fillingMissingSizes(result.hits.map(\.item), from: parent.gallery + parent.entries)
                    let candidates = CleanerLogic.fillingMissingSizes(parent.entries.filter {
                        revisions.contains(CleanerReference(id: $0.id, modified: $0.modified))
                    }, from: gallery)
                    CleanerReviewView(category: .gallery, candidates: candidates, gallery: gallery,
                        protectedIDs: parent.protectedIDs.union(result.favorites), limited: model.limited, demo: false, restrictedScope: true,
                        onMeasured: { values in model.applySizes(values); parent.applyMeasuredSizes(values) },
                        delete: { items in try await parent.remove(items); model.remove(Set(items.map(\.id))) }, finished: { review = false })
                }
            }
        }
    }
}




#if DEBUG && targetEnvironment(simulator)
// Native simulator-only entry into the real smart-scan screen; no mocked
// PhotoKit results, no production permission override, no deletion.
@MainActor
struct CleanerProgressiveProofView: View {
    var body: some View { CleanerSmartView(parent: PhotoCleanerModel.shared) }
}
#endif
