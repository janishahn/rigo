import AVFoundation
import AppKit
import TranscribeKit

extension CLI {
    // MARK: Editing, in the app

    /// The project, interview and transcript a change is for, as the app has them.
    static func target(_ invocation: Invocation) throws -> (loaded: Loaded, interview: Interview, transcript: Transcript) {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        return (loaded, interview, try transcript(of: interview, in: loaded.project))
    }

    /// Has the app make a change as the agent's, and says what it did and where the user sees it.
    @discardableResult
    static func make(_ change: Change, of interview: Interview, in loaded: Loaded, _ invocation: Invocation) throws -> Agent.Changed {
        try refuseOldTranscript(loaded.url)
        let reply = try CLI.change(
            Agent.Request(
                kind: .change, path: loaded.url.canonicalPath, interview: interview.id.uuidString, change: change,
                dryRun: invocation.flags.contains("--dry-run"), fixLater: invocation.flags.contains("--fix-later")),
            of: loaded.url)
        guard let changed = reply.changed else { throw Failure(code: 1, message: "The app did not say what it changed.") }
        try report(changed, of: interview, json: invocation.json)
        return changed
    }

    static func report(_ changed: Agent.Changed, of interview: Interview, json: Bool, undo: Bool = false) throws {
        if json {
            struct Output: Encodable {
                var schema = 1
                var id, title: String
                var changed: Agent.Changed
            }
            try printJSON(Output(id: interview.id.uuidString, title: interview.title, changed: changed))
            return
        }
        guard !changed.name.isEmpty else {
            print("Nothing changed: “\(interview.title)” is like that already.")
            return
        }
        print(
            undo ? "Took back “\(changed.name)” in “\(interview.title)”."
                : changed.dryRun ? "“\(changed.name)” would change “\(interview.title)”; nothing changed yet."
                : "Made “\(changed.name)” in “\(interview.title)”; Edit > Undo names it “\(changed.name) (Agent)”.")
        for paragraph in changed.paragraphs {
            print("\n" + paragraph.address + (paragraph.before == nil ? ", with other words than before" : ""))
            if let before = paragraph.before { print("- \(before.speaker): \(before.text)") }
            print("+ \(paragraph.after.speaker): \(paragraph.after.text)")
        }
        if !changed.later.isEmpty {
            print(changed.dryRun ? "\nWith --fix-later, also further on:" : "\nAlso corrected further on, as a step of its own:")
            for word in changed.later { print("\(word.address)  “\(word.before)” → “\(word.after)”") }
        }
        if !changed.dryRun {
            switch changed.place {
            case "sidebar": print("\nThe sidebar shows the name.")
            case "dictionary": print("\nThe Dictionary tab of the window's inspector shows the terms.")
            default: print(changed.shown ? "\nThe user sees it in the window now." : "\nThe user sees it once they open the interview's transcript.")
            }
        }
    }

    /// Recognized words by a paragraph's address or their own (`Transcript.words(at:)`).
    static func words(at place: String, in transcript: Transcript) throws -> (words: Range<Int>, paragraph: Bool) {
        do { return try transcript.words(at: place) } catch { throw Failure(error) }
    }

    /// A place in a transcript, by a paragraph's address, its recognized words' or a mark's, and when it is in the
    /// recording.
    static func place(_ address: String, in transcript: Transcript) throws -> (
        words: Range<Int>?, mark: String?, start: TimeInterval, end: TimeInterval
    ) {
        if address.first == "p" || address.first == "w" {
            let words = try words(at: address, in: transcript).words
            return (words, nil, transcript.words[words.lowerBound].start, transcript.words[words.upperBound - 1].end)
        }
        // A smoothing change held back or taken back has no mark: it is where the words it would replace are.
        let name = { (w: Range<Int>) in "r" + (w.count == 1 ? "\(w.lowerBound)" : "\(w.lowerBound)-\(w.upperBound - 1)") }
        if let words = transcript.smoothing?.changes.first(where: { $0.state != .applied && name($0.words) == address })?.words {
            return (words, nil, transcript.words[words.lowerBound].start, transcript.words[words.upperBound - 1].end)
        }
        guard let (_, mark, tokens) = transcript.mark(at: address) else {
            throw Failure.notFound(
                "There is no \(address): a place is a paragraph (p40-59), words (w24-26) or a mark from `rigo review list` (s24).")
        }
        // A smoothing change that left words out has no tokens: it is where the words it replaced were.
        if case .smoothed(let c) = mark.kind, let words = transcript.smoothing?.changes[c].words {
            return (nil, address, transcript.words[words.lowerBound].start, transcript.words[words.upperBound - 1].end)
        }
        return (nil, address, tokens[mark.tokens.lowerBound].word.start, tokens[mark.tokens.upperBound - 1].word.end)
    }

