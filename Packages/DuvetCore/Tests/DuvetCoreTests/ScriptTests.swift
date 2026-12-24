import Foundation
import Testing
@testable import DuvetCore

@Suite("Teleprompter script")
struct ScriptTests {
    let script = Script(text: """
    Hi Margaret, thank you for supporting the shelter this year.
    Because of you, forty dogs found new homes.

    We could not have done it without you.
    Have a wonderful holiday, Margaret.
    """)

    func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

    @Test func namesAreFilledInAndBlankLinesDropped() {
        let lines = script.lines
        #expect(lines.count == 4)
        #expect(lines[0].text == "Hi Margaret, thank you for supporting the shelter this year.")
        // A two-word name is two words, both matching anything.
    }

    @Test func followsAStraightReading() {
        var f = ScriptFollower(lines: script.lines)
        f.hear(words("hi margaret thank you for supporting the shelter this year"))
        #expect(f.currentLine == 1)
        f.hear(words("because of you forty dogs found new homes"))
        #expect(f.currentLine == 2)
        f.hear(words("we could not have done it without you have a wonderful holiday margaret"))
        #expect(f.isFinished)
    }

    @Test func aParagraphIsFollowedRowByRow() {
        let text = "We couldn't — not once — have opened the new kennels without Mary Ann's help, and/or yours.\nThank you."
        let lines = Script(text: text).lines
        // One unit per character: at most 20 to a row.
        let rows = ScriptRow.rows(of: lines, width: 20) { Double($0.count) }
        #expect(rows.map(\.text) == ["We couldn't — not", "once — have opened", "the new kennels", "without Mary Ann's", "help, and/or yours.", "Thank you."])
        #expect(rows.map(\.line) == [0, 0, 0, 0, 0, 1])
        #expect(rows.map(\.startsLine) == [true, false, false, false, false, true])
        // Every word is in exactly one row, in order.
        #expect(rows.first?.words.lowerBound == 0 && rows.last?.words.upperBound == ScriptFollower(lines: lines).words.count)
        #expect(zip(rows, rows.dropFirst()).allSatisfy { $0.words.upperBound == $1.words.lowerBound })

        var f = ScriptFollower(lines: lines)
        var seen = [f.currentRow(in: rows)]
        for word in words("we couldn't not once have opened the new kennels without mary ann's help and or yours thank") {
            f.hear(word)
            if f.currentRow(in: rows) != seen.last { seen.append(f.currentRow(in: rows)) }
        }
        #expect(seen == [0, 1, 2, 3, 4, 5])
    }

    @Test func theNextRowComesAsTheLastWordsAreSaid() {
        let lines = Script(text: "one two three four five six seven eight\nnine ten").lines
        let rows = ScriptRow.rows(of: lines, width: 100) { Double($0.count) }
        var f = ScriptFollower(lines: lines)
        f.hear(words("one two three four"))
        #expect(f.currentRow(in: rows) == 0)
        f.hear("five")
        #expect(f.currentRow(in: rows) == 1)
        // Moving by hand lands on a row and stays there.
        f.nudge(byRows: -1, in: rows)
        #expect(f.currentRow(in: rows) == 0)
        // A short row isn't passed over.
        f.nudge(byRows: 1, in: rows)
        #expect(f.currentRow(in: rows) == 1 && !f.isFinished)
    }

    @Test func aWordWiderThanTheWindowGetsItsOwnRow() {
        let rows = ScriptRow.rows(of: Script(text: "an extraordinarily long one").lines, width: 8) { Double($0.count) }
        #expect(rows.map(\.text) == ["an", "extraordinarily", "long one"])
        #expect(ScriptRow.rows(of: [], width: 8) { Double($0.count) }.isEmpty)
    }

    @Test func aChangeOfMindDoesntFlickTheScriptBack() {
        let lines = script.lines
        var ahead = ScriptFollower(lines: lines), behind = ahead, far = ahead
        ahead.hear(words("hi margaret thank you for supporting the shelter this year"))
        behind.hear(words("hi margaret thank you for supporting the shelter"))
        far.hear(words("hi margaret"))
        #expect(behind.steadied(from: ahead) == ahead)
        #expect(ahead.steadied(from: behind) == ahead)
        // A real step back, as after a wrong jump, still shows.
        #expect(far.steadied(from: ahead) == far)
    }

