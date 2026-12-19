import AppKit

/// Hidden `--self-test` launch argument: records one short take from the
/// system default input (room-tone countdown included), saves it to the takes
/// folder like any other take, prints the file's path and quits.
///
/// Launch through Launch Services so macOS asks for the microphone on
/// Voiceover's behalf, not the terminal's:
///
///     open -W --stdout /tmp/voiceover-self-test.txt Voiceover.app --args --self-test
@MainActor
enum SelfTest {
    static let argument = "--self-test"
    /// Length of the whole take, room tone included.
    static let seconds: Double = 5

    static func run(model: RecorderModel) async {
        do {
            let url = try await model.recordSelfTestTake(seconds: seconds)
            report("SELF-TEST OK \(url.path)")
            NSApp.terminate(nil)
        } catch {
            report("SELF-TEST FAILED \(error.localizedDescription)")
            model.finishForQuit()
            exit(1)
        }
    }

    private static func report(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
