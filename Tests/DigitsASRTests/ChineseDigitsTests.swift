import XCTest
@testable import DigitsASR

final class ChineseDigitsTests: XCTestCase {
    func testParseStandard() {
        XCTAssertEqual(ChineseDigits.parse("十"), 10)
        XCTAssertEqual(ChineseDigits.parse("十一"), 11)
        XCTAssertEqual(ChineseDigits.parse("二十"), 20)
        XCTAssertEqual(ChineseDigits.parse("八十一"), 81)
        XCTAssertEqual(ChineseDigits.parse("九十九"), 99)
        XCTAssertEqual(ChineseDigits.parse("两"), 2)
        XCTAssertEqual(ChineseDigits.parse(" 六 "), 6)
        XCTAssertEqual(ChineseDigits.parse("81"), 81)
    }

    func testParseRejectsGarbage() {
        XCTAssertNil(ChineseDigits.parse(""))
        XCTAssertNil(ChineseDigits.parse("八十二三"))
        XCTAssertNil(ChineseDigits.parse("十十"))
        XCTAssertNil(ChineseDigits.parse("一百"))
        XCTAssertNil(ChineseDigits.parse("hello"))
    }

    func testChineseAndRoundTrip() {
        XCTAssertEqual(ChineseDigits.chinese(10), "十")
        XCTAssertEqual(ChineseDigits.chinese(15), "十五")
        XCTAssertEqual(ChineseDigits.chinese(81), "八十一")
        for n in 1...99 {
            XCTAssertEqual(ChineseDigits.parse(ChineseDigits.chinese(n)), n, "round trip \(n)")
        }
    }
}
