import Foundation
import XCTest
@testable import Louppe

final class ReviewDesignConventionsTests: XCTestCase {
    func testBadgeBackdropsPreserveRolesAndRespectAccessibility() {
        let roles: [(MediaBadgeBackdropRole, Double)] = [(.glyph, 0.70), (.text, 0.85)]
        for (role, opacity) in roles {
            XCTAssertEqual(role.opacity(increasedContrast: false, reduceTransparency: false), opacity)
            XCTAssertEqual(role.opacity(increasedContrast: true, reduceTransparency: false), 0.85)
            for increasedContrast in [false, true] {
                XCTAssertEqual(role.opacity(increasedContrast: increasedContrast, reduceTransparency: true), 1)
            }
        }
    }
}
