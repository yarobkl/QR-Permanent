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
    @Published var access: CleanerAccess = .notRequested
    @Published var scanning = false
    @Published var awaitingPermission = false
    @Published var checked = 0
    @Published var total = 0
    @Published var skipped = 0
    @Published var hasResult = false
    @Published var comparing = false
    @Published var visualLimited = false
    @Published var visualSkipped = 0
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
        scanning = true; checked = 0; total = 0; skipped = 0; hasResult = false; entries = []; comparing = false; visualLimited = false; visualSkipped = 0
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
                permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                self.awaitingPermission = false
            }
            guard !Task.isCancelled else { return }
            guard permission == .authorized || permission == .limited else { self.access = .denied; return }
            self.access = permission == .limited ? .limited : .granted
            let result = PHAsset.fetchAssets(with: nil)
            self.total = result.count
            var found: [CleanerEntry] = [], fingerprints: [CleanerFingerprint] = []
            for index in 0..<result.count {
                guard !Task.isCancelled else { return }
                let asset = result.object(at: index)
                if !asset.isHidden {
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
                      let feature = CleanerVisualMatcher.observation(cg, orientation: orientation) else { return nil as (UInt64, VNFeaturePrintObservation)? }
                return (hash, feature)
            }.value
            guard let (hash, feature) = match else { visualSkipped += 1; continue }
            let width = max(1, asset.pixelWidth), height = max(1, asset.pixelHeight)
            candidates.append(CleanerVisualCandidate(photo: photo, pixels: Int64(width) * Int64(height),
                aspect: Double(width) / Double(height), hash: hash))
            observations[photo.id] = feature
        }
        visualSkipped += max(0, bounded.count - assets.count)
        guard !Task.isCancelled else { return [] }
        let finalCandidates = candidates, finalObservations = observations
        return await Task.detached(priority: .utility) {
            CleanerLogic.similar(finalCandidates, exact: exact) { a, b in
                guard let first = finalObservations[a], let second = finalObservations[b] else { return nil }
                return CleanerVisualMatcher.distance(first, second)
            }
        }.value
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
        guard !items.isEmpty else { throw CleanerError.changed }
        #if DEBUG && targetEnvironment(simulator)
        if demo {
            if ProcessInfo.processInfo.arguments.contains("--cleaner-fixture-deny-delete") { throw CleanerError.simulated }
            let removed = Set(items.map(\.id))
            entries.removeAll { removed.contains($0.id) || $0.keeper.map { removed.contains($0.id) } == true }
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
                } else if model.access == .denied {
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
                            Text(tr("Les tailles connues ne garantissent pas la place libérée immédiatement."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 7)
                    }
                    if model.access == .limited {
                        Section { Label(tr("Accès limité aux photos autorisées"), systemImage: "lock").foregroundStyle(.secondary) }
                    }
                    Section {
                        ForEach(CleanerCategory.allCases) { group in
                            let count = model.entries.filter { $0.category == group }.count
                            Button { category = group } label: {
                                HStack {
                                    Label(tr(group.title), systemImage: group.symbol)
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
                    if model.entries.isEmpty { Text(tr("Aucun élément à trier")).foregroundStyle(.secondary) }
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
                CleanerReviewView(category: selected, initial: model.entries.filter { $0.category == selected },
                    demo: model.demo, delete: { try await model.remove($0) }, finished: {
                        category = nil
                        message = tr("Sélection supprimée. Photos peut la conserver dans Supprimées récemment.")
                    })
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
    @State private var image: UIImage?
    @State private var failed = false
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if demo {
                VStack(spacing: 8) {
                    Image(systemName: item.category.symbol).font(.system(size: small ? 20 : 54))
                    if !small { Text(AppLanguage.text("Photo de test", locale: locale)).font(.subheadline) }
                }.foregroundStyle(.blue).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                Label(AppLanguage.text("Aperçu indisponible", locale: locale), systemImage: "photo.badge.exclamationmark")
                    .font(.caption).foregroundStyle(.secondary)
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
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
    let category: CleanerCategory
    let demo: Bool
    let delete: ([CleanerEntry]) async throws -> Void
    let finished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var deck: CleanerDeck
    @State private var review = false
    @State private var drag = CGSize.zero
    @State private var readyID: String?
    @State private var readyKeeperID: String?
    @State private var busy = false
    @State private var issue = false
    @State private var discard = false
    @State private var enlargedReference: CleanerEntry?

    init(category: CleanerCategory, initial: [CleanerEntry], demo: Bool,
         delete: @escaping ([CleanerEntry]) async throws -> Void, finished: @escaping () -> Void) {
        self.category = category; self.demo = demo; self.delete = delete; self.finished = finished
        _deck = State(initialValue: CleanerDeck(items: initial))
    }

    private func tr(_ key: String) -> String { AppLanguage.text(key, locale: locale) }
    private var ready: Bool {
        guard let item = deck.current, item.id == readyID else { return false }
        return item.category != .similar || (item.keeper != nil && readyKeeperID == item.keeper?.id)
    }

    var body: some View {
        NavigationStack {
            Group {
                if review { reviewList }
                else { deckPage }
            }
            .navigationTitle(Text(verbatim: tr(review ? "Vérifier la sélection" : category.title)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(review ? "Retour" : "Fermer")) {
                        if review { review = false }
                        else if deck.selected.isEmpty { dismiss() }
                        else { discard = true }
                    }.disabled(busy)
                }
                if !review {
                    ToolbarItem(placement: .primaryAction) {
                        Button { _ = deck.undo(); readyID = nil; resetDrag() } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }.disabled(!deck.canUndo).accessibilityLabel(tr("Annuler le dernier geste"))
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
            .interactiveDismissDisabled(busy || !deck.selected.isEmpty)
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
                    ProgressView(value: Double(deck.index), total: Double(max(1, deck.items.count)))
                        .tint(.blue)
                    deckHeader
                    if let item = deck.current {
                        if item.category == .similar, let keeper = item.keeper {
                            comparisonHeader(keeper)
                        }
                        swipeCard(item, height: max(180, min(440, geometry.size.height -
                            (item.category == .similar ? 380 : 258))))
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
                            Text(AppLanguage.format("Conservés : %lld", locale: locale, Int64(deck.items.count - deck.selected.count)))
                                .font(.headline).accessibilityIdentifier("cleaner-kept-count")
                            Text(tr("Vérifiez les éléments sélectionnés avant de supprimer."))
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 36)
                    }
                }
                .frame(maxWidth: 620)
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { deckFooter }
        }
        .background(Color(uiColor: .systemGroupedBackground))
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
                Text(tr("Espace récupérable estimé")).font(.caption)
                    .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            if deck.selected.contains(where: { $0.bytes == nil }) {
                Text(tr("Certaines tailles sont inconnues.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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

    private func swipeCard(_ item: CleanerEntry, height: CGFloat) -> some View {
        CleanerPreview(item: item, demo: demo, loaded: { value in
            if deck.current?.id == item.id { readyID = value ? item.id : nil }
        })
        .id(item.id)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.quaternary))
        .overlay(alignment: .top) {
            if abs(drag.width) > 25 {
                Label(tr(drag.width > 0 ? "À supprimer" : "Garder"),
                      systemImage: drag.width > 0 ? "trash" : "checkmark")
                    .font(.headline).padding(10)
                    .foregroundStyle(drag.width > 0 ? Color.red : Color.blue)
                    .background(.regularMaterial, in: Capsule())
                    .padding(12).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .offset(x: drag.width, y: drag.height / 5)
        .rotationEffect(.degrees(Double(drag.width / 28)))
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 12).onChanged { value in
            if abs(value.translation.width) > abs(value.translation.height) { drag = value.translation }
        }.onEnded { value in
            let horizontal = abs(value.translation.width) > abs(value.translation.height)
            if horizontal && value.translation.width > 70 && ready { choose(.mark) }
            else if horizontal && value.translation.width < -70 { choose(.keep) }
            else { resetDrag() }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Aperçu"))
        .accessibilityIdentifier("cleaner-card")
    }

    private var deckFooter: some View {
        VStack(spacing: 9) {
            if deck.current != nil {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 8) { keepButton; markButton }
                } else {
                    HStack(spacing: 12) { keepButton; markButton }
                }
                Text(tr("À gauche : garder · À droite : supprimer"))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Button { review = true } label: {
                Text(tr("Vérifier la sélection"))
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(deck.selected.isEmpty).accessibilityIdentifier("cleaner-review")
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private var keepButton: some View {
        Button { choose(.keep) } label: {
            Label(tr("Garder"), systemImage: "checkmark")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered).tint(.blue).controlSize(.large)
        .accessibilityIdentifier("cleaner-keep")
    }

    private var markButton: some View {
        Button { choose(.mark) } label: {
            Label(tr("À supprimer"), systemImage: "trash")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.bordered).tint(.red).controlSize(.large)
        .disabled(!ready).accessibilityIdentifier("cleaner-mark")
    }

    private var reviewList: some View {
        List {
            Section {
                Text(AppLanguage.format("%lld élément(s) sélectionné(s)", locale: locale, Int64(deck.selected.count)))
                    .font(.headline).accessibilityIdentifier("cleaner-review-count")
                Text(CleanerLogic.estimatedBytes(deck.selected), format: .byteCount(style: .file))
                    .font(.title2.bold())
                Text(tr("Taille estimée des fichiers sélectionnés.")).font(.caption).foregroundStyle(.secondary)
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
                Button(tr("Confirmer dans Photos"), role: .destructive) {
                    let selected = deck.selected
                    guard !selected.isEmpty else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await delete(selected); finished() }
                        catch { issue = true }
                    }
                }.disabled(busy || deck.selected.isEmpty).accessibilityIdentifier("cleaner-confirm")
                if busy { ProgressView() }
            }
        }.disabled(busy).listStyle(.insetGrouped)
    }

    private func choose(_ choice: CleanerDeck.Decision) {
        if choice == .mark && !ready { resetDrag(); return }
        let apply = { _ = deck.choose(choice); drag = .zero; readyID = nil }
        if reduceMotion { apply() } else { withAnimation(.easeOut(duration: 0.18), apply) }
    }
    private func resetDrag() {
        if reduceMotion { drag = .zero } else { withAnimation(.spring(response: 0.28)) { drag = .zero } }
    }
}
