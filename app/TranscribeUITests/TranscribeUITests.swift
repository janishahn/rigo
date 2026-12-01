import AVFoundation
import AppKit
import XCTest

/// End to end through the app's windows, on a short interview of two synthetic German voices that the tests record
/// first (`speak()`). The first run downloads the models: about 1.4 GB, and
/// 2.4 GB more where Cohere Transcribe is on.
final class TranscribeUITests: XCTestCase {
    static let interview = Result { try speak() }
    var recording: URL { get throws { try Self.interview.get() } }

    override func setUp() {
        // A failed step stops the test, so it does not go on typing into whatever window is in front.
        continueAfterFailure = false
    }

    @MainActor
    func testTranscribeEditSaveAndFindTheRecordingAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var app = launch()

        try start(with: recording, in: app)
        screenshot("progress", of: app)
        let transcript = app.textViews["Transcript"]
        XCTAssert(transcript.waitForExistence(timeout: 900), "no transcript")
        XCTAssert(value(of: transcript).contains("Forschung"), value(of: transcript))
        XCTAssert(app.buttons["Speaker 1"].exists && app.buttons["Speaker 2"].exists, "no speakers")

        // Command-K plays, and the time moves on.
        XCTAssert(plays(app), "playback did not start")
        screenshot("playing", of: app)

