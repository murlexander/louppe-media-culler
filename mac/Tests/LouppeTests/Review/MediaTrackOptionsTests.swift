import AVKit
import XCTest
@testable import Louppe

@MainActor
final class MediaTrackOptionsTests: XCTestCase {
    func testEitherGroupFailureProducesRetryableFailure() async throws {
        for failingCharacteristic in [AVMediaCharacteristic.legible, .audible] {
            let result = try await MediaTrackOptionsResult.load(from: AVMutableComposition()) { _, characteristic in
                if characteristic == failingCharacteristic { throw CocoaError(.fileReadUnknown) }
                return nil
            }
            guard case .failed = result else { return XCTFail("Read errors must remain visible") }
            let retry = try await MediaTrackOptionsResult.load(from: AVMutableComposition()) { _, _ in nil }
            guard case .loaded = retry else { return XCTFail("A retry must be able to recover") }
        }
    }
}