    /// A speaker by number, from 1, or by name; "new" for a new one where `new` allows it.
    static func speaker(_ name: String, in transcript: Transcript, new: Bool = false) throws -> Int {
        do { return try transcript.speaker(named: name, new: new) } catch { throw Failure(error) }
    }

    /// A laugh by its address (l83.4).
    static func laugh(_ address: String, in transcript: Transcript) throws -> Transcript.Laugh {
        do { return try transcript.laugh(at: address) } catch { throw Failure(error) }
    }

    /// Who laughed, by `--who`.
    static func laughers(_ invocation: Invocation, in transcript: Transcript, default fallback: [Int]) throws -> [Int] {
        switch invocation.values["--who"] {
        case nil: return fallback
        case "unknown": return []
        case "all": return Array(0..<transcript.speakerCount)
        case let who?:
            return Set(try who.split(separator: ",").map { try speaker($0.trimmingCharacters(in: .whitespaces), in: transcript) }).sorted()
        }
    }

    static func edit(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let (words, paragraph) = try words(at: invocation.arguments[2], in: transcript)
        let text = invocation.arguments[3]
        // Text copied from `transcript show` has the laughter tags, which would then stand in it twice.
        if let tag = transcript.laughterTag(in: text, at: words) {
            throw Failure.usage(
                "The text has the laughter tag “\(tag)”: give it without, as laughter stays where it is. The `laugh` commands change it.")
        }
        try make(
            paragraph ? .text([Change.ParagraphText(words: words, text: text)]) : .words(words, text), of: interview, in: loaded, invocation)
    }

    static func act(on invocation: Invocation, _ action: Change.MarkAction) throws {
        let (loaded, interview, _) = try target(invocation)
        try make(.mark(invocation.arguments[2], action), of: interview, in: loaded, invocation)
    }

    static func revertAll(_ invocation: Invocation) throws {
        let (loaded, interview, _) = try target(invocation)
        try make(invocation.flags.contains("--smoothing") ? .revertSmoothing : .revertAll, of: interview, in: loaded, invocation)
    }

    static func smooth(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let id = interview.id.uuidString
        let timeout = try timeout(of: invocation)
        let reply = try change(Agent.Request(kind: .smooth, path: loaded.url.canonicalPath, interview: id), of: loaded.url)
        var interviews = reply.project?.interviews.filter { $0.id == id } ?? []
        if invocation.flags.contains("--wait") {
            interviews = try waitFor(loaded.url, interviews: [id], timeout: timeout)
        }
        try report(interviews, of: loaded.url, json: invocation.json)
        if let reason = interviews.first?.smoothingFailed {
            throw Failure(code: 1, message: "“\(interview.title)” could not be smoothed: \(reason)")
        }
        let project = try load(invocation.arguments[0]).project
        if invocation.flags.contains("--wait"), let now = project.interviews.first(where: { $0.id == interview.id }),
            try transcript(of: now, in: project).smoothing == nil
        {
            throw Failure(code: 1, message: "“\(interview.title)” was not smoothed: its smoothing was stopped.")
        }
    }