        // Renaming the speaker at the caret changes their name everywhere.
        app.menuBarItems["Edit"].click()
        app.menuItems["Rename Speaker…"].click()
        let name = app.popovers.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 5), "no rename field")
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Interviewerin\n")
        XCTAssert(app.buttons["Interviewerin"].waitForExistence(timeout: 5), "the speaker was not renamed")

        // A correction at the end of the text, undone and redone.
        transcript.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeText(" Ende")
        XCTAssert(wait { self.value(of: transcript).hasSuffix("zuhört Ende") }, value(of: transcript))
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { !self.value(of: transcript).contains("Ende") }, "undo did not remove the correction")
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssert(wait { self.value(of: transcript).hasSuffix("zuhört Ende") }, "redo did not bring it back")
        screenshot("edited", of: app)

        // Saving writes a project package: the name, the correction, the second opinion and the recording's bookmark,
        // with the recognized words as they were.
        app.typeKey("s", modifierFlags: .command)
        let saveName = app.sheets.textFields.firstMatch
        XCTAssert(saveName.waitForExistence(timeout: 10))
        saveName.typeKey("a", modifierFlags: .command)
        saveName.typeText("Studie")
        goTo(folder.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        let saved = folder.appending(path: "Studie.rigo")
        let transcripts = saved.appending(path: "Transcripts")
        XCTAssert(wait { (try? FileManager.default.contentsOfDirectory(atPath: transcripts.path))?.count == 1 }, "not saved")
        let file = transcripts.appending(path: try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: transcripts.path).first))
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let words = (document["words"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        XCTAssertEqual(Set((document["words"] as? [[String: Any]] ?? []).compactMap { $0["speaker"] as? Int }), [0, 1])
        XCTAssertFalse(words.contains("Ende"))
        XCTAssertEqual((document["speakerNames"] as? [Any])?.first as? String, "Interviewerin")
        let edits = document["edits"] as? [[String: Any]] ?? []
        XCTAssert(edits.contains { ($0["text"] as? String)?.hasSuffix("zuhört Ende") == true }, "\(edits)")
        XCTAssertNotNil(document["recordingBookmark"])
        XCTAssertNotNil(document["alternatives"], "no second opinion in the saved transcript")
        XCTAssertNotNil(document["cleanup"], "no cleanup in the saved transcript")

        // After a relaunch, the saved project finds its recording again through the bookmark.
        app.terminate()
        app = launch()
        open(saved, in: app)
        select("interview", in: app)
        XCTAssert(transcript.waitForExistence(timeout: 10), "the saved transcript did not open")
        XCTAssert(value(of: transcript).hasSuffix("zuhört Ende"), value(of: transcript))
        XCTAssert(app.buttons["Interviewerin"].exists, "the name was not saved")
        XCTAssert(plays(app), "no playback after a relaunch")
        // Option-click plays from the clicked word, here in the second paragraph, which starts at 0:05.
        XCUIElement.perform(withKeyModifiers: .option) {
            transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).click()
        }
        XCTAssert(wait { self.seconds(app) >= 5 }, "option-click did not play from the word")
        app.typeKey("k", modifierFlags: .command)
        screenshot("reopened", of: app)

        // Copying gives plain text.
        app.typeKey("a", modifierFlags: .command)
        app.typeKey("c", modifierFlags: .command)
        XCTAssert(wait { NSPasteboard.general.string(forType: .string)?.contains("Forschung") == true }, "nothing copied")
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
        try JSONSerialization.data(withJSONObject: document).write(to: file)
        open(saved, in: app)
        select("interview", in: app)
        let missing = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'isn’t where it was'")).firstMatch
        XCTAssert(missing.waitForExistence(timeout: 10), "no notice about the missing recording")
        screenshot("missing", of: app)
        app.buttons["Locate…"].click()
        try goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(plays(app), "no playback after locating the recording")
    }

    /// A made-up word corrected once is corrected further on when the caret leaves its paragraph, and the first Undo
    /// takes back only that. The transcript is written here, without a recording.
    @MainActor
    func testCorrectFurtherOn() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Zufall.transcript")
        let turns = [
            (0, "Wie sind Sie zur Forschunk gekommen?"), (1, "Eher zufällig, die Forschunk hat mich nicht mehr losgelassen."),
            (0, "Und heute?"),
        ]
        var words: [[String: Any]] = [], time = 0.0
        for (speaker, text) in turns {
            for word in text.split(separator: " ") {
                words.append(["text": String(word), "start": time, "end": time + 0.4, "confidence": 0.99, "speaker": speaker])
                time += 0.5
            }
            time += 1
        }
        let transcript: [String: Any] = [
            "recording": "Zufall.m4a", "duration": time, "words": words, "turns": [], "laughs": [], "alternatives": [],
        ]
        try JSONSerialization.data(withJSONObject: transcript).write(to: file)

        let app = launch()
        open(file, in: app)
        // The project and its interview are both named after the file; the interview is the second.
        let row = app.outlines.staticTexts.matching(identifier: "Zufall").element(boundBy: 1)
        XCTAssert(row.waitForExistence(timeout: 10), "no interview named Zufall")
        row.click()
        let text = app.textViews["Transcript"]
        XCTAssert(text.waitForExistence(timeout: 10), "the transcript did not open")
        // "Forschunk" is the fifth word.
        text.click()
        app.typeKey(.upArrow, modifierFlags: .command)
        for _ in 0..<5 { app.typeKey(.rightArrow, modifierFlags: .option) }
        app.typeKey(.leftArrow, modifierFlags: [.option, .shift])
        app.typeText("Forschung")
        app.typeKey(.downArrow, modifierFlags: .command)
        XCTAssert(wait { self.value(of: text).contains("die Forschung hat") }, value(of: text))
        XCTAssert(app.staticTexts["Also corrected 1 later occurrence"].waitForExistence(timeout: 5), "no notice")
        screenshot("corrected further on", of: app)
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { self.value(of: text).contains("die Forschunk hat") }, "undo did not take back the later word")
        XCTAssert(value(of: text).contains("zur Forschung gekommen"), value(of: text))
    }

    @MainActor
    func testChangeSpeaker() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Wende.transcript")
        // The second speaker's "Genau." went to the first, and "des" is corrected to "das".
        let turns = [(0, "Genau. Wie war des damals?"), (1, "Schwierig, wir hatten wenig Geld."), (0, "Und heute?")]
        var words: [[String: Any]] = [], time = 0.0
        for (speaker, text) in turns {
            for word in text.split(separator: " ") {
                words.append(["text": String(word), "start": time, "end": time + 0.4, "confidence": 0.99, "speaker": speaker])
                time += 0.5
            }
            time += 1
        }
        let transcript: [String: Any] = [
            "recording": "Wende.m4a", "duration": time, "words": words, "turns": [], "laughs": [], "alternatives": [],
            "edits": [["words": [0, 5], "text": "Genau. Wie war das damals?"]],
        ]
        try JSONSerialization.data(withJSONObject: transcript).write(to: file)

        let app = launch()
        open(file, in: app)
        let row = app.outlines.staticTexts.matching(identifier: "Wende").element(boundBy: 1)
        XCTAssert(row.waitForExistence(timeout: 10), "no interview named Wende")
        row.click()
        let text = app.textViews["Transcript"]
        XCTAssert(text.waitForExistence(timeout: 10), "the transcript did not open")
        let original = "Genau. Wie war das damals?\nSchwierig, wir hatten wenig Geld.\nUnd heute?"
        XCTAssertEqual(value(of: text), original)
        // The first word: past the centered column's margin, on the first line.
        let gutter = 95.0, inset = max(20, (text.frame.width - 680 - gutter) / 2)
        let firstWord = text.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: inset + gutter + 15, dy: 55))

        // Selected words go to another speaker: their paragraph splits, and its correction stays.
        text.click()
        app.typeKey(.upArrow, modifierFlags: .command)
        app.typeKey(.rightArrow, modifierFlags: [.option, .shift])
        firstWord.rightClick()
        app.menuItems["Speaker of Selection"].click()
        app.menuItems["Speaker 2"].click()
        XCTAssert(wait { self.value(of: text) == "Genau.\nWie war das damals?\nSchwierig, wir hatten wenig Geld.\nUnd heute?" }, value(of: text))
        screenshot("words to another speaker", of: app)
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { self.value(of: text) == original }, value(of: text))

        // With only the caret, the paragraph goes, and joins the next one, which is that speaker's.
        app.typeKey(.upArrow, modifierFlags: .command)
        firstWord.rightClick()
        app.menuItems["Speaker of Paragraph"].click()
        app.menuItems["Speaker 2"].click()
        let joined = "Genau. Wie war das damals? Schwierig, wir hatten wenig Geld.\nUnd heute?"
        XCTAssert(wait { self.value(of: text) == joined }, value(of: text))
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { self.value(of: text) == original }, value(of: text))
        app.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssert(wait { self.value(of: text) == joined }, value(of: text))
    }

    /// Find in Project lists each place, and ↓ goes on to the next one, as showing a place leaves the keyboard in the
    /// list. Escape in the field shows the interviews again.
    @MainActor
    func testFindInProject() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Suche.transcript")
        let turns = [
            (0, "Wie kamen Sie zur Forschung?"), (1, "Über ein Praktikum in der Forschung."), (0, "Und danach?"),
            (1, "Ich blieb bei der forschung."),
        ]
        var words: [[String: Any]] = [], time = 0.0
        for (speaker, text) in turns {
            for word in text.split(separator: " ") {
                words.append(["text": String(word), "start": time, "end": time + 0.4, "confidence": 0.99, "speaker": speaker])
                time += 0.5
            }
            time += 1
        }
        let transcript: [String: Any] = [
            "recording": "Suche.m4a", "duration": time, "words": words, "turns": [], "laughs": [], "alternatives": [],
        ]
        try JSONSerialization.data(withJSONObject: transcript).write(to: file)

        let app = launch()
        open(file, in: app)
        let interview = app.outlines.staticTexts.matching(identifier: "Suche").element(boundBy: 1)
        XCTAssert(interview.waitForExistence(timeout: 10), "no interview named Suche")
        app.typeKey("f", modifierFlags: [.command, .shift])
        app.typeText("forschung")
        let places = app.outlines.outlineRows.containing(NSPredicate(format: "value CONTAINS[c] 'forschung'"))
        XCTAssert(wait { places.count == 3 }, "\(places.count) places")
        screenshot("found", of: app)
        places.element(boundBy: 0).staticTexts.firstMatch.click()
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssert(wait { places.element(boundBy: 1).isSelected }, "↓ did not go on to the second place")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssert(wait { places.element(boundBy: 2).isSelected }, "↓ did not go on to the third place")
        app.typeKey("f", modifierFlags: [.command, .shift])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssert(interview.waitForExistence(timeout: 5), "the interviews did not come back")
    }

    /// The speaker who asks the questions is named Interviewer until named otherwise, and the other Participant; the
    /// Interviewer box in the speaker's popover swaps the roles, as one step that can be undone.
    @MainActor
    func testRoles() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Rollen.transcript")
        let turns = [
            (0, "Wie heißen Sie?"), (1, "Ich heiße Anna."), (0, "Woher kommen Sie?"), (1, "Aus Leipzig."),
            (0, "Seit wann wohnen Sie hier?"), (1, "Seit zehn Jahren."), (0, "Gefällt es Ihnen?"), (1, "Sehr gut."),
            (0, "Warum?"), (1, "Wegen der Leute."),
        ]
        var words: [[String: Any]] = [], time = 0.0
        for (speaker, text) in turns {
            for word in text.split(separator: " ") {
                words.append(["text": String(word), "start": time, "end": time + 0.4, "confidence": 0.99, "speaker": speaker])
                time += 0.5
            }
            time += 1
        }
        let transcript: [String: Any] = [
            "recording": "Rollen.m4a", "duration": time, "words": words, "turns": [], "laughs": [], "alternatives": [],
        ]
        try JSONSerialization.data(withJSONObject: transcript).write(to: file)

        let app = launch()
        open(file, in: app)
        // The project and its interview are both named after the file; the interview is the second.
        let row = app.outlines.staticTexts.matching(identifier: "Rollen").element(boundBy: 1)
        XCTAssert(row.waitForExistence(timeout: 10), "no interview named Rollen")
        row.click()
        XCTAssert(app.textViews["Transcript"].waitForExistence(timeout: 10), "the transcript did not open")
        let interviewer = app.buttons["Interviewer"], participant = app.buttons["Participant"]
        XCTAssert(interviewer.waitForExistence(timeout: 10) && participant.exists, "no roles")
        XCTAssert(interviewer.frame.minX < participant.frame.minX, "the first speaker does not interview")
        screenshot("roles", of: app)

        participant.click()
        let box = app.popovers.checkBoxes["Interviewer"]
        XCTAssert(box.waitForExistence(timeout: 5), "no Interviewer box")
        box.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(wait { interviewer.frame.minX > participant.frame.minX }, "the roles did not swap")
        app.typeKey("z", modifierFlags: .command)
        XCTAssert(wait { interviewer.frame.minX < participant.frame.minX }, "undo did not swap them back")
    }

    @MainActor
    func testCancelThenTranscribe() throws {
        // The short recording takes a few seconds, too short to cancel reliably; 30 times it is 10 minutes.
        let long = try repeated(30)

        let app = launch()
        start(with: long, in: app)
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 30))
        // Escape is the Cancel button's shortcut; cancelling removes the interview.
        app.typeKey(.escape, modifierFlags: [])
        screenshot("cancelled", of: app)
        XCTAssert(app.staticTexts["Drop a recording here"].waitForExistence(timeout: 60), "cancel did not return")
        try add(recording, in: app)
        XCTAssert(app.textViews["Transcript"].waitForExistence(timeout: 900), "no transcript after cancelling")
    }

    /// A project goes on transcribing after its window closes: the window hides, the start window shows the project
    /// until it is done, and the window closes. A new project is asked about first: deleted, it stops; saved, it hides.
    /// Stop and Quit stop it, and its recording waits in the project.
    @MainActor
    func testTranscribeAfterClosing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // 30 minutes, which takes long enough to close the window and stop.
        let long = try repeated(90)
        let app = launch()
        let still = app.staticTexts["Still Transcribing"]
        // The question whether to keep a new document: its "Delete".
        let delete = app.sheets.buttons["DontSaveButton"]

        start(with: long, in: app)
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 30))
        app.typeKey("w", modifierFlags: .command)
        XCTAssert(delete.waitForExistence(timeout: 10), "closing a new project did not ask whether to keep it")
        delete.click()
        XCTAssert(app.staticTexts["Drop recordings here"].waitForExistence(timeout: 10), "no start window")
        XCTAssertFalse(still.exists, "the deleted project goes on transcribing")

        start(with: long, in: app)
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 30))
        app.typeKey("w", modifierFlags: .command)
        let name = app.sheets.textFields.firstMatch
        XCTAssert(name.waitForExistence(timeout: 10), "closing a new project did not ask whether to keep it")
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Studie")
        goTo(folder.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(still.waitForExistence(timeout: 10), "the start window does not show the closed project")
        screenshot("closed while transcribing", of: app)
        XCTAssert(still.waitForNonExistence(timeout: 900), "the project did not finish")
        let saved = folder.appending(path: "Studie.rigo")
        let transcripts = saved.appending(path: "Transcripts")
        XCTAssert(wait { (try? FileManager.default.contentsOfDirectory(atPath: transcripts.path))?.count == 1 }, "not saved")

        // Stop closes it now.
        open(saved, in: app)
        add(long, in: app)
        XCTAssert(app.buttons["Cancel"].waitForExistence(timeout: 30))
        app.typeKey("w", modifierFlags: .command)
        XCTAssert(still.waitForExistence(timeout: 10))
        app.buttons["Stop"].click()
        XCTAssert(still.waitForNonExistence(timeout: 10), "the project still transcribes")
        XCTAssert(app.staticTexts["Drop recordings here"].exists)
        let index = try JSONSerialization.jsonObject(with: Data(contentsOf: saved.appending(path: "Project.json"))) as? [String: Any]
        let interviews = index?["interviews"] as? [[String: Any]] ?? []
        XCTAssertEqual(interviews.filter { $0["queued"] != nil }.count, 1, "the recording does not wait in the project")

        // Opened again, it goes on; quitting asks first.
        open(saved, in: app)
        XCTAssert(app.buttons["Add Recording…"].waitForExistence(timeout: 10), "the project did not open")
        app.typeKey("w", modifierFlags: .command)
        XCTAssert(still.waitForExistence(timeout: 10), "the project does not go on transcribing")
        app.typeKey("q", modifierFlags: .command)
        // The alert's: the window server keeps a twin of the button off screen.
        let quit = app.dialogs.buttons["Quit"]
        XCTAssert(quit.waitForExistence(timeout: 10), "quitting did not ask")
        screenshot("quit", of: app)
        quit.click()
        XCTAssert(app.wait(for: .notRunning, timeout: 30), "the app did not quit")
    }

    /// Two of macOS's German voices, Anna and Reed, taking turns with 0.7 seconds between them, as `interview.wav` in a
    /// new temporary folder. Their licence does not allow publishing a recording of them, so none is checked in.
    private static func speak() throws -> URL {
        let turns = [
            ("Anna", "Schön, dass Sie heute Zeit haben. Wie sind Sie zu Ihrer Forschung gekommen?"),
            ("Reed (German (Germany))", "Eigentlich eher zufällig. Nach dem Studium habe ich in einem kleinen Team "
                + "angefangen, und die Fragen haben mich nicht mehr losgelassen."),
            ("Anna", "Was war dabei die größte Überraschung?"),
            ("Reed (German (Germany))", "Wie viel man lernt, wenn man einfach zuhört."),
        ]
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "interview.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let pause = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 11_200))
        pause.frameLength = pause.frameCapacity
        pause.floatChannelData?[0].update(repeating: 0, count: Int(pause.frameLength))
        // The file is complete once it is closed, at the end of this function.
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        for (index, (voice, text)) in turns.enumerated() {
            let part = folder.appending(path: "\(index).wav")
            let say = Process()
            say.executableURL = URL(filePath: "/usr/bin/say")
            say.arguments = ["-v", voice, "-o", part.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
            try say.run()
            say.waitUntilExit()
            guard say.terminationStatus == 0 else {
                throw NSError(domain: "say", code: Int(say.terminationStatus), userInfo: [
                    NSLocalizedDescriptionKey: "say -v \"\(voice)\" failed; is the voice installed?",
                ])
            }
            let source = try AVAudioFile(forReading: part)
            let buffer = try XCTUnwrap(
                AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)))
            try source.read(into: buffer)
            if index > 0 { try output.write(from: pause) }
            try output.write(from: buffer)
        }
        return url
    }

    /// The test recording that many times over, as one file.
    private func repeated(_ times: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "interview-\(times)x.wav")
        let source = try AVAudioFile(forReading: recording)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)))
        try source.read(into: buffer)
        // The file is complete once it is closed, at the end of this function.
        let output = try AVAudioFile(forWriting: url, settings: source.processingFormat.settings)
        for _ in 0..<times { try output.write(from: buffer) }
        return url
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // A window left open by an earlier run is not restored.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssert(app.staticTexts["Drop recordings here"].waitForExistence(timeout: 10), "no start window")
        screenshot("start", of: app)
        return app
    }

    /// Starts a new project with a recording from the start window's "choose files…".
    @MainActor
    private func start(with recording: URL, in app: XCUIApplication) {
        app.links["choose files…"].click()
        goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])
        XCTAssert(app.buttons["Add Recording…"].waitForExistence(timeout: 10), "no new project")
        XCTAssert(app.staticTexts["Drop recordings here"].waitForNonExistence(timeout: 5), "the start window stayed")
    }

    /// Adds a recording with File > Add Recording…, whose shortcut opens the panel.
    @MainActor
    private func add(_ recording: URL, in app: XCUIApplication) {
        app.typeKey("i", modifierFlags: [.command, .shift])
        goTo(recording.path, in: app)
        app.typeKey(.return, modifierFlags: [])
    }

    /// Selects an interview in the sidebar by its name.
    @MainActor
    private func select(_ interview: String, in app: XCUIApplication) {
        let row = app.outlines.staticTexts[interview].firstMatch
        XCTAssert(row.waitForExistence(timeout: 10), "no interview named \(interview)")
        row.click()
    }

    /// Opens a path in the front open or save panel with Go to Folder. The panels for a recording and for saving are
    /// sheets or dialogs; File > Open is a window of its own.
    @MainActor
    private func goTo(_ path: String, in app: XCUIApplication) {
        XCTAssert(waitForPanel(in: app), "no panel")
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(path)
        let field = app.textFields.matching(NSPredicate(format: "value == %@", path)).firstMatch
        XCTAssert(field.waitForExistence(timeout: 5), "no Go to Folder field")
        app.typeKey(.return, modifierFlags: [])
        // The panel has gone to the path once the field is gone.
        XCTAssert(field.waitForNonExistence(timeout: 10), "Go to Folder stayed open")
    }

    @MainActor
    private func open(_ file: URL, in app: XCUIApplication) {
        app.typeKey("o", modifierFlags: .command)
        goTo(file.path, in: app)
        app.typeKey(.return, modifierFlags: [])
    }

    /// Plays with Command-K until the time moves on, then pauses.
    @MainActor
    private func plays(_ app: XCUIApplication) -> Bool {
        let time = app.staticTexts["playback time"]
        guard time.waitForExistence(timeout: 10) else { return false }
        let before = time.value as? String
        app.typeKey("k", modifierFlags: .command)
        let moved = wait { time.value as? String != before }
        app.typeKey("k", modifierFlags: .command)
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
