import XCTest

/// End to end through the app's window: transcribes a short recording of two synthetic German voices (macOS's Anna
/// and Reed, `interview.m4a`), then saves the transcript. The first run downloads the models, about 1 GB.
final class TranscribeUITests: XCTestCase {
    @MainActor
    func testTranscribesAndSavesRecording() throws {
        let recording = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "interview", withExtension: "m4a"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let app = XCUIApplication()
        // A window left open by an earlier run is not restored.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let choose = app.buttons["Choose Recording…"]
        if !choose.waitForExistence(timeout: 5) {
            // The launch showed the open panel instead of a new document.
            app.typeKey(.escape, modifierFlags: [])
            app.typeKey("n", modifierFlags: .command)
        }
        XCTAssert(choose.waitForExistence(timeout: 10))
        screenshot("empty")

        choose.click()
        goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])

        let transcript = app.textViews["Transcript"]
        XCTAssert(transcript.waitForExistence(timeout: 900), "no transcript")
        screenshot("transcript")
        let text = try XCTUnwrap(transcript.value as? String)
        XCTAssert(text.contains("Speaker 1") && text.contains("Speaker 2"), text)
        XCTAssert(text.contains("Forschung"), text)

        app.typeKey("s", modifierFlags: .command)
        let name = app.sheets.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 10))
        // The name comes from the recording; the extension shows or not depending on the user's setting.
        XCTAssert((name.value as? String)?.hasPrefix("interview") == true, "\(name.value ?? "")")
        goTo(folder.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        let saved = folder.appending(path: "interview.transcript")
        let deadline = Date.now.addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: saved.path) && Date.now < deadline { RunLoop.current.run(until: .now + 0.2) }
        screenshot("saved")
        let document = try JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any]
        let speakers = Set((document?["words"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? Int })
        XCTAssertEqual(speakers, [0, 1])
        XCTAssertEqual(document?["recording"] as? String, "interview.m4a")
    }

    /// Opens a path in the front open or save panel with Go to Folder.
    @MainActor
    private func goTo(_ path: String, in app: XCUIApplication) {
        if !app.sheets.firstMatch.waitForExistence(timeout: 10) {
            XCTAssert(app.dialogs.firstMatch.waitForExistence(timeout: 10), "no panel")
        }
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(path)
        app.typeKey(.return, modifierFlags: [])
        // Let the panel go to the path before the next key.
        RunLoop.current.run(until: .now + 1)
    }

    @MainActor
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
