import Foundation
import Testing
@testable import VoiceoverCore

@Suite("Teleprompter script")
struct ScriptTests {
    let script = Script(text: """
    Hi {name}, thank you for supporting the shelter this year.
    Because of you, forty dogs found new homes.

    We could not have done it without you.
    Have a wonderful holiday, {name}.
    """, names: ["Margaret", "Dr. Ahmed Khan"], takeName: "Thank you, {name}")

    func words(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }

    @Test func namesAreFilledInAndBlankLinesDropped() {
        let lines = script.lines(for: "Margaret")
        #expect(lines.count == 4)
        #expect(lines[0].text == "Hi Margaret, thank you for supporting the shelter this year.")
        #expect(lines[0].words.first { $0.isName }?.text == "margaret")
        #expect(script.takeName(for: "Margaret") == "Thank you, Margaret")
        #expect(Script(text: "x").takeName(for: "Sam") == "Sam")
        #expect(script.usesNames && !Script(text: "Hello").usesNames)
        // A two-word name is two words, both matching anything.
        #expect(script.lines(for: "Dr. Ahmed Khan")[0].words.filter(\.isName).count == 3)
    }

    @Test func followsAStraightReading() {
        var f = ScriptFollower(lines: script.lines(for: "Margaret"))
        f.hear(words("hi margaret thank you for supporting the shelter this year"))
        #expect(f.currentLine == 1)
        f.hear(words("because of you forty dogs found new homes"))
        #expect(f.currentLine == 2)
        f.hear(words("we could not have done it without you have a wonderful holiday margaret"))
        #expect(f.isFinished)
    }

    @Test func aNameHeardInAnotherSpellingStillCounts() {
        var f = ScriptFollower(lines: script.lines(for: "Siobhan"))
        f.hear(words("hi shivawn thank you for supporting the shelter this year"))
        #expect(f.currentLine == 1)
    }

    @Test func adLibsAndRestartsDontMoveItWrongly() {
        var f = ScriptFollower(lines: script.lines(for: "Margaret"))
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
        var f = ScriptFollower(lines: script.lines(for: "Margaret"))
        f.hear(words("hi margaret thank you for supporting the shelter this year"))
        // Line 2 skipped.
        f.hear(words("we could not have done it"))
        #expect(f.currentLine == 2)
        #expect(f.position > f.lineStarts[2] + 3)
    }

    @Test func oneCommonWordDoesntJumpAhead() {
        var f = ScriptFollower(lines: script.lines(for: "Margaret"))
        f.hear(["you"])   // "you" appears a few words in, and on later lines
        #expect(f.position == 0)
        f.hear(["hi"])
        #expect(f.position == 1)
    }

    @Test func arrowKeysMoveByLines() {
        var f = ScriptFollower(lines: script.lines(for: "Margaret"))
        f.nudge(byLines: 2)
        #expect(f.currentLine == 2)
        f.nudge(byLines: -5)
        #expect(f.currentLine == 0 && f.position == 0)
        f.nudge(byLines: 9)
        #expect(f.currentLine == 3)
    }

    @Test func numbersMatchEitherWay() {
        let lines = Script(text: "We placed 10 dogs.").lines(for: nil)
        var f = ScriptFollower(lines: lines)
        f.hear(words("we placed ten dogs"))
        #expect(f.isFinished)
    }

    @Test func theCheckFlagsSkippedAndChangedLines() {
        let lines = script.lines(for: "Margaret")
        let heard = words("hi margret thank you for supporting the shelter this year we could not have done it without you have a lovely holiday margaret")
        let result = ScriptCheck.compare(lines: lines, heard: heard)
        #expect(result.lineCount == 4)
        #expect(result.issues.map(\.kind) == [.skipped, .changed])
        #expect(result.issues[0].line == 1)
        #expect(result.issues[1].line == 3 && result.issues[1].missing == ["wonderful"])
    }

    @Test func aCleanReadingHasNoIssues() {
        let lines = script.lines(for: "Margaret")
        let heard = words("hi margaret thank you for supporting the shelter this year because of you 40 dogs found new homes we couldn't have done it without you have a wonderful holiday margaret")
        // "couldn't" for "could not" loses one word in a long line: let go.
        #expect(ScriptCheck.compare(lines: lines, heard: heard).issues.isEmpty)
    }

    @Test func namesComeFromListsAndCSV() {
        #expect(ScriptNames.parse("Margaret\n\nAhmed Khan\n") == ["Margaret", "Ahmed Khan"])
        #expect(ScriptNames.parse("Email,First Name,Amount\na@x.org,Margaret,50\nb@x.org,\"Khan, Ahmed\",20\n") == ["Margaret", "Khan, Ahmed"])
        #expect(ScriptNames.parse("Name;City\nSam;Leeds\n") == ["Sam"])
        #expect(ScriptNames.parse("Sam\tLeeds\nJo\tYork") == ["Sam", "Jo"])
        #expect(ScriptNames.parse("") == [])
    }

    @Test func scriptsSaveAndOlderOnesLoad() throws {
        let data = try JSONEncoder().encode(script)
        #expect(try JSONDecoder().decode(Script.self, from: data) == script)
        #expect(try JSONDecoder().decode(Script.self, from: Data(#"{"text":"Hi"}"#.utf8)) == Script(text: "Hi"))
    }
}
