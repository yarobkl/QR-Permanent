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

private enum CleanerError: Error { case changed, unavailable, simulated }

private final class CleanerImageResult: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UIImage?, Never>?
    init(_ continuation: CheckedContinuation<UIImage?, Never>) { self.continuation = continuation }
    func complete(_ image: UIImage?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: image)
    }
}

@MainActor
private final class PhotoCleanerModel: ObservableObject {
    @Published var entries: [CleanerEntry] = []
    @Published var gallery: [CleanerEntry] = []
    @Published var protectedIDs = Set<String>()
    @Published var access: CleanerAccess = .notRequested
    @Published var scanning = false
    @Published var awaitingPermission = false
    @Published var permissionDelayed = false
    @Published var checked = 0
    @Published var total = 0
    @Published var skipped = 0
    @Published var hasResult = false
    @Published var comparing = false
    @Published var visualLimited = false
    @Published var visualSkipped = 0
    #if DEBUG && targetEnvironment(simulator)
    @Published var realPhotoQAEvidence: String?
    #endif
    private var task: Task<Void, Never>?

    // Fixture is available only in the debug simulator. It never uses PhotoKit.
    var demo: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--cleaner-fixture") }
        #else
        return false
        #endif
    }

    func start() {
        guard !scanning else { return }
        scanning = true; permissionDelayed = false; checked = 0; total = 0; skipped = 0; hasResult = false; entries = []; gallery = []; protectedIDs = []; comparing = false; visualLimited = false; visualSkipped = 0
        task = Task { [weak self] in
            guard let self else { return }
            defer { self.scanning = false; self.awaitingPermission = false; self.comparing = false; self.task = nil }
            #if DEBUG && targetEnvironment(simulator)
            if self.demo {
                self.runFixture()
                return
            }
            #endif
            var permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if permission == .notDetermined {
                self.awaitingPermission = true
                // Ask iOS once, then observe its actual authorization state. A
                // missing framework callback must not trap the UI in an eternal scan.
                PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in }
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
            let result = PHAsset.fetchAssets(with: nil)
            self.total = result.count
            var found: [CleanerEntry] = [], fingerprints: [CleanerFingerprint] = []
            var gallery: [CleanerEntry] = [], protectedIDs = Set<String>()
            for index in 0..<result.count {
                guard !Task.isCancelled else { return }
                let asset = result.object(at: index)
                if !asset.isHidden {
                    if asset.mediaType == .image {
                        // Gallery includes all visible authorized images, even non-candidates.
                        gallery.append(Self.entry(asset, .gallery, bytes: nil))
                        if asset.isFavorite { protectedIDs.insert(asset.localIdentifier) }
                    }
                    if asset.mediaType == .image && asset.mediaSubtypes.contains(.photoScreenshot) {
                        if !asset.isFavorite {
                            let resource = PHAssetResource.assetResources(for: asset).first { $0.type == .photo }
                            let digest: (String, Int64)?
                            if let resource { digest = await Self.digest(resource) } else { digest = nil }
                            found.append(Self.entry(asset, .screenshots, bytes: digest?.1))
                            if digest == nil { self.skipped += 1 }
                        }
                    } else if asset.mediaType == .image && !asset.mediaSubtypes.contains(.photoLive) {
                        // Only unedited, single-resource photos qualify for exact comparison.
                        let resources = PHAssetResource.assetResources(for: asset)
                        if resources.count == 1, let resource = resources.first, resource.type == .photo,
                           let (hash, bytes) = await Self.digest(resource) {
                            fingerprints.append(CleanerFingerprint(id: asset.localIdentifier, digest: hash, bytes: bytes,
                                created: asset.creationDate, modified: asset.modificationDate, favorite: asset.isFavorite))
                        } else { self.skipped += 1 }
                    } else if asset.mediaType == .video && !asset.isFavorite {
                        if let bytes = await Self.videoBytes(asset) {
                            if bytes >= CleanerLogic.largeVideoBytes {
                                found.append(Self.entry(asset, .videos, bytes: bytes))
                            }
                        } else { self.skipped += 1 }
                    }
                }
                self.checked = index + 1
                // Allow updates and cancellation even for an all-metadata pass.
                if index % 20 == 0 { await Task.yield() }
            }
            guard !Task.isCancelled else { return }
            let exact = CleanerLogic.duplicates(fingerprints)
            self.comparing = true
            let similar = await self.visualSuggestions(fingerprints, exact: exact)
            guard !Task.isCancelled else { return }
            self.entries = found + exact + similar
            let bytes = Dictionary(fingerprints.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
            self.gallery = gallery.map { item in
                CleanerEntry(id: item.id, category: .gallery, bytes: bytes[item.id], created: item.created,
                    modified: item.modified, keeper: nil)
            }.sorted { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
            self.protectedIDs = protectedIDs.union(self.entries.compactMap { $0.keeper?.id })
            self.hasResult = true
        }
    }

    private func visualSuggestions(_ photos: [CleanerFingerprint], exact: [CleanerEntry]) async -> [CleanerEntry] {
        let excluded = Set(exact.map(\.id) + exact.compactMap { $0.keeper?.id })
        let eligible = photos.filter { !excluded.contains($0.id) }.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            return ($0.created ?? .distantPast) > ($1.created ?? .distantPast)
        }
        visualLimited = eligible.count > CleanerLogic.visualLimit
        let bounded = Array(eligible.prefix(CleanerLogic.visualLimit))
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: bounded.map(\.id), options: nil)
        let metadata = Dictionary(uniqueKeysWithValues: bounded.map { ($0.id, $0) })
        var candidates: [CleanerVisualCandidate] = []
        var observations: [String: VNFeaturePrintObservation] = [:]
        for index in 0..<assets.count {
            guard !Task.isCancelled else { return [] }
            let asset = assets.object(at: index)
            guard let photo = metadata[asset.localIdentifier],
                  photo.modified == asset.modificationDate, !asset.isHidden,
                  let image = await Self.localThumbnail(asset), let cg = image.cgImage else {
                visualSkipped += 1; continue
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
            let match = await Task.detached(priority: .utility) {
                guard let hash = CleanerVisualMatcher.hash(cg),
                      let colors = CleanerVisualMatcher.colorGrid(cg),
                      let feature = CleanerVisualMatcher.observation(cg, orientation: orientation) else { return nil as (UInt64, [UInt8], VNFeaturePrintObservation)? }
                return (hash, colors, feature)
            }.value
            guard let (hash, colors, feature) = match else { visualSkipped += 1; continue }
            let width = max(1, asset.pixelWidth), height = max(1, asset.pixelHeight)
            candidates.append(CleanerVisualCandidate(photo: photo, pixels: Int64(width) * Int64(height),
                aspect: Double(width) / Double(height), hash: hash, colorGrid: colors))
            observations[photo.id] = feature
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
        }
        #endif
        return suggestions
    }

    private static func localThumbnail(_ asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            let once = CleanerImageResult(continuation)
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 256, height: 256),
                contentMode: .aspectFit, options: options) { value, info in
                if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                once.complete(value)
            }
        }
    }

    func stop() { task?.cancel() }

    private static func entry(_ asset: PHAsset, _ category: CleanerCategory, bytes: Int64?) -> CleanerEntry {
        CleanerEntry(id: asset.localIdentifier, category: category, bytes: bytes, created: asset.creationDate,
            modified: asset.modificationDate, keeper: nil)
    }

    private static func digest(_ resource: PHAssetResource) async -> (String, Int64)? {
        let accumulator = CleanerDigestAccumulator()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().requestData(for: resource, options: options,
                dataReceivedHandler: { accumulator.append($0) },
                completionHandler: { error in continuation.resume(returning: error == nil ? accumulator.finish() : nil) })
        }
    }

    private static func videoBytes(_ asset: PHAsset) async -> Int64? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .original
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { item, _, _ in
                let size = (item as? AVURLAsset).flatMap { try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize }
                continuation.resume(returning: size.map(Int64.init))
            }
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
        protectedIDs = Set(entries.compactMap { $0.keeper?.id })
    }
    #endif
}