    @Test func aNameHeardInAnotherSpellingStillCounts() {
        var f = ScriptFollower(lines: script.lines)
        f.hear(words("hi shivawn thank you for supporting the shelter this year"))
        #expect(f.currentLine == 1)
    }

    @Test func adLibsAndRestartsDontMoveItWrongly() {
        var f = ScriptFollower(lines: script.lines)
        f.hear(words("hi margaret thank you for"))
        let before = f.position
        // An ad-lib with common words that appear later in the script.
        f.hear(words("um sorry you know"))
        #expect(f.position == before)
        // A restart: back to the beginning of the line.
        f.hear(words("hi margaret thank you for supporting the shelter this year"))
        #expect(f.currentLine == 1)
        // A repeated phrase from the line just read doesn't move it back.
        f.hear(words("this year"))
        #expect(f.currentLine == 1)
    }

    @Test func aSkippedLineIsCaughtUpWith() {
        var f = ScriptFollower(lines: script.lines)
        f.hear(words("hi margaret thank you for supporting the shelter this year"))
        // Line 2 skipped.
        f.hear(words("we could not have done it"))
        #expect(f.currentLine == 2)
        #expect(f.position > f.lineStarts[2] + 3)
    }

    @Test func oneCommonWordDoesntJumpAhead() {
        var f = ScriptFollower(lines: script.lines)
        f.hear(["you"])   // "you" appears a few words in, and on later lines
        #expect(f.position == 0)
        f.hear(["hi"])
        #expect(f.position == 1)
    }

    @Test func arrowKeysMoveByLines() {
        var f = ScriptFollower(lines: script.lines)
        // Wide enough that every line is one row.
        let rows = ScriptRow.rows(of: script.lines, width: 1000) { Double($0.count) }
        #expect(rows.count == 4)
        f.nudge(byRows: 2, in: rows)
        #expect(f.currentLine == 2)
        f.nudge(byRows: -5, in: rows)
        #expect(f.currentLine == 0 && f.position == 0)
        f.nudge(byRows: 9, in: rows)
        #expect(f.currentLine == 3)
    }

    @Test func numbersMatchEitherWay() {
        let lines = Script(text: "We placed 10 dogs.").lines
        var f = ScriptFollower(lines: lines)
        f.hear(words("we placed ten dogs"))
        #expect(f.isFinished)
    }

    @Test func theCheckFlagsSkippedAndChangedLines() {
        let lines = script.lines
        let heard = words("hi margret thank you for supporting the shelter this year we could not have done it without you have a lovely holiday margaret")
        let result = ScriptCheck.compare(lines: lines, heard: heard)
        #expect(result.lineCount == 4)
        #expect(result.issues.map(\.kind) == [.skipped, .changed])
        #expect(result.issues[0].line == 1)
        #expect(result.issues[1].line == 3 && result.issues[1].missing == ["wonderful"])
    }

    @Test func aCleanReadingHasNoIssues() {
        let lines = script.lines
        let heard = words("hi margaret thank you for supporting the shelter this year because of you 40 dogs found new homes we couldn't have done it without you have a wonderful holiday margaret")
        // "couldn't" for "could not" loses one word in a long line: let go.
        #expect(ScriptCheck.compare(lines: lines, heard: heard).issues.isEmpty)
    }

    @Test func scriptsSaveAndOlderOnesLoad() throws {
        let data = try JSONEncoder().encode(script)
        #expect(try JSONDecoder().decode(Script.self, from: data) == script)
        #expect(try JSONDecoder().decode(Script.self, from: Data(#"{"text":"Hi","names":["Sam"],"takeName":"{name}"}"#.utf8)) == Script(text: "Hi"))
    }
}

@Suite("Long scripts")
struct LongScriptTests {
    @Test func numbersDoNotSlowTheCheckDown() {
        let words = (0..<1_200).map { $0 % 50 == 0 ? "\(100 + $0)" : "word\($0 % 37)" }
        let start = Date()
        let result = ScriptCheck.compare(lines: Script(text: words.joined(separator: " ")).lines, heard: words)
        #expect(result.issues.isEmpty)
        #if DEBUG
        #expect(Date().timeIntervalSince(start) < 20)
        #else
        #expect(Date().timeIntervalSince(start) < 1)
        #endif
    }
}
