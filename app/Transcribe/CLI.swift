import AppKit
import Synchronization
import TranscribeKit

/// The command line, for agents and scripts: the app's own executable with a command as its first argument
/// (`Entry`). It reads a project from the app when a window has it open, so what is on screen counts, and from the
/// file otherwise.
@MainActor
enum CLI {
    struct Failure: Error {
        var code: Int32
        var message: String

        static func usage(_ message: String) -> Failure { Failure(code: 2, message: message) }
        static func notFound(_ message: String) -> Failure { Failure(code: 3, message: message) }
    }

    static let exitCodes: [(code: Int32, meaning: String)] = [
        (0, "Done."),
        (1, "Failed; the message says why."),
        (2, "Used wrongly: an unknown command, option or value, or a name that fits more than one interview."),
        (3, "Not found: the project, the interview, or its transcript."),
        (4, "The app could not be reached or started, most likely because the agent's sandbox blocks its socket; the message says what to allow."),
        (5, "The wait ended before the transcriptions did; they go on in the app."),
    ]

    struct Option {
        let name: String
        /// What the option's value is, or nil for a flag.
        let value: String?
        let summary: String
    }

    struct Command {
        let name: String
        let arguments: [String]
        let options: [Option]
        let summary: String
        let run: @MainActor (Invocation) throws -> Void

        var usage: String {
            ([name] + arguments.map { $0.hasSuffix("...") ? "<\($0.dropLast(3))>..." : "<\($0)>" }
                + options.map { option in option.value.map { "[\(option.name) <\($0)>]" } ?? "[\(option.name)]" })
                .joined(separator: " ")
        }
    }

    struct Invocation {
        var arguments: [String]
        var values: [String: String]
        var flags: Set<String>
        var json: Bool { flags.contains("--json") }
    }

    static let json = Option(name: "--json", value: nil, summary: "Print JSON for a program to read.")

    static let commands: [Command] = [
        Command(name: "help", arguments: [], options: [json], summary: "Lists the commands; with --json, also their options and the exit codes.", run: help),
        Command(name: "guide", arguments: [], options: [], summary: "Explains the app: what the user sees, where, and how the commands fit in. Read it first.", run: guide),
        Command(name: "version", arguments: [], options: [json], summary: "The app's version and where it is.", run: version),
        Command(name: "status", arguments: [], options: [json], summary: "Whether the app runs, and what each of its windows shows the user right now.", run: status),
        Command(name: "project show", arguments: ["project"], options: [json], summary: "A project's interviews: their state, length, speakers, marks to check and dictionary.", run: showProject),
        Command(
            name: "transcript show", arguments: ["project", "interview"], options: [json],
            summary: "An interview's transcript as it reads in the app, paragraph by paragraph, each with its address.",
            run: showTranscript),
        Command(
            name: "review list", arguments: ["project", "interview"],
            options: [
                Option(name: "--kind", value: "uncertain|heard|suggestions|names|corrections", summary: "Only marks of this kind."),
                json,
            ],
            summary: "The marks the Review panel lists for an interview, each with its address.", run: listReview),
        Command(
            name: "export", arguments: ["project", "interview", "file"],
            options: [
                Option(name: "--format", value: "word|text|subtitles", summary: "Word (.docx, the default), plain text or subtitles (.srt)."),
                Option(name: "--timestamps", value: "paragraph|turn|none", summary: "Which paragraphs get their time; each, by default."),
                Option(name: "--labels", value: "named|numbered", summary: "Speakers by their names (the default) or as Speaker 1, 2."),
                Option(name: "--replace", value: nil, summary: "Replace the file if it exists."),
                json,
            ],
            summary: "Exports an interview's transcript as the app's Export does; a file of - writes text or subtitles to standard output.",
            run: export),
        Command(
            name: "project create", arguments: ["project"], options: [json],
            summary: "Creates an empty project, a file ending in .transcribe.", run: createProject),
        Command(
            name: "project open", arguments: ["project"], options: [json],
            summary: "Opens a project in the app, starting it in the background if needed. Interviews waiting to be transcribed resume.",
            run: openProject),
        Command(
            name: "add", arguments: ["project", "recording..."], options: [wait, timeout, json],
            summary: "Adds recordings to a project in the app, which opens it and transcribes them one after another, the first added first.",
            run: add),
        Command(
            name: "wait", arguments: ["project"], options: [timeout, json],
            summary: "Waits until the interviews of a project open in the app are transcribed, telling on standard error how far they are.",
            run: waitForProject),
        Command(
            name: "retry", arguments: ["project", "interview"], options: [wait, timeout, json],
            summary: "Transcribes an interview again whose transcription failed, as its Try Again does.", run: retry),
    ]