struct PhotoCleanerView: View {
    @StateObject private var model = PhotoCleanerModel()
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var category: CleanerCategory?
    @State private var message: String?

    private func tr(_ key: String) -> String { AppLanguage.text(key, locale: locale) }

    var body: some View {
        NavigationStack {
            List {
                if model.scanning {
                    Section {
                        ProgressView(value: Double(model.checked), total: Double(max(1, model.total)))
                        Text(tr(model.awaitingPermission ? "Accès Photos nécessaire" : (model.comparing ? "Comparaison visuelle…" : "Analyse en cours…"))).font(.headline)
                        Text("\(model.checked) / \(model.total)").monospacedDigit()
                        Button(tr("Annuler l’analyse"), role: .cancel) { model.stop() }
                            .accessibilityIdentifier("cleaner-stop")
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
                            Text(CleanerLogic.estimatedBytes(model.entries), format: .byteCount(style: .file))
                                .font(.largeTitle.bold()).monospacedDigit()
                                .accessibilityIdentifier("cleaner-total")
                            Text(AppLanguage.format("%lld élément(s) analysé(s)", locale: locale, Int64(model.checked)))
                                .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("cleaner-checked")
                            #if DEBUG && targetEnvironment(simulator)
                            if let evidence = model.realPhotoQAEvidence {
                                Text(verbatim: evidence).font(.system(size: 1)).lineLimit(1)
                                    .accessibilityLabel(Text(verbatim: evidence))
                                    .accessibilityIdentifier("cleaner-real-pair-evidence")
                            }
                            #endif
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
                                    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }.disabled(count == 0).foregroundStyle(.primary)
                                .accessibilityIdentifier("cleaner-category-\(group.rawValue)")
                                .accessibilityValue(String(count))
                        }
                    } footer: {
                        Text(tr("Les favoris sont conservés. Une copie de chaque doublon exact est protégée."))
                    }
                    if model.entries.isEmpty && model.gallery.isEmpty { Text(tr("Aucun élément à trier")).foregroundStyle(.secondary) }
                    if model.skipped > 0 {
                        Section { Text(tr("Certains fichiers iCloud, modifiés ou indisponibles n’ont pas pu être comparés.")).foregroundStyle(.secondary) }
                    }
                    if model.visualLimited {
                        Section { Text(tr("Comparaison visuelle limitée à 1 000 photos locales prioritaires.")).foregroundStyle(.secondary) }
                    }
                    if model.visualSkipped > 0 {
                        Section { Text(tr("Certaines photos n’ont pas pu être comparées visuellement.")).foregroundStyle(.secondary) }
                    }
                    Section { Button(tr("Analyser à nouveau")) { model.start() }.accessibilityIdentifier("cleaner-rescan") }
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44, weight: .light)).foregroundStyle(.blue)
                            Text(tr("Faites de la place")).font(.title2.bold())
                            Text(tr("Retrouvez vos captures, doublons exacts, photos similaires et vidéos lourdes.")).foregroundStyle(.secondary)
                            Button { model.start() } label: {
                                Text(tr("Analyser mes photos")).font(.headline).frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("cleaner-scan")
                        }.padding(.vertical, 12)
                    } footer: {
                        Text(tr("Analyse sur votre iPhone. Aucune suppression sans votre confirmation."))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: tr("Nettoyer")))
            .sheet(item: $category) { selected in
                CleanerReviewView(category: selected, candidates: model.entries, gallery: model.gallery,
                    protectedIDs: model.protectedIDs, limited: model.access == .limited,
                    demo: model.demo, delete: { try await model.remove($0) }, finished: { category = nil })
            }
            .alert(tr("Nettoyer"), isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button(tr("OK")) { message = nil }
            } message: { Text(message ?? "") }
        }
    }
}