    static func setSpeaker(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let speaker = try speaker(invocation.arguments[2], in: transcript)
        var color: Int?
        if let given = invocation.values["--color"] {
            guard let index = colorNames.firstIndex(of: given.lowercased()) else {
                throw Failure.usage("--color is \(colorNames.joined(separator: ", ")), not “\(given)”.")
            }
            color = index
        }
        var interviewer: Bool?
        if let given = invocation.values["--interviewer"] {
            guard given == "yes" || given == "no" else { throw Failure.usage("--interviewer is yes or no, not “\(given)”.") }
            interviewer = given == "yes"
        }
        let name = invocation.values["--name"]
        guard name != nil || color != nil || interviewer != nil else {
            throw Failure.usage("Give the speaker a --name, a --color, --interviewer, or several.")
        }
        try make(.speaker(speaker, name: name, color: color, interviewer: interviewer), of: interview, in: loaded, invocation)
    }

    static func assignSpeaker(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let (words, paragraph) = try words(at: invocation.arguments[2], in: transcript)
        // A new speaker is the app's to number, when it makes the change.
        let speaker = try speaker(invocation.arguments[3], in: transcript, new: true)
        try make(
            .assign(words, to: speaker < transcript.speakerCount ? speaker : nil, paragraph: paragraph), of: interview, in: loaded,
            invocation)
    }

    static func addLaugh(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let place = invocation.arguments[2]
        guard place.first == "w", let word = Int(place.dropFirst()), transcript.words.indices.contains(word),
            let paragraph = transcript.paragraphs.first(where: { $0.words.contains(word) })
        else { throw Failure.usage("Laughter goes after a word, such as w24, not “\(place)”.") }
        // After the word, by its speaker until said otherwise, as the window adds it.
        let end = transcript.words[word].end
        let speakers = try laughers(invocation, in: transcript, default: [paragraph.speaker])
        try make(.laugh(old: nil, new: Transcript.Laugh(start: end, end: end, speakers: speakers)), of: interview, in: loaded, invocation)
    }

    static func setLaugh(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let old = try laugh(invocation.arguments[2], in: transcript)
        guard invocation.values["--who"] != nil else { throw Failure.usage("Say with --who who laughed.") }
        var new = old
        new.speakers = try laughers(invocation, in: transcript, default: old.speakers)
        try make(.laugh(old: old, new: new), of: interview, in: loaded, invocation)
    }

    static func removeLaugh(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        try make(.laugh(old: laugh(invocation.arguments[2], in: transcript), new: nil), of: interview, in: loaded, invocation)
    }

