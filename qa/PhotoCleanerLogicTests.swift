import Foundation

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
        print("CLEANER_LOGIC_OK \(count) checks")
    }
}
