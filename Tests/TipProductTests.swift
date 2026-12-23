import XCTest
@testable import WhereWolf

final class TipProductTests: XCTestCase {
    func testLegacyProductIDsArePreserved() {
        XCTAssertEqual(TipProduct.names.map(TipProduct.id), [
            "me.joshpatra.WhereWolf.Wanderer", "me.joshpatra.WhereWolf.Trailblazer", "me.joshpatra.WhereWolf.Explorer",
            "me.joshpatra.WhereWolf.Adventurer", "me.joshpatra.WhereWolf.Cosmonaut"
        ])
    }
}
