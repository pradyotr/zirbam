import XCTest
@testable import ZirbamCore

final class PassageSplitterTests: XCTestCase {
    func testGroupsShortParagraphsAndKeepsPages() {
        let pages = [
            PageText(number: 1, text: "First para.\n\nSecond   para\nwith a line break."),
            PageText(number: 2, text: "Third para."),
        ]
        let passages = PassageSplitter(targetLength: 1000, maxLength: 2000).split(pages)
        XCTAssertEqual(passages.count, 1)
        XCTAssertEqual(passages[0].text, "First para.\n\nSecond para with a line break.\n\nThird para.")
        XCTAssertEqual(passages[0].pageStart, 1)
        XCTAssertEqual(passages[0].pageEnd, 2)
    }

    func testStartsNewPassageWhenTargetExceeded() {
        let para = String(repeating: "word ", count: 30).trimmingCharacters(in: .whitespaces) // 149 chars
        let pages = [PageText(number: 5, text: [para, para, para].joined(separator: "\n\n"))]
        let passages = PassageSplitter(targetLength: 320, maxLength: 400).split(pages)
        XCTAssertEqual(passages.count, 2)
        XCTAssertEqual(passages[0].text, para + "\n\n" + para)
        XCTAssertEqual(passages[1].text, para)
        XCTAssertTrue(passages.allSatisfy { $0.pageStart == 5 && $0.pageEnd == 5 })
    }

    func testNeverCrossesChapters() {
        let pages = [
            PageText(number: 1, text: "End of book one.", chapter: "Book I"),
            PageText(number: 2, text: "Start of book two.", chapter: "Book II"),
        ]
        let passages = PassageSplitter().split(pages)
        XCTAssertEqual(passages.map(\.chapter), ["Book I", "Book II"])
        XCTAssertEqual(passages.map(\.pageStart), [1, 2])
    }

    func testLongParagraphCutAtSentenceEndsIncludingDanda() {
        let sentence = String(repeating: "a", count: 90)
        let paragraph = [sentence + ".", sentence + "।", sentence + "॥", sentence + "?"].joined(separator: " ")
        let passages = PassageSplitter(targetLength: 200, maxLength: 250).split([PageText(number: 3, text: paragraph)])
        XCTAssertEqual(passages.count, 2)
        XCTAssertEqual(passages[0].text, sentence + ". " + sentence + "।")
        XCTAssertEqual(passages[1].text, sentence + "॥ " + sentence + "?")
        XCTAssertTrue(passages.allSatisfy { $0.text.count <= 250 })
    }

    func testOverlongSentenceCutAtSpaces() {
        let words = (1...100).map { "w\($0)" }.joined(separator: " ")
        let passages = PassageSplitter(targetLength: 100, maxLength: 120).split([PageText(number: 1, text: words)])
        XCTAssertGreaterThan(passages.count, 1)
        XCTAssertTrue(passages.allSatisfy { $0.text.count <= 120 })
        // Nothing lost or reordered.
        XCTAssertEqual(passages.map(\.text).joined(separator: " "), words)
    }

    func testEmptyPagesProduceNothing() {
        XCTAssertEqual(PassageSplitter().split([PageText(number: 1, text: "  \n\n \t ")]), [])
    }

    func testWindowsLineEndings() {
        let passages = PassageSplitter().split([PageText(number: 1, text: "One\r\ntwo.\r\n\r\nThree.")])
        XCTAssertEqual(passages.first?.text, "One two.\n\nThree.")
    }
}