private struct CleanerPreview: View {
    let item: CleanerEntry
    let demo: Bool
    var small = false
    var loaded: ((Bool) -> Void)? = nil
    var slate = false
    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if demo {
                VStack(spacing: 8) {
                    Image(systemName: item.category.symbol).font(.system(size: small ? 20 : 54))
                    if !small { Text(AppLanguage.text("Photo de test", locale: locale)).font(.subheadline) }
                }.foregroundStyle(slate ? Color.white : Color.blue).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Label(AppLanguage.text("Aperçu indisponible", locale: locale), systemImage: "photo.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.secondary)
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(slate ? Color(red: 0.09, green: 0.16, blue: 0.25) : Color(uiColor: .secondarySystemGroupedBackground))
        .task(id: item.id) {
            image = nil; failed = false; loaded?(false)
            if demo { loaded?(true); return }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
            guard let asset = assets.firstObject else { failed = true; return }
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = false
            let target = small ? CGSize(width: 120, height: 120) : CGSize(width: 900, height: 1200)
            let result: UIImage? = await withCheckedContinuation { continuation in
                let once = CleanerImageResult(continuation)
                PHImageManager.default().requestImage(for: asset, targetSize: target, contentMode: .aspectFit, options: options) { value, info in
                    if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
                    once.complete(value)
                }
            }
            guard !Task.isCancelled else { return }
            image = result; failed = (result == nil); loaded?(result != nil)
        }
    }
}

private struct CleanerReviewView: View {
    let demo: Bool
    let limited: Bool
    let delete: ([CleanerEntry]) async throws -> Void
    let finished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var deck: CleanerSession
    @State private var completed: [CleanerEntry]? = nil
    @State private var showSuccess = false
    @State private var binProgress = false
    @State private var review = false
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

