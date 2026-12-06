#if canImport(AVFoundation) && canImport(CoreVideo)
import AVFoundation
import CoreVideo
import XCTest
@testable import AnimationViewerKit

/// Issue 19: a clip saved by the cache must open in AVFoundation, which
/// picks a local file's type from its name.
final class SavedClipPlayableTests: XCTestCase {
    private func makeTinyClip(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<12 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                memset(base, Int32(frame * 20), CVPixelBufferGetDataSize(pixels))
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 12))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }

    func testClipSavedThroughTheCacheIsPlayable() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = scratch.appendingPathComponent("tiny.mp4")
        try await makeTinyClip(at: source)
        let cache = FullFileCache(directory: scratch.appendingPathComponent("files"))
        let saved = try cache.store(try Data(contentsOf: source), forKey: "shots/tiny.mp4@abc123")
        XCTAssertEqual(saved.pathExtension, "mp4")
        let playable = try await AVURLAsset(url: saved).load(.isPlayable)
        XCTAssertTrue(playable)
    }
}
#endif
