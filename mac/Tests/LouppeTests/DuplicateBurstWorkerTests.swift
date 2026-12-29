import Foundation
import XCTest
@testable import Louppe

@MainActor
final class DuplicateBurstWorkerTests: XCTestCase {
    func testCancellableMembershipMatchesCompletedGroupsForEveryModeAndSensitivity() throws {
        let result = fixture(count: 128)
        for mode in DuplicateBurstAnalysis.ReviewMode.allCases {
            for distance in [0, 3, 8, 16, 64] {
                for interval in [0.5, 2, 10] {
                    XCTAssertEqual(
                        try result.groupsCancellable(for: mode, visualDistance: distance,
                                                     burstInterval: interval),
                        result.groups(for: mode, visualDistance: distance, burstInterval: interval)
                    )
                }
            }
        }
    }

    func testMembershipCancellationInterruptsEachModeBeforePublishingPartialGroups() throws {
        let result = fixture(count: 4_000)
        enum Stop: Error { case requested }
        for mode in [DuplicateBurstAnalysis.ReviewMode.exactDuplicates, .likelySimilarPhotos, .captureBursts] {
            var checkpoints = 0
            XCTAssertThrowsError(try result.groups(for: mode, visualDistance: 8, burstInterval: 2,
                                                   checkingCancellation: {
                checkpoints += 1
                if checkpoints == 40 { throw Stop.requested }
            })) { error in
                guard case Stop.requested = error else { return XCTFail("Unexpected error: \(error)") }
            }
            XCTAssertEqual(checkpoints, 40, "Cancellation must interrupt \(mode), not finish its result.")
        }
    }

    #if LOUPPE_TEST_SEAMS
    #endif

    private func fixture(count: Int) -> DuplicateBurstAnalysis.Result {
        let ids = (0..<count).map { String(format: "%06d", $0) }
        return .init(
            exactDuplicateItemSets: stride(from: 0, to: count, by: 2).map { [ids[$0 + 1], ids[$0], ids[$0]] },
            visualFingerprints: ids.enumerated().reversed().map {
                .init(itemID: $0.element, hash: UInt64($0.offset / 2))
            },
            burstCandidates: ids.enumerated().reversed().map {
                .init(itemID: $0.element,
                      captureDate: Date(timeIntervalSince1970: Double($0.offset / 2) * 4))
            },
            analyzedExactFileCount: count, analyzedVisualPhotoCount: count
        )
    }
}
