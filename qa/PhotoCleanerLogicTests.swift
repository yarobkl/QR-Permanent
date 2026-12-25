import Foundation
#if canImport(Vision)
import Vision
import ImageIO
#endif

@main
struct PhotoCleanerLogicTests {
    static func main() {
        let d = Date(timeIntervalSince1970: 100), newer = Date(timeIntervalSince1970: 200)
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            guard condition() else { fatalError("FAILED: \(label)") }
            count += 1
            print("PASS \(label)")
        }
        let a = CleanerFingerprint(id: "a", digest: "hash", bytes: 42, created: d, modified: d, favorite: false)
        let b = CleanerFingerprint(id: "b", digest: "hash", bytes: 42, created: newer, modified: newer, favorite: false)
        let fav = CleanerFingerprint(id: "fav", digest: "hash", bytes: 42, created: d, modified: d, favorite: true)
        let unique = CleanerFingerprint(id: "unique", digest: "different", bytes: 42, created: d, modified: d, favorite: false)
        let differentBytes = CleanerFingerprint(id: "bytes", digest: "hash", bytes: 43, created: d, modified: d, favorite: false)
        let duplicate = CleanerLogic.duplicates([a,b])
        check(duplicate.count == 1, "exact duplicate")
        check(duplicate.first?.id == "a" && duplicate.first?.keeper?.id == "b", "newest copy protected")
        check(CleanerLogic.duplicates([a,b,fav]).allSatisfy{ $0.keeper?.id == "fav" }, "favorite is keeper")
        check(!CleanerLogic.duplicates([a,b,fav]).contains{$0.id == "fav"}, "favorite never candidate")
        check(CleanerLogic.duplicates([a,unique]).isEmpty, "different hashes excluded")
        check(CleanerLogic.duplicates([a,differentBytes]).isEmpty, "different lengths excluded")
        check(CleanerLogic.duplicates([a,a]).isEmpty, "same asset never treated as duplicate")
        let s = CleanerEntry(id: "s", category: .screenshots, bytes: 80, created: d, modified: d, keeper: nil)
        let v = CleanerEntry(id: "v", category: .videos, bytes: 55_000_000, created: d, modified: d, keeper: nil)
        let unknown = CleanerEntry(id: "unknown", category: .screenshots, bytes: nil, created: d, modified: d, keeper: nil)
        check(CleanerLogic.estimatedBytes([s,s,unknown]) == 80, "estimated total no double count or invented unknown")
        check(CleanerLogic.largeVideoBytes == 50_000_000, "large video threshold")
        var deck = CleanerDeck(items: [s,s,v,unknown])
        check(deck.items.count == 3, "unique deck")
        check(deck.choose(.mark) && deck.selected.map(\.id) == ["s"], "mark without deletion")
        check(deck.choose(.keep) && deck.selected.count == 1, "keep leaves selection unchanged")
        check(deck.undo() && deck.current?.id == "v", "undo keep")
        check(deck.choose(.mark) && deck.selected.count == 2, "mark second")
        check(deck.undo() && deck.selected.map(\.id) == ["s"], "undo mark")
        deck.unmark("s")
        check(deck.selected.isEmpty, "review can remove selection")
        check(deck.choose(.keep) && deck.choose(.keep) && deck.current == nil, "deck ends")
        check(!deck.choose(.mark), "cannot mark past end")
        check(CleanerSwipePolicy.decision(horizontal: 150, vertical: 8, predicted: 160, cardWidth: 350) == .mark, "long right swipe marks")
        check(CleanerSwipePolicy.decision(horizontal: -150, vertical: 8, predicted: -160, cardWidth: 350) == .keep, "long left swipe keeps")
        check(CleanerSwipePolicy.decision(horizontal: 20, vertical: 0, predicted: 240, cardWidth: 350) == nil, "small movement cancels despite velocity")
        check(CleanerSwipePolicy.decision(horizontal: -8, vertical: 0, predicted: 8, cardWidth: 350) == nil, "reversal to center cancels")
        check(CleanerSwipePolicy.decision(horizontal: 90, vertical: 120, predicted: 130, cardWidth: 350) == nil, "vertical or diagonal gesture cancels")
        check(CleanerSwipePolicy.decision(horizontal: 45, vertical: 4, predicted: 180, cardWidth: 350) == .mark, "deliberate right flick")
        check(CleanerSwipePolicy.decision(horizontal: 45, vertical: 4, predicted: -180, cardWidth: 350) == nil, "opposite velocity does not mark")
        check(CleanerSwipePolicy.decision(horizontal: .nan, vertical: 0, predicted: 0, cardWidth: 350) == nil, "nonfinite gesture rejected")