    init(category: CleanerCategory, candidates: [CleanerEntry], gallery: [CleanerEntry],
         protectedIDs: Set<String>, limited: Bool, demo: Bool,
         delete: @escaping ([CleanerEntry]) async throws -> Void, finished: @escaping () -> Void) {
        self.demo = demo; self.limited = limited; self.delete = delete; self.finished = finished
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
            .confirmationDialog(tr("Abandonner la sélection ?"), isPresented: $discard, titleVisibility: .visible) {
                Button(tr("Abandonner"), role: .destructive) { dismiss() }
                Button(tr("Annuler"), role: .cancel) {}
            }
            .alert(tr("Suppression non effectuée"), isPresented: $issue) {
                Button(tr("OK")) {}
            } message: {
                Text(tr("La sélection est conservée. Vérifiez l’accès Photos ou relancez l’analyse si la photothèque a changé."))
            }
        }
    }

    private var deckPage: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 12) {
                    scopePicker
                    deckHeader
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
                .frame(maxWidth: 620)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { deckFooter(width: min(620, geometry.size.width) - 32) }
        }
        .background(Color(uiColor: .systemGroupedBackground))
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
                Text(CleanerLogic.estimatedBytes(deck.selected), format: .byteCount(style: .file))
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
            if deck.current != nil {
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
            Button { review = true } label: {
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
                    Text(CleanerLogic.estimatedBytes(deck.selected), format: .byteCount(style: .file))
                        .font(.largeTitle.bold()).monospacedDigit()
                    Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption).foregroundStyle(.white.opacity(0.88))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(red: 0.03, green: 0.36, blue: 0.88), in: RoundedRectangle(cornerRadius: 18))
                if deck.selected.contains(where: { $0.bytes == nil }) {
                    Text(tr("Certaines tailles sont inconnues.")).font(.caption).foregroundStyle(.secondary)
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
                        }
                        Spacer()
                        Button { deck.unmark(item.id) } label: { Image(systemName: "minus.circle").font(.title2) }
                            .buttonStyle(.borderless).accessibilityLabel(tr("Retirer de la sélection"))
                            .accessibilityIdentifier("cleaner-unmark-\(item.id)")
                    }
                }
            }
            Section {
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
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await delete(selected); completed = selected; showSuccess = reduceMotion; binProgress = false }
                        catch { issue = true }
                    }
                } label: {
                    Text(tr("Confirmer dans Photos")).font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .disabled(busy || deck.selected.isEmpty).accessibilityIdentifier("cleaner-confirm")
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
                            .foregroundStyle(Color.green)
                            .padding(20)
                            .background(Color.green.opacity(0.09), in: Circle())
                            .accessibilityHidden(true)
                        Text(tr("Nettoyage terminé")).font(.title2.bold())
                        Text(AppLanguage.format("%lld élément(s) supprimé(s)", locale: locale, Int64(items.count))).font(.headline).accessibilityIdentifier("cleaner-success-count")
                        Text(tr("Sélection supprimée. Photos peut la conserver dans Supprimées récemment."))
                            .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
                        Divider()
                        Text(CleanerLogic.estimatedBytes(items), format: .byteCount(style: .file))
                            .font(.largeTitle.bold()).foregroundStyle(.blue).monospacedDigit()
                        Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption).foregroundStyle(.secondary)
                        if items.contains(where: { $0.bytes == nil }) { Text(tr("Certaines tailles sont inconnues.")).font(.caption).foregroundStyle(.secondary) }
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
            if reduceMotion { showSuccess = true; return }
            binProgress = true
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.28)) { showSuccess = true }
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
        withAnimation(.easeOut(duration: 0.27)) {
            drag = CGSize(width: choice == .mark ? offscreen : -offscreen, height: drag.height)
        }
        // Keep the lock bounded to the outgoing animation's duration, rather
        // than waiting for every implicit descendant animation to complete.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 290_000_000)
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