    static func changeDictionary(_ invocation: Invocation, adding: Bool) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let terms = invocation.arguments.dropFirst(2).map(Style.term).filter { !$0.isEmpty }
        let changed = try make(
            adding ? .dictionary(add: terms, remove: []) : .dictionary(add: [], remove: terms), of: interview, in: loaded, invocation)
        if adding, !invocation.json, !changed.dryRun, !changed.name.isEmpty {
            print("The app now looks for the new terms in the recording. Clear matches replace the words; `rigo review list --kind suggestions` lists the likely ones.")
        }
    }

    static func renameInterview(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        try make(.title(invocation.arguments[2]), of: interview, in: loaded, invocation)
    }

    static func removeInterview(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        try refuseOldTranscript(url)
        let loaded = try load(url.path)
        guard loaded.source != "file-unverified" else {
            throw Failure(
                code: 4, message: "Nothing was removed: without the app's answer, the saved file may name another interview than its window.")
        }
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let reply = try change(
            Agent.Request(
                kind: .remove, path: url.canonicalPath, interview: interview.id.uuidString, force: invocation.flags.contains("--force")),
            of: url)
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var removed, title: String
                var trashed: String?
                var interviews: [Agent.InterviewStatus]
            }
            try printJSON(Output(
                removed: interview.id.uuidString, title: interview.title, trashed: reply.trashed, interviews: reply.project?.interviews ?? []))
            return
        }
        print("Removed “\(interview.title)”." + (reply.trashed.map { " A copy of its transcript is in the Trash, which the app opens: \($0)" } ?? ""))
        try report(reply.project?.interviews ?? [], of: url, json: false, failedIsError: false)
    }

    /// Asks the app about a project its window has open, without starting it: a history lives in the window.
    static func askOpen(_ request: Agent.Request) throws -> Agent.Reply {
        switch ask(request) {
        case .reply(let reply): return reply
        case .absent:
            throw Failure(
                code: 1,
                message: "The app is not running, so the interview has no history: a project's window keeps the history of its changes while it is open.")
        case .unreachable(let reason): throw Failure(code: 4, message: reason)
        case .failed(let reason): throw Failure(code: 1, message: reason)
        }
    }

    static func history(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: load(url.path).project)
        let reply = try askOpen(Agent.Request(kind: .history, path: url.canonicalPath, interview: interview.id.uuidString))
        let steps = reply.history ?? []
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var id, title: String
                var steps: [Agent.Step]
            }
            try printJSON(Output(id: interview.id.uuidString, title: interview.title, steps: steps))
            return
        }
        guard !steps.isEmpty else {
            print("“\(interview.title)” has not changed since its project opened in the app.")
            return
        }
        print("“\(interview.title)”, the newest change first:")
        for step in steps {
            let time = step.date.formatted(date: .omitted, time: .standard)
            print("- \(time)  \(step.name), by the \(step.actor.rawValue)" + (step.undone ? " (taken back; Edit > Redo makes it again)" : ""))
        }
    }

    static func undo(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: load(url.path).project)
        let reply = try askOpen(Agent.Request(kind: .undo, path: url.canonicalPath, interview: interview.id.uuidString))
        guard let changed = reply.changed else { throw Failure(code: 1, message: "The app did not say what it took back.") }
        try report(changed, of: interview, json: invocation.json, undo: true)
    }

    static func clip(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        let address = invocation.arguments[2]
        let found = try place(address, in: transcript)
        var context = 0.5
        if let given = invocation.values["--context"] {
            guard let seconds = TimeInterval(given), seconds >= 0 else {
                throw Failure.usage("--context is seconds, such as 2 or 0.5, not “\(given)”.")
            }
            context = seconds
        }
        let url = URL(fileURLWithPath: (invocation.arguments[3] as NSString).expandingTildeInPath).standardizedFileURL
        let format: AudioFormatID
        switch url.pathExtension.lowercased() {
        case "m4a": format = kAudioFormatMPEG4AAC
        case "wav": format = kAudioFormatLinearPCM
        default: throw Failure.usage("A clip is an .m4a or a .wav file, not “\(url.lastPathComponent)”.")
        }
        let exists = FileManager.default.fileExists(atPath: url.path)
        if exists, !invocation.flags.contains("--replace") {
            throw Failure(code: 1, message: "\(url.path) exists; add --replace to replace it.")
        }
        var stale = false
        guard let bookmark = transcript.recordingBookmark,
            let recording = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
            FileManager.default.isReadableFile(atPath: recording.path)
        else {
            throw Failure(
                code: 1,
                message: "The recording of “\(interview.title)” was moved or deleted. The user finds it with Locate… below its "
                    + "transcript in the app.")
        }
        if exists,
            let given = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
            let recorded = try? recording.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
            given.isEqual(recorded)
        {
            throw Failure(
                code: 1, message: "\(url.path) is the recording of “\(interview.title)”; write the clip to another file.")
        }
        let start = max(0, found.start - context)
        var end = found.end + context
        do {
            let source = try AVAudioFile(forReading: recording)
            let rate = source.processingFormat.sampleRate
            source.framePosition = AVAudioFramePosition(start * rate)
            let count = AVAudioFrameCount(max(0, AVAudioFramePosition(min(end * rate, Double(source.length))) - source.framePosition))
            guard count > 0 else {
                throw Failure.usage("\(address) takes no time in the recording; give --context, such as 1, to hear around it.")
            }
            let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: count)!
            // AVAudioFile's length is an estimate for AAC and MP3, so reading the last frames can fail.
            do { try source.read(into: buffer, frameCount: count) } catch { if buffer.frameLength == 0 { throw error } }
            end = start + Double(buffer.frameLength) / rate
            // Written beside the file, then put in its place, so a failure leaves a file to replace as it was.
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let written = folder.appending(path: url.lastPathComponent)
            var settings: [String: Any] = [
                AVFormatIDKey: format, AVSampleRateKey: rate, AVNumberOfChannelsKey: source.processingFormat.channelCount,
            ]
            if format == kAudioFormatLinearPCM {
                settings[AVLinearPCMBitDepthKey] = 16
                settings[AVLinearPCMIsFloatKey] = false
                settings[AVLinearPCMIsBigEndianKey] = false
            }
            let file = try AVAudioFile(
                forWriting: written, settings: settings, commonFormat: source.processingFormat.commonFormat,
                interleaved: source.processingFormat.isInterleaved)
            try file.write(from: buffer)
            file.close()
            if exists {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: written)
            } else {
                try FileManager.default.moveItem(at: written, to: url)
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(code: 1, message: "The clip could not be written: \(error.localizedDescription)")
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, file: String
                var start, end: TimeInterval
            }
            try printJSON(Output(source: loaded.source, file: url.path, start: start, end: end))
        } else {
            print("Wrote \(address) of “\(interview.title)”, the recording from " + String(format: "%.1f s to %.1f s", start, end)
                + ", to \(url.path).")
        }
    }

    static func export(_ invocation: Invocation) throws {
        // A dash writes text or subtitles to standard output.
        let destination = invocation.arguments[2]
        func value<T: RawRepresentable<String> & CaseIterable>(_ option: String, _ fallback: T) throws -> T {
            guard let given = invocation.values[option] else { return fallback }
            guard let value = T(rawValue: given) else {
                throw Failure.usage("\(option) is \(T.allCases.map(\.rawValue).joined(separator: ", ")), not “\(given)”.")
            }
            return value
        }
        let format = try value("--format", Export.Format.word)
        if format == .subtitles, invocation.values["--timestamps"] != nil {
            throw Failure.usage("Subtitles have their own times; leave out --timestamps.")
        }
        let timestamps = try value("--timestamps", Export.Timestamps.paragraph)
        let rules: Export.Rules?
        switch invocation.values["--rules"] ?? "none" {
        case "none": rules = nil
        case "dresing-pehl":
            guard invocation.values["--timestamps"] == nil else {
                throw Failure.usage("Dresing & Pehl's rules have no timestamps; leave out --timestamps.")
            }
            rules = .dresingPehl(numbers: !invocation.flags.contains("--no-numbers"))
        case "kuckartz": rules = .kuckartz(times: timestamps != .none)
        case let given: throw Failure.usage("--rules is none, dresing-pehl or kuckartz, not “\(given)”.")
        }
        if format == .subtitles, rules != nil {
            throw Failure.usage("Subtitles follow no transcription rules; leave out --rules.")
        }
        if invocation.flags.contains("--no-numbers"), rules != .dresingPehl(numbers: false) {
            throw Failure.usage("--no-numbers is for --rules dresing-pehl.")
        }
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        let data = try ExportSheet.data(of: transcript, as: format, timestamps: timestamps, rules: rules)
        if destination == "-" {
            guard format != .word else { throw Failure.usage("A Word file cannot go to standard output; give a file.") }
            FileHandle.standardOutput.write(data)
            return
        }
        let url = URL(fileURLWithPath: (destination as NSString).expandingTildeInPath).standardizedFileURL
        if FileManager.default.fileExists(atPath: url.path), !invocation.flags.contains("--replace") {
            throw Failure(code: 1, message: "\(url.path) exists; add --replace to replace it.")
        }
        do {
            try data.write(to: url, options: invocation.flags.contains("--replace") ? .atomic : .withoutOverwriting)
        } catch {
            throw Failure(code: 1, message: "\(url.path) could not be written: \(error.localizedDescription)")
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, file, format: String
            }
            try printJSON(Output(source: loaded.source, file: url.path, format: format.rawValue))
        } else {
            print("Exported “\(interview.title)” to \(url.path).")
        }
    }
}

extension Array {
    fileprivate var nonEmpty: Self? { isEmpty ? nil : self }
}
