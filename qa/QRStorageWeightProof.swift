import Foundation
@main struct WeightProof {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.bin")
        let bytes = 2_500_000
        try Data(repeating: 0x7f, count: bytes).write(to: url)
        let measured = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        precondition(measured == bytes)
        let local = CleanerEntry(id: "fixture", category: .gallery, bytes: Int64(measured), created: nil, modified: nil, keeper: nil)
        let unknown = CleanerEntry(id: "unknown", category: .gallery, bytes: nil, created: nil, modified: nil, keeper: nil)
        let style = ByteCountFormatStyle(style: .file).locale(Locale(identifier: "fr_FR"))
        let actual = CleanerLogic.estimatedBytes([local,local,unknown])
        let actualLabel = actual.formatted(style)
        precondition(actual == 2_500_000 && actualLabel.contains("Mo"))
        // Logical aggregate of 1,000 distinct entries, not a 2.5 GB physical file.
        let batch = (0..<1000).map { CleanerEntry(id: "fake-\($0)", category: .gallery, bytes: Int64(measured), created: nil, modified: nil, keeper: nil) }
        let aggregate = CleanerLogic.estimatedBytes(batch + [batch[0], unknown])
        let aggregateLabel = aggregate.formatted(style)
        precondition(aggregate == 2_500_000_000 && aggregateLabel.contains("Go"))
        print("Actual file: \(measured) bytes => \(actualLabel)")
        print("Synthetic 1000-item aggregate: \(aggregate) bytes => \(aggregateLabel) (not physical GB test)")
        print("Unknown and duplicate identifiers do not inflate totals.")
    }
}