    static let wait = Option(name: "--wait", value: nil, summary: "Wait until the transcriptions end, as `transcribe wait` does.")
    static let timeout = Option(
        name: "--timeout", value: "seconds", summary: "Stop waiting after this long, with exit code 5; the transcriptions go on.")

    // MARK: Running

    /// Runs a command line and returns the exit code.
    static func run(_ arguments: [String]) -> Int32 {
        do {
            let words = arguments.prefix { !$0.hasPrefix("-") }
            guard let command = commands.filter({ words.starts(with: $0.name.split(separator: " ").map(String.init)) })
                .max(by: { $0.name.count < $1.name.count })
            else {
                if arguments.first == "--help" || arguments.first == "-h" {
                    try help(Invocation(arguments: [], values: [:], flags: []))
                    return 0
                }
                throw Failure.usage("Unknown command “\(arguments.prefix(2).joined(separator: " "))”. Run `transcribe help` for the commands.")
            }
            try command.run(parse(Array(arguments.dropFirst(command.name.split(separator: " ").count)), for: command))
            return 0
        } catch let failure as Failure {
            FileHandle.standardError.write(Data("transcribe: \(failure.message)\n".utf8))
            return failure.code
        } catch {
            FileHandle.standardError.write(Data("transcribe: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func parse(_ arguments: [String], for command: Command) throws -> Invocation {
        var invocation = Invocation(arguments: [], values: [:], flags: [])
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("--"), argument != "-" else {
                invocation.arguments.append(argument)
                continue
            }
            guard let option = command.options.first(where: { $0.name == argument }) else {
                throw Failure.usage("`\(command.name)` has no option \(argument). Usage: transcribe \(command.usage)")
            }
            if let value = option.value {
                guard let given = rest.popFirst() else { throw Failure.usage("\(argument) needs a value: \(value).") }
                invocation.values[argument] = given
            } else {
                invocation.flags.insert(argument)
            }
        }
        // A last argument ending in "..." takes one value or more.
        let count = invocation.arguments.count, expected = command.arguments.count
        guard command.arguments.last?.hasSuffix("...") == true ? count >= expected : count == expected else {
            throw Failure.usage("Usage: transcribe \(command.usage)")
        }
        return invocation
    }

    private static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func warn(_ message: String) {
        FileHandle.standardError.write(Data("transcribe: \(message)\n".utf8))
    }

    // MARK: Talking to the app

    enum Answer {
        case reply(Agent.Reply)
        /// The app is not running.
        case absent
        /// The app could not be asked; the reason, for the user.
        case unreachable(String)
        /// The app answered that it could not do it, and why.
        case failed(String)
    }

    static func ask(_ request: Agent.Request, timeout seconds: Int = 30) -> Answer {
        let fd: Int32
        switch Socket.connect(to: Agent.socketPath) {
        case .connected(let connected): fd = connected
        case .absent: return .absent
        case .refused(let error):
            return .unreachable(
                "The app's socket \(Agent.socketPath) refused the connection (\(String(cString: strerror(error)))). An "
                    + "agent's sandbox blocks it most likely: in Claude Code, add the path to `sandbox.network.allowUnixSockets` "
                    + "in the settings; in Codex, allow it with `--allow-unix-socket` or its sandbox settings; or run this command "
                    + "outside the sandbox. A sandbox also keeps this command line from starting the app, so if it is not "
                    + "running, ask the user to open Transcribe.")
        }
        defer { close(fd) }
        // The app answers from its main thread; a dialog in front of it does not stop that, a hang would.
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let line = try? JSONEncoder().encode(request) else { return .unreachable("The request could not be written.") }
        Socket.write(line + Data([10]), to: fd)
        let data = Socket.readAll(fd)
        guard let reply = try? JSONDecoder().decode(Agent.Reply.self, from: data) else {
            return .unreachable(data.isEmpty ? "The app did not answer within \(seconds) seconds." : "The app's answer could not be read.")
        }
        if let error = reply.error { return .failed(error) }
        guard reply.protocol == Agent.protocolVersion else {
            return .failed("The running app is another version than this command line; quit it and use one copy of the app.")
        }
        return .reply(reply)
    }

    /// A project as the app has it open, or as its file is.
    struct Loaded {
        var project: Project
        var url: URL
        /// "app" when its window had it, "file" when the app does not have it open, "file-unverified" when the app
        /// could not be asked, so a window may show changes the file lacks.
        var source: String
        var edited: Bool?
    }

    static func load(_ path: String) throws -> Loaded {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notFound("There is no project at \(path).") }
        var source = "file"
        switch ask(Agent.Request(kind: .snapshot, path: url.canonicalPath)) {
        case .reply(let reply):
            if let snapshot = reply.snapshot {
                var project = Project(interviews: snapshot.interviews, appliesClearMatches: snapshot.appliesClearMatches)
                for (id, transcript) in snapshot.transcripts {
                    if let id = UUID(uuidString: id) { project.transcripts[id] = transcript }
                }
                return Loaded(project: project, url: url, source: "app", edited: snapshot.edited)
            }
        case .absent:
            break
        case .unreachable(let reason), .failed(let reason):
            source = "file-unverified"
            warn("\(reason) Read the file instead; if the project is open in the app, it may show changes the file lacks.")
        }
        do {
            return Loaded(project: try Project(file: read(url), isTranscript: url.pathExtension == "transcript"), url: url, source: source)
        } catch {
            throw Failure(code: 1, message: "The project at \(path) could not be read: \(error.localizedDescription)")
        }
    }

    /// A file or folder read by plain file calls: `FileWrapper(url:)` asks Launch Services, which agents' sandboxes block.
    private static func read(_ url: URL) throws -> FileWrapper {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        let file: FileWrapper
        if isFolder.boolValue {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            file = FileWrapper(directoryWithFileWrappers: try Dictionary(uniqueKeysWithValues: names.map {
                ($0, try read(url.appending(path: $0)))
            }))
        } else {
            file = FileWrapper(regularFileWithContents: try Data(contentsOf: url))
        }
        file.filename = url.lastPathComponent
        return file
    }

    /// Asks the app to open or change a project. When the app is not running, it starts first: in the background, with
    /// the project, so neither its start window nor news of an update shows.
    static func change(_ request: Agent.Request, of url: URL) throws -> Agent.Reply {
        // Long, as reading a recording may wait for the user to let the app into a folder.
        let seconds = 300
        var answer = ask(request, timeout: seconds)
        if case .absent = answer {
            try launch(with: url)
            answer = ask(request, timeout: seconds)
        }
        switch answer {
        case .reply(let reply): return reply
        case .absent: throw Failure(code: 4, message: "The app quit while it started.")
        case .unreachable(let reason):
            throw Failure(
                code: 4,
                message: reason.hasPrefix("The app did not answer")
                    ? "\(reason) macOS may be asking the user whether Transcribe may read a folder; `transcribe status` cannot see that."
                    : reason)
        case .failed(let reason): throw Failure(code: 1, message: reason)
        }
    }

    private static func launch(with url: URL) throws {
        final class Outcome: Sendable {
            let error = Mutex<String?>(nil)
        }
        let outcome = Outcome()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.arguments = ["-\(Agent.launchedKey)", "YES"]
        NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: configuration) { _, error in
            if let error { outcome.error.withLock { $0 = error.localizedDescription } }
        }
        let deadline = Date.now + 60
        while Date.now < deadline {
            if case .connected(let fd) = Socket.connect(to: Agent.socketPath) {
                close(fd)
                return
            }
            if let error = outcome.error.withLock({ $0 }) {
                throw Failure(
                    code: 4,
                    message: "The app could not be started: \(error) An agent's sandbox blocks starting it, most likely; ask "
                        + "the user to open Transcribe, or run this command outside the sandbox.")
            }
            RunLoop.current.run(until: .now + 0.1)
        }
        throw Failure(code: 4, message: "The app did not start within a minute. macOS may be asking the user about it first.")
    }

