import AVFoundation
import XCTest

/// End to end through the app's windows, on a short recording of two synthetic German voices (macOS's Anna and Reed,
/// `interview.m4a`). The first run downloads the models, about 1 GB.
final class TranscribeUITests: XCTestCase {
    let recording = Bundle(for: TranscribeUITests.self).url(forResource: "interview", withExtension: "m4a")!

    override func setUp() {
        // A failed step stops the test, so it does not go on typing into whatever window is in front.
        continueAfterFailure = false
    }

    @MainActor
    func testTranscribesSavesAndReopens() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = launch()

        choose(recording, in: app)
        screenshot("progress", of: app)
        let transcript = app.textViews["Transcript"]
        XCTAssert(transcript.waitForExistence(timeout: 900), "no transcript")
        screenshot("transcript", of: app)
        let text = try XCTUnwrap(transcript.value as? String)
        XCTAssert(text.contains("Speaker 1") && text.contains("Speaker 2"), text)
        XCTAssert(text.contains("Forschung"), text)
        let titled = app.windows.matching(NSPredicate(format: "title BEGINSWITH 'interview'")).firstMatch
        XCTAssert(titled.exists, "the window is not named after the recording")

        app.typeKey("s", modifierFlags: .command)
        let name = app.sheets.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 10))
        // The name comes from the recording; the extension shows or not depending on the user's setting.
        XCTAssert((name.value as? String)?.hasPrefix("interview") == true, "\(name.value ?? "")")
        goTo(folder.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        let saved = folder.appending(path: "interview.transcript")
        let deadline = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: saved.path) && Date.now < deadline {
            RunLoop.current.run(until: .now + 0.2)
        }
        screenshot("saved", of: app)
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any]
        let speakers = Set((document?["words"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? Int })
        XCTAssertEqual(speakers, [0, 1])
        XCTAssertEqual(document?["recording"] as? String, "interview.m4a")

        app.typeKey("w", modifierFlags: .command)
        XCTAssert(transcript.waitForNonExistence(timeout: 10))
        app.typeKey("o", modifierFlags: .command)
        goTo(saved.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(transcript.waitForExistence(timeout: 10), "the saved transcript did not open")
        screenshot("reopened", of: app)
        XCTAssertEqual(transcript.value as? String, text)
    }

    @MainActor
    func testCancelThenTranscribe() throws {
        // The short recording takes a few seconds, too short to cancel reliably; 30 times it is 10 minutes.
        let long = FileManager.default.temporaryDirectory.appending(path: "interview-30x.wav")
        let source = try AVAudioFile(forReading: recording)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)))
        try source.read(into: buffer)
        let output = try AVAudioFile(forWriting: long, settings: source.processingFormat.settings)
        for _ in 0..<30 { try output.write(from: buffer) }

        let app = launch()
        // The shortcut of File > Choose Recording… opens the panel.
        app.typeKey("i", modifierFlags: [.command, .shift])
        XCTAssert(waitForPanel(in: app), "shift-cmd-I did not open the panel")
        app.typeKey(.escape, modifierFlags: [])
        choose(long, in: app)
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 10))
        // Escape is the Cancel button's shortcut.
        app.typeKey(.escape, modifierFlags: [])
        screenshot("cancelling", of: app)
        XCTAssert(app.buttons["Choose Recording…"].waitForExistence(timeout: 60), "cancel did not return")
        choose(recording, in: app)
        XCTAssert(app.textViews["Transcript"].waitForExistence(timeout: 900), "no transcript after cancelling")
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // A window left open by an earlier run is not restored.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        if !app.buttons["Choose Recording…"].waitForExistence(timeout: 5) {
            // The launch showed the open panel instead of a new document.
            app.typeKey(.escape, modifierFlags: [])
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssert(app.buttons["Choose Recording…"].waitForExistence(timeout: 10))
        screenshot("empty", of: app)
        return app
    }

    @MainActor
    private func choose(_ recording: URL, in app: XCUIApplication) {
        app.buttons["Choose Recording…"].click()
        goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])
    }

    /// Opens a path in the front open or save panel with Go to Folder. The panels for a recording and for saving are
    /// sheets or dialogs; File > Open is a window of its own.
    @MainActor
    private func goTo(_ path: String, in app: XCUIApplication) {
        XCTAssert(waitForPanel(in: app), "no panel")
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(path)
        app.typeKey(.return, modifierFlags: [])
        // Let the panel go to the path before the next key.
        RunLoop.current.run(until: .now + 1)
    }

    @MainActor
    private func waitForPanel(in app: XCUIApplication) -> Bool {
        let panels = [app.sheets.firstMatch, app.dialogs.firstMatch, app.windows["open-panel"]]
        let deadline = Date.now.addingTimeInterval(10)
        while !panels.contains(where: \.exists) && Date.now < deadline { RunLoop.current.run(until: .now + 0.2) }
        return panels.contains(where: \.exists)
    }

    /// The app's front window only, not the rest of the screen.
    @MainActor
    private func screenshot(_ name: String, of app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
