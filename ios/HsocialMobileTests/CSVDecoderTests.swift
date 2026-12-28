import XCTest
@testable import hsocial

final class CSVDecoderTests: XCTestCase {
    func testBOMNewlinesEscapesAndEmptyFields() {
        let csv = "\u{feff}标题,\"a,b\",\"one\"\"two\"\r\n\"跨\r\n行\",,\rX\n\nY,"
        let result = CSVDecoder.decode(csv)
        XCTAssertEqual(result.rows, [["标题", "a,b", "one\"two"], ["跨\r\n行", "", ""], ["X"], [""], ["Y", ""]])
        XCTAssertEqual(result.maxColumnCount, 3)
        XCTAssertEqual(result.totalParsedRows, 5)
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(CSVDecoder.decode("\u{feff}").rows, [])
        XCTAssertEqual(CSVDecoder.decode("\"\"").rows, [[""]])
    }

    func testBoundedUnicodeAndTSV() {
        let result = CSVDecoder.decode("猫🚀X\tA\tB\r\nB\tC", delimiter: 9, maxColumns: 2, maxCellLength: 2)
        XCTAssertEqual(result.rows, [["猫🚀", "A"], ["B", "C"]])
        XCTAssertEqual(result.maxColumnCount, 2)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(CSVDecoder.decode("abc", maxCellLength: 0).rows, [[""]])
        XCTAssertEqual(CSVDecoder.decode("abc", maxRows: 0).rows, [])
        XCTAssertFalse(CSVDecoder.decode("a\r\nb\r\n", maxRows: 2).truncated)
    }

    func testStopsBeforeLargeTail() {
        let text = String(repeating: "a,b\r\n", count: 500) + String(repeating: "Z", count: 8 * 1024 * 1024)
        let result = CSVDecoder.decode(text)
        XCTAssertEqual(result.totalParsedRows, 500)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.rows.last, ["a", "b"])
    }
}
