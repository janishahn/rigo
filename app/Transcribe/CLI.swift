import AVFoundation
import AppKit
import Synchronization
import TranscribeKit

/// The command line, for agents and scripts: the app's own executable with a command as its first argument
/// (`Entry`). It reads a project from the app when a window has it open, so what is on screen counts, and from the
/// file otherwise.
@MainActor
enum CLI {
    typealias Failure = CLIParser.Failure
    typealias Option = CLIParser.Option
    typealias Invocation = CLIParser.Invocation

    static let exitCodes = CLIParser.exitCodes

    struct Command {
        let spec: CLIParser.CommandSpec
        let run: @MainActor (Invocation) throws -> Void

        var name: String { spec.name }
        var arguments: [String] { spec.arguments }
        var options: [Option] { spec.options }
        var summary: String { spec.summary }
        var usage: String { spec.usage }

        init(
            name: String, arguments: [String], options: [Option], summary: String,
            run: @escaping @MainActor (Invocation) throws -> Void
        ) {
            self.spec = CLIParser.CommandSpec(name: name, arguments: arguments, options: options, summary: summary)
            self.run = run
        }
    }

    static let json = Option(name: "--json", value: nil, summary: "Print JSON for a program to read.")

    static let commands: [Command] = [
        Command(name: "help", arguments: [], options: [json], summary: "Lists the commands; with --json, also their options and the exit codes.", run: help),
        Command(name: "guide", arguments: [], options: [], summary: "Explains the app: what the user sees, where, and how the commands fit in. Read it first.", run: guide),
        Command(
            name: "version", arguments: [],
            options: [
                Option(name: "--check", value: nil, summary: "Also ask GitHub whether a newer version is out, as the app does when the user opens it."),
                json,
            ],
            summary: "The app's version and where it is.", run: version),
        Command(
            name: "models", arguments: [], options: [json],
            summary: "Which speech models are on this Mac, and which the app downloads the first time it needs them.", run: models),
        Command(
            name: "settings", arguments: [], options: [json],
            summary: "The app's settings: the cleanup and the smoothing of German transcripts, and how far the player goes back when it resumes.",
            run: showSettings),
        Command(
            name: "settings set", arguments: ["setting", "value"], options: [json],
            summary: "Changes a setting: cleanup on|off, smooth on|off, rewind 0|1|2|3|5 (seconds).", run: changeSetting),
        Command(name: "status", arguments: [], options: [json], summary: "Whether the app runs, and what each of its windows shows the user right now.", run: status),
        Command(name: "project show", arguments: ["project"], options: [json], summary: "A project's interviews: their state, length, speakers, marks to check, how much has played and dictionary.", run: showProject),
        Command(
            name: "transcript show", arguments: ["project", "interview"],
            options: [
                Option(name: "--words", value: nil, summary: "Also each word's address (w24), for changing single words."),
                json,
            ],
            summary: "An interview's transcript as it reads in the app, paragraph by paragraph, each with its address and its laughter's.",
            run: showTranscript),
        Command(
            name: "review list", arguments: ["project", "interview"],
            options: [
                Option(
                    name: "--kind", value: "suggestions|names|corrections|smoothing",
                    summary: "Only marks of this kind; smoothing lists every change the smoothing recorded, also those held back or taken back, which the other kinds leave out."),
                json,
            ],
            summary: "The marks the Review panel lists for an interview, each with its address.", run: listReview),
        Command(
            name: "search", arguments: ["project", "text"], options: [json],
            summary: "Finds text in a project's transcripts as they read, ignoring case, as the search in the sidebar does; each place "
                + "with its address, for `project open --at`.",
            run: search),
        Command(
            name: "export", arguments: ["project", "interview", "file"],
            options: [
                Option(name: "--format", value: "word|text|subtitles", summary: "Word (.docx, the default), plain text or subtitles (.srt)."),
                Option(name: "--rules", value: "none|dresing-pehl|kuckartz", summary: "Transcription rules for the layout: each turn one paragraph, opened by I: for the interviewer and B: for who is interviewed (P: in English), B1:, B2: for several; Dresing & Pehl's turns numbered, Kuckartz & Rädiker's with the time at their end. None, the default, keeps the speakers' names. Not for subtitles."),
                Option(name: "--timestamps", value: "paragraph|turn|none", summary: "Which paragraphs get their time; each, by default. With --rules kuckartz, none leaves out the time at each turn's end. Not for subtitles, which have their own times, or Dresing & Pehl's rules, which have none."),
                Option(name: "--no-numbers", value: nil, summary: "With --rules dresing-pehl, leaves out the turns' numbers."),
                Option(name: "--replace", value: nil, summary: "Replace the file if it exists."),
                json,
            ],
            summary: "Exports an interview's transcript as the app's Export does; a file of - writes text or subtitles to standard output.",
            run: export),
        Command(
            name: "project create", arguments: ["project"], options: [json],
            summary: "Creates an empty project, a file ending in .rigo.", run: createProject),
        Command(
            name: "project open", arguments: ["project"],
            options: [
                Option(name: "--interview", value: "interview", summary: "Show the user this interview: the window comes to the front."),
                Option(name: "--at", value: "place", summary: "And in its transcript this paragraph (p40-59), these words (w24-26) or this mark (s24)."),
                json,
            ],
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
        Command(
            name: "smooth", arguments: ["project", "interview"],
            options: [Option(name: "--wait", value: nil, summary: "Wait until the smoothing ends, as `rigo wait` does."), timeout, json],
            summary: "Smooths a German transcript for reading with the language model on this Mac, as Smooth above the transcript does: "
                + "about 20 minutes per hour of recording, and a 5.2 GB download the first time. Corrected paragraphs stay as they are.",
            run: smooth),
        Command(
            name: "edit", arguments: ["project", "interview", "place", "text"], options: [fixLater, dryRun, json],
            summary: "Writes a paragraph (p40-59) or words (w24, w24-26) anew, as the user would type them; laughter stays where it is.",
            run: edit),
        Command(
            name: "review accept", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Puts in what a suggestion (s) proposes, or a smoothing change (r) held back or taken back.",
            run: { try act(on: $0, .accept) }),
        Command(
            name: "review dismiss", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Dismisses a suggestion (s).",
            run: { try act(on: $0, .dismiss) }),
        Command(
            name: "review revert", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Puts back the recognized words of a correction (c), or the text before a smoothing change (r).",
            run: { try act(on: $0, .revert) }),
        Command(
            name: "review revert-all", arguments: ["project", "interview"],
            options: [
                Option(name: "--smoothing", value: nil, summary: "Take back every smoothing change instead, and leave the corrections."),
                dryRun, json,
            ],
            summary: "Puts back the recognized text of every corrected paragraph, as Revert All in Review does.", run: revertAll),
        Command(
            name: "speaker set", arguments: ["project", "interview", "speaker"],
            options: [
                Option(name: "--name", value: "name", summary: "The speaker's name; empty for their role or Speaker 1, 2 and so on."),
                Option(name: "--color", value: colorNames.joined(separator: "|"), summary: "The speaker's colour."),
                Option(
                    name: "--interviewer", value: "yes|no",
                    summary: "yes: the speaker interviews, and the others with a share of the words take part; no, for the interviewer: nobody has a role."),
                dryRun, json,
            ],
            summary: "Names a speaker (by number or name), gives them another colour, or makes them the interviewer.", run: setSpeaker),
        Command(
            name: "speaker assign", arguments: ["project", "interview", "place", "speaker"], options: [dryRun, json],
            summary: "Gives a paragraph (p40-59) or words (w24-30) to another speaker, by number or name, or to a new one (new).",
            run: assignSpeaker),
        Command(
            name: "laugh add", arguments: ["project", "interview", "word"], options: [who, dryRun, json],
            summary: "Adds laughter after a word (w24), by the paragraph's speaker unless --who says otherwise.", run: addLaugh),
        Command(
            name: "laugh set", arguments: ["project", "interview", "laugh"], options: [who, dryRun, json],
            summary: "Says who laughed (l83.4, as `rigo transcript show` lists laughs).", run: setLaugh),
        Command(
            name: "laugh remove", arguments: ["project", "interview", "laugh"], options: [dryRun, json],
            summary: "Removes laughter.", run: removeLaugh),
        Command(
            name: "dictionary add", arguments: ["project", "interview", "term..."], options: [dryRun, json],
            summary: "Adds names or terms to an interview's dictionary; the app then looks for them in the recording.",
            run: { try changeDictionary($0, adding: true) }),
        Command(
            name: "dictionary remove", arguments: ["project", "interview", "term..."], options: [dryRun, json],
            summary: "Removes terms from an interview's dictionary, with their open suggestions.",
            run: { try changeDictionary($0, adding: false) }),
        Command(
            name: "interview rename", arguments: ["project", "interview", "name"], options: [dryRun, json],
            summary: "Renames an interview.", run: renameInterview),
        Command(
            name: "interview remove", arguments: ["project", "interview"],
            options: [
                Option(name: "--force", value: nil, summary: "Also an interview with a transcript, a copy of which goes to the Trash, or a dictionary."),
                json,
            ],
            summary: "Removes an interview, as the sidebar's Remove does; one being transcribed or waiting stops.", run: removeInterview),
        Command(
            name: "clip", arguments: ["project", "interview", "place", "file"],
            options: [
                Option(name: "--context", value: "seconds", summary: "Recording before and after the place; half a second by default."),
                Option(name: "--replace", value: nil, summary: "Replace the file if it exists."),
                json,
            ],
            summary: "Writes the recording of a paragraph (p40-59), words (w24-26) or a mark (s24) to an audio file (.m4a or .wav).",
            run: clip),
        Command(
            name: "history", arguments: ["project", "interview"], options: [json],
            summary: "An interview's changes since its project opened in the app, the newest first, and who made each.",
            run: history),
        Command(
            name: "undo", arguments: ["project", "interview"], options: [json],
            summary: "Takes back an interview's newest change, as Edit > Undo does, if an agent made it.", run: undo),
    ]

    static let wait = Option(name: "--wait", value: nil, summary: "Wait until the transcriptions end, as `rigo wait` does.")
    static let dryRun = Option(name: "--dry-run", value: nil, summary: "Say what the change would do, without making it.")
    static let fixLater = Option(
        name: "--fix-later", value: nil,
        summary: "Also correct the same word further on where a word was corrected, as the window does when the caret leaves a paragraph; a step of its own in the history.")
    static let who = Option(
        name: "--who", value: "unknown|all|speakers",
        summary: "Who laughed: unknown, all, or speakers by number or name, separated by commas.")
    /// The speakers' colours, as `Palette.speakers` has them.
    static let colorNames = CLIParser.colorNames
    static let timeout = Option(
        name: "--timeout", value: "seconds", summary: "Stop waiting after this long, with exit code 5; the transcriptions go on.")

    // MARK: Running

    /// Runs a command line and returns the exit code.
    static func run(_ arguments: [String]) -> Int32 {
        do {
            guard let command = CLIParser.match(arguments, in: commands, name: \.name) else {
                if arguments.first == "--help" || arguments.first == "-h" {
                    try help(Invocation())
                    return 0
                }
                throw Failure.usage("Unknown command “\(arguments.prefix(2).joined(separator: " "))”. Run `rigo help` for the commands.")
            }
            let invocation = try CLIParser.parse(Array(arguments.dropFirst(command.name.split(separator: " ").count)), for: command.spec)
            try command.run(invocation)
            return 0
        } catch let failure as Failure {
            FileHandle.standardError.write(Data("rigo: \(failure.message)\n".utf8))
            return failure.code
        } catch {
            FileHandle.standardError.write(Data("rigo: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    static func warn(_ message: String) {
        FileHandle.standardError.write(Data("rigo: \(message)\n".utf8))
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
                    + "running, ask the user to open Rigo.")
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
        guard ["rigo", "transcribe", "transcript"].contains(url.pathExtension) else {
            throw Failure.usage(
                "A project is a file ending in .rigo, or in .transcribe from before the app was called Rigo, or in .transcript for a transcript from an earlier version.")
        }
        var source = "file"
        switch ask(Agent.Request(kind: .snapshot, path: url.canonicalPath)) {
        case .reply(let reply):
            if let snapshot = reply.snapshot {
                var project = Project(interviews: snapshot.interviews)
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

    /// A project's files that `Project(file:isTranscript:)` reads, and no others: its index and the transcripts the index
    /// names. By plain file calls: `FileWrapper(url:)` asks Launch Services, which agents' sandboxes block.
    static func read(_ url: URL) throws -> FileWrapper {
        let file: FileWrapper
        if url.pathExtension == "transcript" {
            file = FileWrapper(regularFileWithContents: try Data(contentsOf: url))
        } else {
            let index = try Data(contentsOf: url.appending(path: "Project.json"))
            let transcriptsURL = url.appending(path: "Transcripts")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: transcriptsURL.path(percentEncoded: false), isDirectory: &isDirectory),
                !isDirectory.boolValue
            {
                throw CocoaError(.fileReadCorruptFile)
            }
            var transcripts: [String: FileWrapper] = [:]
            for interview in try JSONDecoder().decode(Project.Index.self, from: index).interviews where interview.queued == nil {
                let name = "\(interview.id.uuidString).transcript"
                transcripts[name] = FileWrapper(regularFileWithContents: try Data(contentsOf: url.appending(path: "Transcripts/\(name)")))
            }
            file = FileWrapper(directoryWithFileWrappers: [
                "Project.json": FileWrapper(regularFileWithContents: index),
                "Transcripts": FileWrapper(directoryWithFileWrappers: transcripts),
            ])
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
                    ? "\(reason) macOS may be asking the user whether Rigo may read a folder; `rigo status` cannot see "
                        + "that. The app may still do it once they answer: check with `rigo project show` before running it again."
                    : reason)
        case .failed(let reason): throw Failure(code: 1, message: reason)
        }
    }

    static func launch(with url: URL) throws {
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
                        + "the user to open Rigo, or run this command outside the sandbox.")
            }
            RunLoop.current.run(until: .now + 0.1)
        }
        throw Failure(code: 4, message: "The app did not start within a minute. macOS may be asking the user about it first.")
    }

    /// An interview by its id, the start of its id, or its title.
    static func interview(_ name: String, in project: Project) throws -> Interview {
        try CLIParser.interview(name, in: project)
    }

    static func transcript(of interview: Interview, in project: Project) throws -> Transcript {
        try CLIParser.transcript(of: interview, in: project)
    }

    // MARK: Commands

    static func help(_ invocation: Invocation) throws {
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
                        name: $0.name, usage: "rigo \($0.usage)", summary: $0.summary, arguments: $0.arguments,
                        options: $0.options.map { .init(name: $0.name, summary: $0.summary, value: $0.value) })
                },
                exitCodes: exitCodes.map { .init(code: $0.code, meaning: $0.meaning) }))
            return
        }
        print("""
            Rigo's command line, for agents. Run `rigo guide` first: it explains the app, what the user \
            sees in it, and how these commands fit in. Without `rigo` on the PATH, run the app's executable, \
            \(Bundle.main.executablePath ?? "Rigo.app/Contents/MacOS/Rigo").

            Commands:
            """)
        for command in commands {
            print("  rigo \(command.usage)\n      \(command.summary)")
        }
        print("\nExit codes:")
        for (code, meaning) in exitCodes { print("  \(code)  \(meaning)") }
    }

    static func guide(_ invocation: Invocation) throws {
        guard let url = Bundle.main.url(forResource: "Guide", withExtension: "md"), let text = try? String(contentsOf: url, encoding: .utf8)
        else { throw Failure(code: 1, message: "The guide is missing from the app.") }
        print(text, terminator: "")
    }

    static func version(_ invocation: Invocation) throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?", build = info["CFBundleVersion"] as? String ?? "?"
        // "newer", "latest", or "none" while GitHub has no release; nil without --check.
        var update: String?
        var latest: Release?
        if invocation.flags.contains("--check") {
            final class Outcome: Sendable {
                let result = Mutex<Result<Release?, any Error>?>(nil)
            }
            let outcome = Outcome(), done = DispatchSemaphore(value: 0)
            // Off the main thread, which waits.
            Task.detached {
                let result: Result<Release?, any Error>
                do { result = .success(try await latestRelease()) } catch { result = .failure(error) }
                outcome.result.withLock { $0 = result }
                done.signal()
            }
            done.wait()
            switch outcome.result.withLock({ $0 })! {
            case .failure(let error):
                throw Failure(code: 1, message: "GitHub could not be asked for the latest version: \(error.localizedDescription)")
            case .success(let release):
                latest = release
                update = release.map { $0.version.compare(version, options: .numeric) == .orderedDescending ? "newer" : "latest" } ?? "none"
            }
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var version, build, app: String
                var `protocol` = Agent.protocolVersion
                var update, latest: String?
                var page: URL?
            }
            try printJSON(Output(
                version: version, build: build, app: Bundle.main.bundlePath, update: update, latest: latest?.version, page: latest?.page))
        } else {
            print("Rigo \(version) (\(build)), \(Bundle.main.bundlePath)")
            switch update {
            case "newer":
                print("Rigo \(latest!.version) is out: \(latest!.page). The app offers it to the user, who installs it with Update and Relaunch.")
            case "latest": print("This is the latest version.")
            case "none": print("GitHub has no release of Rigo yet, so none is newer.")
            default: break
            }
        }
    }

    static func models(_ invocation: Invocation) throws {
        struct Model: Encodable {
            var name: String
            var downloaded: Bool
            var size: String
            /// When the app downloads it.
            var needed: String
        }
        let models = [
            Model(
                name: "\(Pipeline.speechModelName), the speech model (with language detection)",
                downloaded: Pipeline.speechModelIsDownloaded,
                size: ProgressDetail.size(Pipeline.speechDownloadMegabytes - ProgressDetail.speakerMegabytes),
                needed: "with the first transcription"),
            Model(
                name: "the speaker model", downloaded: Pipeline.speakerModelIsDownloaded,
                size: ProgressDetail.size(ProgressDetail.speakerMegabytes), needed: "with the first transcription"),
            Model(
                name: "Parakeet, the speech model for languages Cohere Transcribe 2 does not know",
                downloaded: Pipeline.parakeetIsDownloaded, size: ProgressDetail.size(ProgressDetail.parakeetMegabytes),
                needed: "with the first transcription or dictionary check of a recording in one of those languages"),
            Model(
                name: "Parakeet's word-checking model", downloaded: Pipeline.judgeIsDownloaded,
                size: ProgressDetail.size(ProgressDetail.judgeMegabytes),
                needed: "with the first transcription or dictionary check of a recording in a language Cohere Transcribe 2 does not know"),
            Model(
                name: "the cleanup model", downloaded: Pipeline.cleanupIsDownloaded,
                size: ProgressDetail.size(ProgressDetail.cleanupMegabytes),
                needed: "with the first German transcription while the cleanup setting is on (it is \(Agent.setting("cleanup")))"),
            Model(
                name: "the smoothing model (Gemma 4)", downloaded: Pipeline.smoothingIsDownloaded,
                size: ProgressDetail.size(ProgressDetail.smoothingMegabytes),
                needed: "with the first German transcription while the smooth setting is on (it is \(Agent.setting("smooth"))), or the first `rigo smooth`"),
        ]
        let note = "Laughter is heard by macOS's sound classifier, which needs no download."
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var models: [Model]
                var note: String
            }
            try printJSON(Output(models: models, note: note))
        } else {
            for model in models {
                print("- \(model.name): " + (model.downloaded ? "downloaded" : "downloads \(model.needed), \(model.size)"))
            }
            print(note)
        }
    }

    static func showSettings(_ invocation: Invocation) throws {
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var settings: [String: String]
            }
            try printJSON(Output(settings: Dictionary(uniqueKeysWithValues: Agent.settings.map { ($0.name, Agent.setting($0.name)) })))
        } else {
            print("cleanup: \(Agent.setting("cleanup"))  Remove fillers and repetitions (Settings), German only: fillers, repeated words and "
                + "restarted sentences left out, capitals and sentence ends fixed where words went, nothing reworded; the original words stay. 580 MB to "
                + "download once; for recordings transcribed from then on.")
            print("smooth: \(Agent.setting("smooth"))  Smooth the wording with a language model (Settings), German only, with Gemma 4 "
                + "on this Mac: misrecognized words, punctuation and capitals fixed, fillers left out even with the cleanup off, and spoken "
                + "sentences smoothed; it changes what was said about 3 to 5 times per 1,000 words, so each change is recorded and can be "
                + "taken back. 5.2 GB to download once, about 20 minutes per hour of "
                + "recording; for recordings transcribed from then on (`rigo smooth` for one already transcribed).")
            print("rewind: \(Agent.setting("rewind"))  Seconds the player goes back when it resumes (Rewind on Resume, in the player's speed menu).")
        }
    }

    static func changeSetting(_ invocation: Invocation) throws {
        let name = invocation.arguments[0], value = invocation.arguments[1]
        guard let setting = Agent.settings.first(where: { $0.name == name }) else {
            throw Failure.usage("There is no setting “\(name)”; there are " + Agent.settings.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en"))) + ".")
        }
        guard setting.values.contains(value) else {
            throw Failure.usage("\(name) is " + setting.values.joined(separator: ", ") + ", not “\(value)”.")
        }
        // The running app stores it, so its Settings window and its next transcription have it; otherwise its defaults
        // here are the app's.
        switch ask(Agent.Request(kind: .setting, setting: name, value: value)) {
        case .reply: break
        case .absent:
            Agent.store(name, value)
            UserDefaults.standard.synchronize()
        case .unreachable(let reason): throw Failure(code: 4, message: reason)
        case .failed(let reason): throw Failure(code: 1, message: reason)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var setting, value: String
            }
            try printJSON(Output(setting: name, value: value))
        } else {
            print("\(name) is \(value) now." + (name != "rewind" ? " A transcription under way goes on as it started." : ""))
        }
    }

    static func status(_ invocation: Invocation) throws {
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
                print("Rigo is not running.")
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
            print("Rigo \(status.version) is running, \(status.active ? "in front" : "in the background"): \(status.app)")
            if let dialog = status.dialog { print("A dialog waits for the user: \(dialog.joined(separator: " "))") }
            if status.startWindow { print("The start window is open.") }
            if status.projects.isEmpty { print("No project is open.") }
            for project in status.projects {
                var window = "Project “\(project.name)”, \(project.path ?? "never saved")"
                if project.edited == true { window += ", unsaved changes" }
                if project.front == true { window += ", the front window" }
                if project.minimized == true { window += ", minimized" }
                if project.closed == true { window += ", its window closed by the user while it transcribes" }
                print(window)
                switch project.shows {
                case "transcript": print("  shows the transcript of “\(project.interview?.title ?? "")”")
                case "progress": print("  shows the progress of “\(project.interview?.title ?? "")”")
                default: print("  shows the project overview")
                }
                if let panel = project.panel { print("  the \(panel == "review" ? "Review" : "Dictionary") panel is open on the right") }
                if let sheet = project.sheet { print("  a sheet waits for the user: \(sheet.joined(separator: " "))") }
                for interview in project.interviews {
                    print("  - \(interview.title) (\(interview.id)): \(interview.state), \(sidebar(interview))")
                }
            }
        }
    }

    static func showProject(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        struct Interview: Encodable {
            var id, title, state, recording: String
            var duration: TimeInterval
            var speakers: [String]?
            var toCheck: Int?
            /// Seconds of the recording that have played in the app, and whether all its speech has.
            var played: TimeInterval?
            var playedToEnd: Bool?
            var dictionary: [String]
            var added: Date
        }
        let interviews = project.interviews.map { interview in
            let transcript = project.transcripts[interview.id]
            let listening = transcript.map(interview.listening)
            return Interview(
                id: interview.id.uuidString, title: interview.title, state: transcript == nil ? "waiting" : "transcribed",
                recording: transcript?.recording ?? interview.queued?.name ?? "",
                duration: transcript?.duration ?? interview.queued?.duration ?? 0,
                speakers: transcript.map { t in (0..<t.speakerCount).map(t.speakerName) },
                toCheck: transcript?.review.filter(\.mark.needsCheck).count, played: listening?.played,
                playedToEnd: listening?.toEnd, dictionary: interview.dictionary, added: interview.added)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, path, name: String
                var edited: Bool?
                var interviews: [Interview]
            }
            try printJSON(Output(
                source: loaded.source, path: loaded.url.canonicalPath, name: loaded.url.deletingPathExtension().lastPathComponent,
                edited: loaded.edited, interviews: interviews))
            return
        }
        print(
            "\(loaded.url.deletingPathExtension().lastPathComponent): \(interviews.count) interview\(interviews.count == 1 ? "" : "s")"
                + (loaded.edited == true ? ", unsaved changes in the app" : ""))
        for interview in interviews {
            var line = "- \(interview.title) (\(interview.id)): \(interview.state), \(Style.clock(interview.duration, duration: interview.duration))"
            if let speakers = interview.speakers { line += ", \(speakers.joined(separator: " and "))" }
            if let toCheck = interview.toCheck { line += ", \(toCheck) to check" }
            if interview.playedToEnd == true {
                line += ", played to the end"
            } else if let played = interview.played, played >= 1 {
                line += ", " + Style.clock(played, duration: interview.duration) + " played"
            }
            if !interview.dictionary.isEmpty { line += "; dictionary: \(interview.dictionary.joined(separator: ", "))" }
            print(line)
        }
    }

    static func search(_ invocation: Invocation) throws {
        let query = invocation.arguments[1]
        guard query.count >= Transcript.shortestSearch else {
            throw Failure.usage("Search for at least \(Transcript.shortestSearch) characters.")
        }
        let loaded = try load(invocation.arguments[0])
        struct Place: Encodable {
            var address, speaker, before, text, after: String
            var time: TimeInterval
        }
        struct Interview: Encodable {
            var id, title: String
            var found: [Place]
        }
        var interviews: [Interview] = []
        var durations: [TimeInterval] = []
        for interview in loaded.project.interviews {
            guard let transcript = loaded.project.transcripts[interview.id] else { continue }
            let found = transcript.find(query, in: interview.id)
            guard !found.isEmpty else { continue }
            interviews.append(Interview(
                id: interview.id.uuidString, title: interview.title,
                found: found.map {
                    Place(
                        address: $0.address, speaker: $0.speaker, before: $0.before, text: String($0.text[$0.range]), after: $0.after,
                        time: $0.time)
                }))
            durations.append(transcript.duration)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, query: String
                var interviews: [Interview]
            }
            try printJSON(Output(source: loaded.source, query: query, interviews: interviews))
            return
        }
        let count = interviews.map(\.found.count).reduce(0, +)
        print("“\(query)”: \(count) found in \(interviews.count) of \(loaded.project.interviews.count) interviews")
        for (interview, duration) in zip(interviews, durations) {
            print("\n\(interview.title) (\(interview.id))")
            for place in interview.found {
                print("\(place.address)  \(Style.clock(place.time, duration: duration))  \(place.speaker)")
                print("    \(place.before)[\(place.text)]\(place.after)")
            }
        }
    }

    static func showTranscript(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Word: Encodable {
            /// The recognized words it stands for; nil for a word added between them, which has none.
            var address: String?
            var text: String
        }
        struct Laugh: Encodable {
            var address, tag: String
            var start, end: TimeInterval
            /// Who laughed; empty while nobody has said.
            var speakers: [String]
        }
        struct Paragraph: Encodable {
            var address, speaker, text: String
            var start, end: TimeInterval
            var laughs: [Laugh]
            var words: [Word]?
        }
        let showsWords = invocation.flags.contains("--words")
        let paragraphs = transcript.paragraphs
        let tokens = paragraphs.map(transcript.tokens(of:))
        let laughs = transcript.laughs(in: paragraphs) { tokens[$0] }
        let laughAddresses = transcript.laughAddresses()
        // Each laugh's place in `laughs` takes its address, also where two are the same.
        var unaddressed = Array(transcript.laughs?.indices ?? 0..<0)
        let laughAddress = { (laugh: Transcript.Laugh) in
            laughAddresses[unaddressed.remove(at: unaddressed.firstIndex { transcript.laughs![$0] == laugh }!)]
        }
        let language = transcript.tagLanguage
        let out = paragraphs.enumerated().map { p, paragraph in
            let tag = { transcript.tag(of: $0, speaker: paragraph.speaker, language: language, name: transcript.speakerName) }
            let text = transcript.reading(of: paragraph, laughs: laughs[p], tag: tag).map(\.text).joined()
                .trimmingCharacters(in: .whitespaces)
            return Paragraph(
                address: Transcript.address(of: paragraph), speaker: transcript.speakerName(paragraph.speaker), text: text,
                start: tokens[p].first?.word.start ?? transcript.words[paragraph.words.lowerBound].start,
                end: tokens[p].last?.word.end ?? transcript.words[paragraph.words.upperBound - 1].end,
                laughs: laughs[p].map { laugh, _ in
                    Laugh(
                        address: laughAddress(laugh), tag: tag(laugh), start: laugh.start, end: laugh.end,
                        speakers: laugh.speakers.map(transcript.speakerName))
                },
                words: showsWords
                    ? tokens[p].map { token in
                        let words = token.recognized
                        return Word(
                            address: words.isEmpty ? nil : words.count == 1 ? "w\(words.lowerBound)" : "w\(words.lowerBound)-\(words.upperBound - 1)",
                            text: token.word.text)
                    } : nil)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, id, title, recording: String
                var duration: TimeInterval
                var speakers: [String]
                /// Each speaker's role, by number: interviewer, participant or none.
                var roles: [String?]
                var paragraphs: [Paragraph]
            }
            try printJSON(Output(
                source: loaded.source, id: interview.id.uuidString, title: interview.title, recording: transcript.recording,
                duration: transcript.duration, speakers: (0..<transcript.speakerCount).map(transcript.speakerName),
                roles: (0..<transcript.speakerCount).map { $0 < transcript.roles.count ? transcript.roles[$0]?.rawValue : nil },
                paragraphs: out))
            return
        }
        print("\(interview.title), \(Style.clock(transcript.duration, duration: transcript.duration))")
        let roles = transcript.roles.indices.compactMap { s in
            transcript.roles[s].map { "\(s + 1) \(transcript.speakerName(s)) (\($0.rawValue))" }
        }
        if !roles.isEmpty { print("Roles: " + roles.joined(separator: ", ")) }
        print()
        for paragraph in out {
            print("\(paragraph.address)  \(paragraph.speaker)  \(Style.clock(paragraph.start, duration: transcript.duration))\n\(paragraph.text)")
            if let words = paragraph.words {
                print(words.map { word in word.address.map { "\(word.text)/\($0)" } ?? word.text }.joined(separator: " "))
            }
            if !paragraph.laughs.isEmpty {
                print("Laughter: " + paragraph.laughs.map { "\($0.address) \($0.tag)" }.joined(separator: ", "))
            }
            print()
        }
    }

    static func listReview(_ invocation: Invocation) throws {
        let filter: ReviewFilter
        switch invocation.values["--kind"] {
        case nil: filter = .everything
        case "suggestions": filter = .suggestions
        case "names": filter = .names
        case "corrections": filter = .corrections
        case "smoothing": return try listSmoothing(invocation)
        case let other?: throw Failure.usage("--kind is suggestions, names, corrections or smoothing, not “\(other)”.")
        }
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Item: Encodable {
            var address, kind, paragraph, text, before, after: String
            var time: TimeInterval
            /// Whether the Review panel counts it as still to check; corrections are done.
            var toCheck: Bool
            /// What a suggestion proposes instead.
            var proposal: String?
            /// The dictionary term of a suggestion, or of the suggestion a correction came from.
            var term: String?
            /// For a suggestion: "dictionary", or "name" for a name that recurs in the interview.
            var origin: String?
            /// For a correction: the recognized words it replaced, empty for added words.
            var original: String?
        }
        let paragraphs = transcript.paragraphs
        var tokens: [Int: [Transcript.Token]] = [:]
        let items = transcript.review.filter { filter.shows($0.mark, in: transcript) }.map { item in
            let paragraph = paragraphs[item.paragraph]
            let paragraphTokens = tokens[item.paragraph] ?? transcript.tokens(of: paragraph)
            tokens[item.paragraph] = paragraphTokens
            var out = Item(
                address: transcript.address(of: item.mark, in: paragraph, tokens: paragraphTokens), kind: "",
                paragraph: Transcript.address(of: paragraph), text: item.text, before: item.before, after: item.after, time: item.time,
                toCheck: item.mark.needsCheck)
            switch item.mark.kind {
            case .suggestion(let m):
                let match = transcript.matches[m]
                out.kind = "suggestion"
                out.proposal = match.text
                out.term = match.term
                out.origin = match.source.rawValue
            case .correction(let original, let term):
                out.kind = "correction"
                out.original = original
                out.term = term
            case .smoothed(let c):
                out.kind = "smoothing"
                out.original = transcript.smoothing(c).before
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
            case "correction": line += item.original?.isEmpty == false ? " of “\(item.original!)”" : " (added words)"
            default: break
            }
            print("\(line)\n    …\(item.before) [\(item.text)] \(item.after)…")
        }
    }

    /// Every change the smoothing recorded, in the order of the words: applied, held back by its guard (with the
    /// reason), or taken back.
    static func listSmoothing(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Item: Encodable {
            var address, state, kind, before, after: String
            /// Why the guard held it back: a content word from the paragraph before (ctx), a negation (neg), number
            /// (num) or degree word (deg) that changes, a new content word (new), or words marked to check (marked).
            var reason: String?
            var time: TimeInterval
        }
        let items = (transcript.smoothing?.changes ?? []).enumerated().map { c, change in
            let (before, kind) = transcript.smoothing(c)
            return Item(
                address: "r" + (change.words.count == 1 ? "\(change.words.lowerBound)" : "\(change.words.lowerBound)-\(change.words.upperBound - 1)"),
                state: change.state.rawValue, kind: "\(kind)", before: before, after: change.text, reason: change.reason,
                time: transcript.words[change.words.lowerBound].start)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source, id, title: String
                var model: String?
                var changes: [Item]
            }
            try printJSON(Output(
                source: loaded.source, id: interview.id.uuidString, title: interview.title, model: transcript.smoothing?.model,
                changes: items))
            return
        }
        guard transcript.smoothing != nil else {
            print("\(interview.title) is not smoothed; `rigo smooth` smooths it.")
            return
        }
        let applied = items.count { $0.state == "applied" }
        print("\(interview.title): \(items.count) smoothing changes, \(applied) applied\n")
        for item in items {
            print("\(item.address)  \(Style.clock(item.time, duration: transcript.duration))  \(item.state) \(item.kind)"
                + (item.reason.map { " (\($0))" } ?? "") + "\n    “\(item.before)” → “\(item.after)”")
        }
    }

}