    /// An interview by its id, the start of its id, or its title.
    static func interview(_ name: String, in project: Project) throws -> Interview {
        let interviews = project.interviews
        let found =
            interviews.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }.nonEmpty
            ?? interviews.filter { $0.title == name }.nonEmpty
            ?? interviews.filter { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }.nonEmpty
            ?? (name.count >= 4 ? interviews.filter { $0.id.uuidString.lowercased().hasPrefix(name.lowercased()) } : [])
        guard let first = found.first else {
            throw Failure.notFound(
                "No interview “\(name)”. The project has: " + interviews.map { "“\($0.title)” (\($0.id.uuidString))" }.joined(separator: ", "))
        }
        guard found.count == 1 else {
            throw Failure.usage("“\(name)” fits several interviews; use an id: " + found.map { "\($0.id.uuidString) “\($0.title)”" }.joined(separator: ", "))
        }
        return first
    }

    static func transcript(of interview: Interview, in project: Project) throws -> Transcript {
        guard let transcript = project.transcripts[interview.id] else {
            throw Failure.notFound("“\(interview.title)” has no transcript yet: it is waiting to be transcribed.")
        }
        return transcript
    }

    // MARK: Addresses

    /// A paragraph's address: `p` and the number of its first recognized word.
    static func address(of paragraph: Transcript.Paragraph) -> String {
        "p\(paragraph.words.lowerBound)"
    }

    /// A mark's address: its kind's letter and the recognized words it is on, which stay the same while the text
    /// around them changes. Words added between others are `c41+` after word 41, or `c+42` at the start of the
    /// paragraph that begins with word 42.
    static func address(of mark: Mark, in transcript: Transcript, paragraph: Transcript.Paragraph, tokens: [Transcript.Token]) -> String {
        func span(_ words: Range<Int>) -> String {
            words.count == 1 ? "\(words.lowerBound)" : "\(words.lowerBound)-\(words.upperBound - 1)"
        }
        switch mark.kind {
        case .uncertain(let words, _): return "u" + span(words)
        case .suggestion(let match): return "s" + span(transcript.matches[match].words)
        case .heard(let alternative): return "h" + span(transcript.alternatives![alternative].words)
        case .correction:
            let replaced = tokens[mark.tokens.lowerBound].recognized
            if !replaced.isEmpty { return "c" + span(replaced) }
            return replaced.lowerBound > paragraph.words.lowerBound ? "c\(replaced.lowerBound - 1)+" : "c+\(replaced.lowerBound)"
        }
    }

    // MARK: Commands

    private static func help(_ invocation: Invocation) throws {
        if invocation.json {
            struct Output: Encodable {
                struct Command: Encodable {
                    var name, usage, summary: String
                    var arguments: [String]
                    var options: [Option]
                }
                struct Option: Encodable { var name, summary: String; var value: String? }
                struct Code: Encodable { var code: Int32; var meaning: String }
                var schema = 1
                var commands: [Command]
                var exitCodes: [Code]
            }
            try printJSON(Output(
                commands: commands.map {
                    .init(
                        name: $0.name, usage: "transcribe \($0.usage)", summary: $0.summary, arguments: $0.arguments,
                        options: $0.options.map { .init(name: $0.name, summary: $0.summary, value: $0.value) })
                },
                exitCodes: exitCodes.map { .init(code: $0.code, meaning: $0.meaning) }))
            return
        }
        print("""
            Transcribe's command line, for agents. Run `transcribe guide` first: it explains the app, what the user \
            sees in it, and how these commands fit in. Without `transcribe` on the PATH, run the app's executable, \
            \(Bundle.main.executablePath ?? "Transcribe.app/Contents/MacOS/Transcribe").

            Commands:
            """)
        for command in commands {
            print("  transcribe \(command.usage)\n      \(command.summary)")
        }
        print("\nExit codes:")
        for (code, meaning) in exitCodes { print("  \(code)  \(meaning)") }
    }

    private static func guide(_ invocation: Invocation) throws {
        guard let url = Bundle.main.url(forResource: "Guide", withExtension: "md"), let text = try? String(contentsOf: url, encoding: .utf8)
        else { throw Failure(code: 1, message: "The guide is missing from the app.") }
        print(text, terminator: "")
    }

    private static func version(_ invocation: Invocation) throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?", build = info["CFBundleVersion"] as? String ?? "?"
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var version, build, app: String
                var `protocol` = Agent.protocolVersion
            }
            try printJSON(Output(version: version, build: build, app: Bundle.main.bundlePath))
        } else {
            print("Transcribe \(version) (\(build)), \(Bundle.main.bundlePath)")
        }
    }

    private static func status(_ invocation: Invocation) throws {
        switch ask(Agent.Request(kind: .status)) {
        case .unreachable(let reason):
            throw Failure(code: 4, message: reason)
        case .failed(let reason):
            throw Failure(code: 1, message: reason)
        case .absent:
            if invocation.json {
                struct Output: Encodable {
                    var schema = 1
                    var running = false
                }
                try printJSON(Output())
            } else {
                print("Transcribe is not running.")
            }
        case .reply(let reply):
            guard let status = reply.status else { throw Failure(code: 1, message: "The app sent no status.") }
            if invocation.json {
                struct Output: Encodable {
                    var schema = 1
                    var running = true
                    var status: Agent.AppStatus
                }
                try printJSON(Output(status: status))
                return
            }
            print("Transcribe \(status.version) is running, \(status.active ? "in front" : "in the background"): \(status.app)")
            if let dialog = status.dialog { print("A dialog waits for the user: \(dialog.joined(separator: " "))") }
            if status.startWindow { print("The start window is open.") }
            if status.projects.isEmpty { print("No project is open.") }
            for project in status.projects {
                var window = "Project “\(project.name)”, \(project.path ?? "never saved")"
                if project.edited == true { window += ", unsaved changes" }
                if project.front == true { window += ", the front window" }
                if project.minimized == true { window += ", minimized" }
                print(window)
                switch project.shows {
                case "transcript": print("  shows the transcript of “\(project.interview?.title ?? "")”")
                case "progress": print("  shows the progress of “\(project.interview?.title ?? "")”")
                default: print("  shows the project overview")
                }
                if let panel = project.panel { print("  the \(panel == "review" ? "Review" : "Dictionary") panel is open on the right") }
                if let sheet = project.sheet { print("  a sheet waits for the user: \(sheet.joined(separator: " "))") }
                for interview in project.interviews {
                    print("  - \(interview.title) (\(interview.id)): \(interview.state), “\(interview.sidebar)”")
                }
            }
        }
    }

    private static func showProject(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        struct Interview: Encodable {
            var id, title, state, recording: String
            var duration: TimeInterval
            var speakers: [String]?
            var toCheck: Int?
            var dictionary: [String]
            var added: Date
        }
        let interviews = project.interviews.map { interview in
            let transcript = project.transcripts[interview.id]
            return Interview(
                id: interview.id.uuidString, title: interview.title, state: transcript == nil ? "waiting" : "transcribed",
                recording: transcript?.recording ?? interview.queued?.name ?? "",
                duration: transcript?.duration ?? interview.queued?.duration ?? 0,
                speakers: transcript.map { t in (0..<t.speakerCount).map(t.speakerName) },
                toCheck: transcript?.review.filter(\.mark.needsCheck).count, dictionary: interview.dictionary,
                added: interview.added)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, path, name: String
                var edited: Bool?
                var appliesClearMatches: Bool
                var interviews: [Interview]
            }
            try printJSON(Output(
                source: loaded.source, path: loaded.url.canonicalPath, name: loaded.url.deletingPathExtension().lastPathComponent,
                edited: loaded.edited, appliesClearMatches: project.appliesClearMatches, interviews: interviews))
            return
        }
        print(
            "\(loaded.url.deletingPathExtension().lastPathComponent): \(interviews.count) interview\(interviews.count == 1 ? "" : "s")"
                + (loaded.edited == true ? ", unsaved changes in the app" : ""))
        for interview in interviews {
            var line = "- \(interview.title) (\(interview.id)): \(interview.state), \(Style.clock(interview.duration, duration: interview.duration))"
            if let speakers = interview.speakers { line += ", \(speakers.joined(separator: " and "))" }
            if let toCheck = interview.toCheck { line += ", \(toCheck) to check" }
            if !interview.dictionary.isEmpty { line += "; dictionary: \(interview.dictionary.joined(separator: ", "))" }
            print(line)
        }
    }

    private static func showTranscript(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Paragraph: Encodable {
            var address, speaker, text: String
            var start, end: TimeInterval
        }
        let paragraphs = transcript.paragraphs
        let tokens = paragraphs.map(transcript.tokens(of:))
        let laughs = transcript.laughs(in: paragraphs) { tokens[$0] }
        let language = transcript.tagLanguage
        let out = paragraphs.enumerated().map { p, paragraph in
            let tag = { transcript.tag(of: $0, speaker: paragraph.speaker, language: language, name: transcript.speakerName) }
            let text = transcript.reading(of: paragraph, laughs: laughs[p], tag: tag).map(\.text).joined()
                .trimmingCharacters(in: .whitespaces)
            return Paragraph(
                address: address(of: paragraph), speaker: transcript.speakerName(paragraph.speaker), text: text,
                start: tokens[p].first?.word.start ?? transcript.words[paragraph.words.lowerBound].start,
                end: tokens[p].last?.word.end ?? transcript.words[paragraph.words.upperBound - 1].end)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, id, title, recording: String
                var duration: TimeInterval
                var speakers: [String]
                var paragraphs: [Paragraph]
            }
            try printJSON(Output(
                source: loaded.source, id: interview.id.uuidString, title: interview.title, recording: transcript.recording,
                duration: transcript.duration, speakers: (0..<transcript.speakerCount).map(transcript.speakerName),
                paragraphs: out))
            return
        }
        print("\(interview.title), \(Style.clock(transcript.duration, duration: transcript.duration))\n")
        for paragraph in out {
            print("\(paragraph.address)  \(paragraph.speaker)  \(Style.clock(paragraph.start, duration: transcript.duration))\n\(paragraph.text)\n")
        }
    }

    private static func listReview(_ invocation: Invocation) throws {
        let filter: ReviewFilter
        switch invocation.values["--kind"] {
        case nil: filter = .everything
        case "uncertain": filter = .uncertain
        case "heard": filter = .heard
        case "suggestions": filter = .suggestions
        case "names": filter = .names
        case "corrections": filter = .corrections
        case let other?: throw Failure.usage("--kind is uncertain, heard, suggestions, names or corrections, not “\(other)”.")
        }
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Item: Encodable {
            var address, kind, paragraph, text, before, after: String
            var time: TimeInterval
            /// Whether the Review panel counts it as still to check; corrections are done.
            var toCheck: Bool
            /// What a suggestion or the second opinion proposes instead.
            var proposal: String?
            /// The dictionary term of a suggestion, or of the suggestion a correction came from.
            var term: String?
            /// For a suggestion: "dictionary", or "name" for a name that recurs in the interview.
            var origin: String?
            /// For a correction: the recognized words it replaced, empty for added words.
            var original: String?
            var confidence: Float?
        }
        let paragraphs = transcript.paragraphs
        var tokens: [Int: [Transcript.Token]] = [:]
        let items = transcript.review.filter { filter.shows($0.mark, in: transcript) }.map { item in
            let paragraph = paragraphs[item.paragraph]
            let paragraphTokens = tokens[item.paragraph] ?? transcript.tokens(of: paragraph)
            tokens[item.paragraph] = paragraphTokens
            var out = Item(
                address: address(of: item.mark, in: transcript, paragraph: paragraph, tokens: paragraphTokens), kind: "",
                paragraph: address(of: paragraph), text: item.text, before: item.before, after: item.after, time: item.time,
                toCheck: item.mark.needsCheck)
            switch item.mark.kind {
            case .uncertain(_, let confidence):
                out.kind = "uncertain"
                out.confidence = confidence
            case .suggestion(let m):
                let match = transcript.matches[m]
                out.kind = "suggestion"
                out.proposal = match.text
                out.term = match.term
                out.origin = match.source.rawValue
            case .heard(let a):
                out.kind = "heard"
                out.proposal = transcript.alternatives![a].text
            case .correction(let original, let term):
                out.kind = "correction"
                out.original = original
                out.term = term
            }
            return out
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, id, title: String
                var marks: [Item]
            }
            try printJSON(Output(source: loaded.source, id: interview.id.uuidString, title: interview.title, marks: items))
            return
        }
        let toCheck = items.filter(\.toCheck).count
        print("\(interview.title): \(items.count) marks, \(toCheck) to check\n")
        for item in items {
            var line = "\(item.address)  \(item.paragraph)  \(Style.clock(item.time, duration: transcript.duration))  \(item.kind)"
            switch item.kind {
            case "suggestion": line += " “\(item.proposal ?? "")” (\(item.origin == "name" ? "a name in the interview" : "dictionary"))"
            case "heard": line += " “\(item.proposal ?? "")” (second opinion)"
            case "correction": line += item.original?.isEmpty == false ? " of “\(item.original!)”" : " (added words)"
            default: break
            }
            print("\(line)\n    …\(item.before) [\(item.text)] \(item.after)…")
        }
    }

    // MARK: Changing projects, in the app

    private static func file(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private static func existingProject(_ path: String) throws -> URL {
        let url = file(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notFound("There is no project at \(path).") }
        return url
    }

    private static func timeout(of invocation: Invocation) throws -> Double? {
        guard let given = invocation.values["--timeout"] else { return nil }
        guard let seconds = Double(given), seconds >= 0 else { throw Failure.usage("--timeout is a number of seconds, not “\(given)”.") }
        return seconds
    }

    private static func createProject(_ invocation: Invocation) throws {
        let url = file(invocation.arguments[0])
        guard url.pathExtension == "transcribe" else { throw Failure.usage("A project's file name ends in .transcribe.") }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure(code: 1, message: "\(url.path) exists already.") }
        do {
            try Project.package(of: Project(), transcripts: [:]).write(to: url, originalContentsURL: nil)
        } catch {
            throw Failure(code: 1, message: "The project could not be created: \(error.localizedDescription)")
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var path: String
            }
            try printJSON(Output(path: url.canonicalPath))
        } else {
            print("Created the project \(url.canonicalPath). `transcribe add` adds recordings to it.")
        }
    }

    private static func openProject(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let reply = try change(Agent.Request(kind: .open, path: url.canonicalPath), of: url)
        if !invocation.json { print("The project is open in the app.") }
        // Opening it went well, whatever happened to its interviews before.
        try report(reply.project?.interviews ?? [], of: url, json: invocation.json, failedIsError: false)
    }

    private static func add(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let timeout = try timeout(of: invocation)
        let recordings = try invocation.arguments.dropFirst().map { path in
            let recording = file(path)
            guard FileManager.default.fileExists(atPath: recording.path) else { throw Failure.notFound("There is no recording at \(path).") }
            return recording.path
        }
        let reply = try change(Agent.Request(kind: .add, path: url.canonicalPath, recordings: recordings), of: url)
        let ids = Set(reply.added ?? [])
        var interviews = reply.project?.interviews.filter { ids.contains($0.id) } ?? []
        if invocation.flags.contains("--wait"), !ids.isEmpty {
            interviews = try waitFor(url, interviews: ids, timeout: timeout)
        } else if !invocation.json, !ids.isEmpty {
            print("The app transcribes in the project's window; `transcribe wait` waits until it is done.")
        }
        try report(interviews, of: url, unreadable: reply.unreadable ?? [], json: invocation.json)
    }

    private static func waitForProject(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        try report(waitFor(url, interviews: nil, timeout: timeout(of: invocation)), of: url, json: invocation.json)
    }

    private static func retry(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let id = interview.id.uuidString
        let reply = try change(Agent.Request(kind: .retry, path: loaded.url.canonicalPath, interview: id), of: loaded.url)
        var interviews = reply.project?.interviews.filter { $0.id == id } ?? []
        if invocation.flags.contains("--wait") {
            interviews = try waitFor(loaded.url, interviews: [id], timeout: timeout(of: invocation))
        }
        try report(interviews, of: loaded.url, json: invocation.json)
    }

    /// Waits until the interviews, all of the project's when nil, are transcribed or failed. Says on standard error how
    /// far each is: when a step begins, and every half minute.
    private static func waitFor(_ url: URL, interviews ids: Set<String>?, timeout: Double?) throws -> [Agent.InterviewStatus] {
        let started = Date.now
        var said: [String: (step: String, at: Date)] = [:]
        while true {
            var project: Agent.ProjectStatus?
            switch ask(Agent.Request(kind: .status)) {
            case .reply(let reply): project = reply.status?.projects.first { $0.path == url.canonicalPath }
            case .absent: break
            case .unreachable(let reason): throw Failure(code: 4, message: reason)
            case .failed(let reason): throw Failure(code: 1, message: reason)
            }
            guard let project else {
                // Only the project's window transcribes.
                let waiting = try load(url.path).project.interviews.filter {
                    $0.queued != nil && ids?.contains($0.id.uuidString) ?? true
                }
                guard waiting.isEmpty else {
                    throw Failure(
                        code: 1,
                        message: "The project is not open in the app, so nothing transcribes "
                            + waiting.map { "“\($0.title)”" }.joined(separator: ", ") + ". `transcribe project open` resumes.")
                }
                return []
            }
            let watched = project.interviews.filter { ids?.contains($0.id) ?? true }
            let going = watched.filter { $0.state == "waiting" || $0.state == "working" }
            if going.isEmpty { return watched }
            for interview in going {
                let step = interview.sidebar.components(separatedBy: " · ").first ?? interview.sidebar
                if let last = said[interview.id], last.step == step, Date.now.timeIntervalSince(last.at) < 30 { continue }
                said[interview.id] = (step, .now)
                FileHandle.standardError.write(Data("“\(interview.title)”: \(interview.sidebar)\n".utf8))
            }
            if let timeout, Date.now.timeIntervalSince(started) >= timeout {
                throw Failure(
                    code: 5,
                    message: "Stopped waiting after \(Int(timeout)) seconds; the app goes on with "
                        + going.map { "“\($0.title)” (\($0.id))" }.joined(separator: ", ") + ". `transcribe wait` waits again.")
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// Prints interviews as the sidebar shows them; fails when one failed or a file could not be read.
    private static func report(
        _ interviews: [Agent.InterviewStatus], of url: URL, unreadable: [String] = [], json: Bool, failedIsError: Bool = true
    ) throws {
        if json {
            struct Output: Encodable {
                var schema = 1
                var project: String
                var interviews: [Agent.InterviewStatus]
                var unreadable: [String]
            }
            try printJSON(Output(project: url.canonicalPath, interviews: interviews, unreadable: unreadable))
        } else {
            for interview in interviews {
                print("- \(interview.title) (\(interview.id)): \(interview.state), “\(interview.sidebar)”")
            }
        }
        var problems: [String] = []
        if !unreadable.isEmpty {
            problems.append(
                "macOS cannot play \(unreadable.joined(separator: ", ")); add audio or video recordings, such as M4A, MP3, "
                    + "WAV, MP4 or MOV.")
        }
        let failed = failedIsError ? interviews.filter { $0.state == "failed" } : []
        if !failed.isEmpty {
            problems.append(
                failed.map { "“\($0.title)” could not be transcribed: \($0.sidebar)." }.joined(separator: " ")
                    + " `transcribe retry` tries again.")
        }
        if !problems.isEmpty { throw Failure(code: 1, message: problems.joined(separator: " ")) }
    }

    private static func export(_ invocation: Invocation) throws {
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
        let timestamps = try value("--timestamps", Export.Timestamps.paragraph)
        let labels = try value("--labels", Export.Labels.named)
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        let data = try ExportSheet.data(of: transcript, as: format, timestamps: timestamps, labels: labels)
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
            try data.write(to: url)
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