        let permitted = ["a":CleanerReference(id:"a",modified:d), "b":CleanerReference(id:"b",modified:newer), "s":CleanerReference(id:"s",modified:d)]
        check(CleanerLogic.deletionPreflight(duplicate,available:permitted,favorites:[]), "valid preflight")
        check(!CleanerLogic.deletionPreflight(duplicate,available:["a":permitted["a"]!],favorites:[]), "missing keeper blocks deletion")
        check(!CleanerLogic.deletionPreflight(duplicate,available:permitted,favorites:["a"]), "new favorite blocks deletion")
        check(!CleanerLogic.deletionPreflight(duplicate,available:["a":CleanerReference(id:"a",modified:newer),"b":permitted["b"]!],favorites:[]), "modified asset blocks deletion")
        check(!CleanerLogic.deletionPreflight([],available:permitted,favorites:[]), "empty batch blocked")
        check(!CleanerLogic.deletionPreflight([s,s],available:permitted,favorites:[]), "repeat IDs blocked")
        let keeperSelected = CleanerEntry(id: "b", category: .screenshots, bytes: 42, created: newer, modified: newer, keeper: nil)
        check(!CleanerLogic.deletionPreflight(duplicate + [keeperSelected],available:permitted,favorites:[]), "selecting keeper blocked")
        check(CleanerLogic.deletionPreflight([s],available:permitted,favorites:[]), "single screenshot valid only with confirmation")
        let keeper = CleanerEntry(id: "b", category: .gallery, bytes: 42, created: newer, modified: newer, keeper: nil)
        let genericDuplicate = CleanerEntry(id: "a", category: .gallery, bytes: 42, created: d, modified: d, keeper: nil)
        let ordinary = CleanerEntry(id: "ordinary", category: .gallery, bytes: nil, created: d, modified: d, keeper: nil)
        var session = CleanerSession(candidates: [s] + duplicate, gallery: [s, genericDuplicate, keeper, ordinary], protectedIDs: [], scope: .screenshots)
        check(session.choose(.mark) && session.selected.count == 1, "session marks screenshot")
        session.switchScope(.gallery)
        check(session.current?.id == "a" && session.current?.keeper?.id == "b", "gallery preserves duplicate metadata")
        check(session.choose(.mark) && session.selected.count == 2, "gallery mark shares selection")
        check(session.current?.id == "b" && !session.canMarkCurrent && !session.choose(.mark), "gallery protects keeper globally")
        check(session.choose(.keep), "protected photo may be kept")
        check(session.current?.id == "ordinary" && session.choose(.mark), "gallery includes ordinary photos")
        check(session.selected.count == 3 && CleanerLogic.estimatedBytes(session.selected) == 122, "cross-scope unique total, unknown size excluded")
        session.switchScope(.duplicates)
        check(session.current == nil && session.selected.count == 3, "already treated duplicate not repeated")
        check(session.undo() && session.scope == .gallery && session.current?.id == "ordinary", "undo returns to original scope")
        session.unmark("s")
        check(session.selected.map(\.id) == ["a"], "remove from review across filters")
        session.switchScope(.screenshots)
        check(session.current == nil, "unmark cannot silently re-add after scope switch")
        var bulk = CleanerSession(candidates: [s] + duplicate, gallery: [s, genericDuplicate, keeper, ordinary], protectedIDs: ["ordinary"], scope: .gallery)
        check(bulk.markAllInScope() && bulk.selected.count == 2, "bulk excludes favorite and keeper")
        check(!bulk.toggle("b") && !bulk.isMarked("b"), "protected keeper cannot be toggled")
        bulk.switchScope(.screenshots)
        check(bulk.allEligibleMarked && bulk.clearMarksInScope() && bulk.selected.map(\.id) == ["a"], "clear only active filter")
        check(bulk.undo() && bulk.selected.count == 2, "single undo restores previous batch")
        check(bulk.undo() && bulk.selected.isEmpty, "single undo clears bulk")
        let sameID = CleanerEntry(id: "a", category: .screenshots, bytes: 42, created: d, modified: d, keeper: nil)
        var overlap = CleanerSession(candidates: [sameID] + duplicate, gallery: [sameID,keeper], protectedIDs: [], scope: .screenshots)
        check(overlap.markAllInScope() && overlap.selected.first?.keeper?.id == "b", "bulk retains duplicate keeper constraint across categories")
        let sizeUnknown = CleanerEntry(id: "size", category: .screenshots, bytes: nil, created: d, modified: d, keeper: nil)
        let sizeKnown = CleanerEntry(id: "size", category: .gallery, bytes: 42, created: d, modified: d, keeper: nil)
        let sizeStale = CleanerEntry(id: "size", category: .gallery, bytes: 99, created: d, modified: newer, keeper: nil)
        let sizeOther = CleanerEntry(id: "other-size", category: .gallery, bytes: 500, created: d, modified: d, keeper: nil)
        check(CleanerLogic.fillingMissingSizes([sizeUnknown], from: [sizeKnown]).first?.bytes == 42, "same asset revision fills missing size")
        check(CleanerLogic.fillingMissingSizes([sizeUnknown], from: [sizeStale]).first?.bytes == nil, "changed photo revision cannot reuse prior bytes")
        check(CleanerLogic.fillingMissingSizes([sizeUnknown], from: [sizeOther]).first?.bytes == nil, "different asset cannot fill missing bytes")
        check(CleanerLogic.fillingMissingSizes([sizeKnown], from: [sizeUnknown]).first?.bytes == 42, "unknown cannot erase measured bytes")
        check(CleanerLogic.fillingMissingSizes([sizeUnknown], from: [sizeKnown.withBytes(0)]).first?.bytes == nil, "zero is not a measured original")
        // A 3,799-item screenshot gallery (as reported by the user) and the
        // full 15,247-item library must become selectable with nil sizes.
        for total in [3799, 15247] {
            let entries = (0..<total).map { index in
                CleanerEntry(id: "fixture-\(index)", category: .screenshots, bytes: nil, created: d, modified: d, keeper: nil)
            }
            let firstBatch = CleanerLogic.pendingSizeEntries(entries, attempted: [], limit: 12)
            check(entries.count == total && firstBatch.count == 12 && firstBatch.allSatisfy { $0.bytes == nil }, "metadata-first gallery \(total)")
            let tried = Set(firstBatch.map(\.id))
            let secondBatch = CleanerLogic.pendingSizeEntries(entries, attempted: tried, limit: 12)
            check(secondBatch.count == 12 && tried.isDisjoint(with: secondBatch.map(\.id)), "resume skips attempted originals \(total)")
            let measured = entries[0].withBytes(46_183)
            let mixed = CleanerLogic.fillingMissingSizes(entries, from: [measured])
            check(mixed[0].bytes == 46_183 && mixed[1].bytes == nil && CleanerLogic.estimatedBytes(mixed) == 46_183, "progressive exact subtotal \(total)")
            check(CleanerLogic.pendingSizeEntries(mixed, attempted: [], limit: 1).first?.id == entries[1].id, "known original excluded from measurement \(total)")
            check(CleanerLogic.pendingSizeEntries(entries, attempted: Set(entries.map(\.id)), limit: 12).isEmpty, "no automatic retry loop \(total)")
        }
        check(CleanerLogic.pendingSizeEntries([sizeUnknown, sizeUnknown], attempted: [], limit: 9).count == 1, "deduplicated measurement batch")
        var sizedReview = CleanerSession(candidates: [sizeUnknown], gallery: [sizeKnown], protectedIDs: [], scope: .screenshots)
        check(sizedReview.markAllInScope() && sizedReview.selected.first?.bytes == 42, "review keeps known gallery bytes for matching candidate")
        sizedReview.updateSizes(["size": 0])
        check(sizedReview.selected.first?.bytes == 42, "failed measurement leaves previous review size intact")
        var unresolvedReview = CleanerSession(candidates: [sizeUnknown], gallery: [sizeUnknown], protectedIDs: [], scope: .screenshots)
        check(unresolvedReview.markAllInScope() && unresolvedReview.selected.first?.bytes == nil, "unresolved originals are still honestly unknown")
        unresolvedReview.updateSizes(["size": 64])
        check(unresolvedReview.selected.first?.bytes == 64 && CleanerLogic.estimatedBytes(unresolvedReview.selected) == 64, "pre-delete retry updates exact review and completion snapshot")
        var coverage = CleanerCoverage()
        coverage.exactExpected = ["image-1", "image-2"]
        coverage.exactVerified = ["image-1"]
        coverage.videoExpected = ["video"]
        coverage.visualExpected = ["image-1", "image-2"]
        coverage.visualVerified = ["image-1"]
        coverage.visualAttempted = ["image-1"]
        check(coverage.status(.duplicates) == .partial, "zero exact suggestions cannot imply verification on partial originals")
        check(coverage.status(.videos) == .unverified, "unknown video has its own unverified status")
        coverage.videoVerified.insert("video")
        check(coverage.status(.videos) == .verified, "missing photo bytes never invalidate video coverage")
        check(coverage.status(.similar) == .partial, "visual limit cannot be displayed as zero verified")
        check(coverage.retryOriginalIDs(limit: 1) == ["image-2"], "retry only unresolved originals")
        coverage.originalRetried.insert("image-2")
        check(coverage.hasMoreWork, "remaining visual window can resume even after original retry")
        coverage.visualAttempted.insert("image-2"); coverage.visualVerified.insert("image-2"); coverage.visualWindows = 2
        check(!coverage.hasMoreWork && coverage.status(.similar) == .partial, "separate windows never claim exhaustive cross-window matches")
        let persistedCoverage = try! JSONDecoder().decode(CleanerCoverage.self, from: JSONEncoder().encode(coverage))
        check(persistedCoverage == coverage, "checkpoint persists coverage and retry history")
        coverage.remove(["image-2"])
        check(coverage.status(.duplicates) == .verified && !coverage.originalRetried.contains("image-2"), "removed original removed from coverage")
        var massiveCoverage = CleanerCoverage()
        massiveCoverage.exactExpected = Set((0..<15_247).map { "asset-\($0)" })
        massiveCoverage.exactVerified = Set((0..<15_000).map { "asset-\($0)" })
        let firstRetry = massiveCoverage.retryOriginalIDs(limit: 48)
        massiveCoverage.originalRetried.formUnion(firstRetry)
        let secondRetry = massiveCoverage.retryOriginalIDs(limit: 48)
        check(firstRetry.count == 48 && secondRetry.count == 48 && Set(firstRetry).isDisjoint(with: secondRetry), "15k library advances without repeating the prior originals")
        let beforeProgress = massiveCoverage
        massiveCoverage.originalRetried.formUnion(secondRetry)
        check(CleanerCoverage.shouldContinue(previous: beforeProgress, current: massiveCoverage, elapsed: 40, active: true, thermalOK: true, cancelled: false), "foreground auto-advances to next distinct window")
        check(!CleanerCoverage.shouldContinue(previous: massiveCoverage, current: massiveCoverage, elapsed: 40, active: true, thermalOK: true, cancelled: false), "unchanged coverage stops to avoid infinite retry")
        check(!CleanerCoverage.shouldContinue(previous: beforeProgress, current: massiveCoverage, elapsed: 480, active: true, thermalOK: true, cancelled: false), "foreground comparison pauses at session budget")
        check(!CleanerCoverage.shouldContinue(previous: beforeProgress, current: massiveCoverage, elapsed: 40, active: false, thermalOK: true, cancelled: false), "background pauses comparison")
        check(!CleanerCoverage.shouldContinue(previous: beforeProgress, current: massiveCoverage, elapsed: 40, active: true, thermalOK: false, cancelled: false), "thermal warning pauses comparison")
        check(!CleanerCoverage.shouldContinue(previous: beforeProgress, current: massiveCoverage, elapsed: 40, active: true, thermalOK: true, cancelled: true), "explicit pause stops auto-advancement")
        let many = (0..<15376).map { CleanerEntry(id: "item-\($0)", category: .gallery, bytes: nil, created: d, modified: d, keeper: nil) }
        var huge = CleanerSession(candidates: [], gallery: many, protectedIDs: ["item-1"], scope: .gallery)
        check(huge.markAllInScope() && huge.selected.count == 15375 && huge.undo() && huge.selected.isEmpty, "15k bulk selection and single undo")
        let gridCount = CleanerLogic.visualGridSide * CleanerLogic.visualGridSide * 3
        func visual(_ photo: CleanerFingerprint, _ pixels: Int64 = 100, _ hash: UInt64 = 42, aspect: Double = 1, colors: [UInt8]? = nil) -> CleanerVisualCandidate {
            CleanerVisualCandidate(photo: photo, pixels: pixels, aspect: aspect, hash: hash,
                                   colorGrid: colors ?? [UInt8](repeating: 100, count: gridCount))
        }
        let other = CleanerFingerprint(id: "other", digest: "different2", bytes: 42, created: newer, modified: newer, favorite: false)
        let candidate = visual(unique, 100)
        let anchor = visual(other, 200)
        let similar = CleanerLogic.similar([candidate,anchor], exact: []) { _,_ in 0.05 }
        check(similar.count == 1 && similar.first?.id == "unique" && similar.first?.keeper?.id == "other", "similar keeper uses resolution")
        check(similar.first?.category == .similar, "similar not exact")
        let cloudA = CleanerFingerprint(id: "cloud-A", digest: "", bytes: 0, created: d, modified: d, favorite: false)
        let cloudB = CleanerFingerprint(id: "cloud-B", digest: "", bytes: 0, created: newer, modified: newer, favorite: false)
        check(CleanerLogic.duplicates([cloudA,cloudB]).isEmpty, "unknown originals never exact")
        let cloudSimilar = CleanerLogic.similar([visual(cloudA,100),visual(cloudB,200)], exact: []) { _,_ in 0.05 }
        check(cloudSimilar.count == 1 && cloudSimilar.first?.bytes == nil, "thumbnail similarity without exact size")
        check(CleanerLogic.similar([candidate,anchor], exact: []) { _,_ in 0.50 }.isEmpty, "visual false positive rejected")
        check(CleanerLogic.similar([candidate,visual(other,200,42,colors: [UInt8](repeating: 220, count: gridCount))], exact: []) { _,_ in 0 }.isEmpty, "different colors rejected even with perfect Vision score")
        var nearColors = [UInt8](repeating: 100, count: gridCount)
        nearColors[0] = 220
        check(CleanerLogic.similar([candidate,visual(other,200,42,colors: nearColors)], exact: []) { _,_ in 0.05 }.count == 1, "minor local color change retained")
        check(!CleanerLogic.visualColorCompatible([], []), "missing color signatures fail closed")
        check(CleanerLogic.similar([candidate,anchor], exact: []) { _,_ in nil }.isEmpty, "unavailable ML comparison rejected")
        check(CleanerLogic.similar([candidate,anchor], exact: []) { _,_ in .nan }.isEmpty, "nonfinite distance rejected")
        check(CleanerLogic.similar([candidate,visual(other,200,UInt64.max)], exact: []) { _,_ in 0 }.isEmpty, "unrelated visual hashes excluded")
        check(CleanerLogic.similar([candidate,visual(other,200,42,aspect: 3)], exact: []) { _,_ in 0 }.isEmpty, "different aspect ratio excluded")
        check(CleanerLogic.similar([visual(a),visual(b),candidate], exact: duplicate) { _,_ in 0 }.isEmpty, "exact group cannot overlap similar category")
        check(CleanerLogic.similar([candidate,visual(fav,10)], exact: []) { _,_ in 0 }.first?.keeper?.id == "fav", "favorite prioritized despite resolution")
        let chain = CleanerLogic.similar([visual(unique,100),visual(other,200),visual(differentBytes,50)], exact: []) { a,b in
            Set([a,b]) == Set(["other","unique"]) || Set([a,b]) == Set(["unique","bytes"]) ? 0.03 : 0.8
        }
        check(chain.count == 1 && chain.first?.id == "unique", "no transitive visual chain")
        let references = ["unique":CleanerReference(id:"unique",modified:d), "other":CleanerReference(id:"other",modified:newer)]
        check(CleanerLogic.deletionPreflight(similar, available: references, favorites:[]), "similar deletion retains compared original")
        check(!CleanerLogic.deletionPreflight(similar, available:["unique":references["unique"]!], favorites:[]), "missing visual keeper blocks")
        check(!CleanerLogic.deletionPreflight(similar, available:references, favorites:["unique"]), "new favorite blocks similar deletion")
        check(!CleanerLogic.deletionPreflight(similar, available:["unique":references["unique"]!, "other":CleanerReference(id:"other",modified:d)], favorites:[]), "modified visual keeper blocks")
        #if canImport(Vision)
        if let folder = CommandLine.arguments.dropFirst().first {
            func image(_ file: String) -> CGImage {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(file) as CFURL
                guard let source = CGImageSourceCreateWithURL(url, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Cannot decode \(file)") }
                return image
            }
            func observation(_ file: String) -> VNFeaturePrintObservation {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(file) as CFURL
                guard let source = CGImageSourceCreateWithURL(url, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      let feature = CleanerVisualMatcher.observation(image) else {
                    fatalError("Native Vision failed for \(file)")
                }
                return feature
            }
            let original = observation("visual-a.png")
            let near = observation("visual-b.png")
            let unrelated = observation("unrelated.png")
            let nearDistance = CleanerVisualMatcher.distance(original, near) ?? .infinity
            let unrelatedDistance = CleanerVisualMatcher.distance(original, unrelated) ?? .infinity
            print("VISION_DISTANCES near=\(nearDistance) unrelated=\(unrelatedDistance)")
            check(nearDistance <= CleanerLogic.visualDistanceLimit, "native Vision identifies small pixel changes")
            check(unrelatedDistance.isFinite && unrelatedDistance > CleanerLogic.visualDistanceLimit, "native Vision rejects unrelated scene")
            let nearColorsA = CleanerVisualMatcher.colorGrid(image("visual-a.png")) ?? []
            let nearColorsB = CleanerVisualMatcher.colorGrid(image("visual-b.png")) ?? []
            let checker = CleanerVisualMatcher.colorGrid(image("unrelated.png")) ?? []
            let purple = CleanerVisualMatcher.colorGrid(image("third.png")) ?? []
            check(CleanerLogic.visualColorCompatible(nearColorsA, nearColorsB), "native RGB gate keeps the near pair")
            check(!CleanerLogic.visualColorCompatible(checker, purple), "native RGB gate rejects checkerboard versus solid purple")
        }
        #endif
        print("CLEANER_LOGIC_OK \(count) checks")
    }
}



