import AVFoundation
import AppKit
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
    func testTranscribeEditSaveAndFindTheRecordingAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var app = launch()

        choose(recording, in: app)
        screenshot("progress", of: app)
        let transcript = app.textViews["Transcript"]
        XCTAssert(transcript.waitForExistence(timeout: 900), "no transcript")
        let text = try XCTUnwrap(transcript.value as? String)
        XCTAssert(text.contains("Speaker 1") && text.contains("Speaker 2") && text.contains("Forschung"), text)
        let titled = app.windows.matching(NSPredicate(format: "title BEGINSWITH 'interview'")).firstMatch
        XCTAssert(titled.exists, "the window is not named after the recording")

        // Command-Return plays, and the time moves on.
        XCTAssert(plays(app), "playback did not start")
        screenshot("playing", of: app)

        // Renaming the speaker at the caret changes every one of their labels.
        app.menuBarItems["Edit"].click()
        app.menuItems["Rename Speaker…"].click()
        let name = app.popovers.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 5), "no rename field")
        name.typeText("Interviewerin\n")
        XCTAssert(wait { self.value(of: transcript).contains("Interviewerin") }, value(of: transcript))
        XCTAssertFalse(value(of: transcript).contains("Speaker 1"))

        // A correction at the end of the text, undone and redone.
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeText(" Ende")
        XCTAssert(wait { self.value(of: transcript).hasSuffix("zuhört Ende") }, value(of: transcript))
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { !self.value(of: transcript).contains("Ende") }, "undo did not remove the correction")
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssert(wait { self.value(of: transcript).hasSuffix("zuhört Ende") }, "redo did not bring it back")
        screenshot("edited", of: app)

        // Saving writes the name, the correction and the recording's bookmark; the recognized words stay as they were.
        app.typeKey("s", modifierFlags: .command)
        let saveName = app.sheets.textFields.firstMatch
        XCTAssert(saveName.waitForExistence(timeout: 10))
        // The name comes from the recording; the extension shows or not depending on the user's setting.
        XCTAssert((saveName.value as? String)?.hasPrefix("interview") == true, "\(saveName.value ?? "")")
        goTo(folder.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        let saved = folder.appending(path: "interview.transcript")
        XCTAssert(wait { FileManager.default.fileExists(atPath: saved.path) }, "not saved")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any])
        let words = (document["words"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        XCTAssertEqual(Set((document["words"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? Int }), [0, 1])
        XCTAssertFalse(words.contains("Ende"))
        XCTAssertEqual((document["speakerNames"] as? [Any])?.first as? String, "Interviewerin")
        let edits = document["edits"] as? [[String: Any]] ?? []
        XCTAssert(edits.contains { ($0["text"] as? String)?.hasSuffix("zuhört Ende") == true }, "\(edits)")
        XCTAssertNotNil(document["recordingBookmark"])

        // After a relaunch, the saved transcript finds its recording again through the bookmark.
        app.terminate()
        app = launch()
        open(saved, in: app)
        XCTAssert(transcript.waitForExistence(timeout: 10), "the saved transcript did not open")
        XCTAssert(value(of: transcript).contains("Interviewerin") && value(of: transcript).hasSuffix("zuhört Ende"))
        XCTAssert(plays(app), "no playback after a relaunch")
        // Option-click plays from the clicked word, here in the second paragraph, which starts at 0:05.
        XCUIElement.perform(withKeyModifiers: .option) {
            transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.21)).click()
        }
        XCTAssert(wait { self.seconds(app) >= 5 }, "option-click did not play from the word")
        app.typeKey(.return, modifierFlags: .command)
        screenshot("reopened", of: app)

        // Copying gives plain text with the speakers' names.
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        XCTAssert(wait { NSPasteboard.general.string(forType: .string)?.contains("Interviewerin") == true }, "nothing copied")
        // Pasted line breaks become spaces; undoing the paste leaves the document as it was saved.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Eins\nZwei", forType: .string)
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeKey("v", modifierFlags: .command)
        XCTAssert(wait { self.value(of: transcript).contains("Eins Zwei") }, value(of: transcript))
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { !self.value(of: transcript).contains("Eins") }, "undo did not remove the paste")

        // Without the bookmark the transcript asks for its recording, and Locate brings playback back.
        app.typeKey("w", modifierFlags: .command)
        XCTAssert(transcript.waitForNonExistence(timeout: 10))
        document.removeValue(forKey: "recordingBookmark")
        try JSONSerialization.data(withJSONObject: document).write(to: saved)
        open(saved, in: app)
        let missing = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'isn’t available'")).firstMatch
        XCTAssert(missing.waitForExistence(timeout: 10), "no notice about the missing recording")
        screenshot("missing", of: app)
        app.buttons["Locate…"].click()
        goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(plays(app), "no playback after locating the recording")
    }

    @MainActor
    func testCancelThenTranscribe() throws {
        // The short recording takes a few seconds, too short to cancel reliably; 30 times it is 10 minutes.
        let long = FileManager.default.temporaryDirectory.appending(path: "interview-30x.wav")
        let source = try AVAudioFile(forReading: recording)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)))
        try source.read(into: buffer)
        do {
            // The file is complete once it is closed, at the end of this scope.
            let output = try AVAudioFile(forWriting: long, settings: source.processingFormat.settings)
            for _ in 0..<30 { try output.write(from: buffer) }
        }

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
    private func open(_ file: URL, in app: XCUIApplication) {
        app.typeKey("o", modifierFlags: .command)
        goTo(file.path, in: app)
        app.typeKey(.return, modifierFlags: [])
    }

    /// Plays with Command-Return until the time moves on, then pauses.
    @MainActor
    private func plays(_ app: XCUIApplication) -> Bool {
        let time = app.staticTexts["playback time"]
        guard time.waitForExistence(timeout: 10) else { return false }
        let before = time.value as? String
        app.typeKey(.return, modifierFlags: .command)
        let moved = wait { time.value as? String != before }
        app.typeKey(.return, modifierFlags: .command)
        return moved
    }

    /// The playback time in whole seconds, from the bar's "m:ss / m:ss".
    @MainActor
    private func seconds(_ app: XCUIApplication) -> Int {
        let label = app.staticTexts["playback time"].value as? String ?? ""
        let elapsed = label.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return elapsed.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }

    @MainActor
    private func value(of element: XCUIElement) -> String {
        element.value as? String ?? ""
    }

    @MainActor
    private func wait(_ timeout: TimeInterval = 10, until condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while !condition() {
            if Date.now > deadline { return false }
            RunLoop.current.run(until: .now + 0.2)
        }
        return true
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
