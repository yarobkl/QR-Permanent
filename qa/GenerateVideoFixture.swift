import Foundation
import AVFoundation
import CoreVideo
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
let width = 320, height = 240
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoWidthKey: width, AVVideoHeightKey: height
])
let attributes: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width,
    kCVPixelBufferHeightKey as String: height,
    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
]
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
guard writer.canAdd(input) else { fatalError("Cannot add fixture input") }
writer.add(input)
guard writer.startWriting() else { fatalError("Cannot start fixture: \(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)
let deadline = Date().addingTimeInterval(30)
for frame in 0..<48 {
    while !input.isReadyForMoreMediaData {
        guard writer.status == .writing, Date() < deadline else { fatalError("Fixture writer stalled: \(String(describing: writer.error))") }
        Thread.sleep(forTimeInterval: 0.01)
    }
    guard let pool = adaptor.pixelBufferPool else { fatalError("Fixture pixel buffer pool unavailable") }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess, let buffer = buffer else { fatalError("Fixture buffer allocation") }
    CVPixelBufferLockBaseAddress(buffer, [])
    guard let address = CVPixelBufferGetBaseAddress(buffer) else { fatalError("Fixture base address") }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    for y in 0..<height {
        let row = address.advanced(by: y*stride).assumingMemoryBound(to: UInt8.self)
        for x in 0..<width {
            row[4*x] = 220; row[4*x+1] = UInt8((x+frame)%160); row[4*x+2] = 30; row[4*x+3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 24)) else { fatalError("Fixture append: \(String(describing: writer.error))") }
}
writer.endSession(atSourceTime: CMTime(value: 48, timescale: 24))
input.markAsFinished()
let semaphore = DispatchSemaphore(value: 0)
writer.finishWriting { semaphore.signal() }
guard semaphore.wait(timeout: .now()+30) == .success, writer.status == .completed else { fatalError("Fixture finalization: \(String(describing: writer.error))") }
print("Generated 2-second H.264 fixture: \(try Data(contentsOf: url).count) bytes")
