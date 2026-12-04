import AVFoundation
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

        init(code: Int32, message: String) {
            self.code = code
            self.message = message
        }

        init(_ place: Transcript.PlaceError) {
            self.init(code: place.kind == .usage ? 2 : 3, message: place.message)
        }
    }

    static let exitCodes: [(code: Int32, meaning: String)] = [
        (0, "Done."),
        (1, "Failed; the message says why."),
        (2, "Used wrongly: an unknown command, option or value, or a name that fits more than one interview or speaker."),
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
            summary: "The app's settings: Cohere Transcribe for unclear passages, the cleanup and the smoothing of German transcripts, and how far the player goes back when it resumes.",
            run: showSettings),
        Command(
            name: "settings set", arguments: ["setting", "value"], options: [json],
            summary: "Changes a setting: cohere on|off, cleanup on|off, smooth on|off, rewind 0|1|2|3|5 (seconds).", run: changeSetting),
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
                    name: "--kind", value: "uncertain|heard|suggestions|names|corrections|smoothing",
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
            name: "export coding", arguments: ["project", "file"],
            options: [
                Option(
                    name: "--part", value: "passages|codebook|table",
                    summary: "The passages under each code, with where each is (“B3, para. 42”, as the transcript's Word export numbers its paragraphs) and its note, the default; the codebook, with each code's definition and example; or the table, with each interview's facts, case summary, and passages and summary under each main code."),
                Option(name: "--replace", value: nil, summary: "Replace the file if it exists."),
                json,
            ],
            summary: "Exports the project's coding as a Word file, as the app's Export does in Codes and Table.",
            run: exportCoding),
        Command(
            name: "project create", arguments: ["project"], options: [json],
            summary: "Creates an empty project, a file ending in .rigo.", run: createProject),
        Command(
            name: "project open", arguments: ["project"],
            options: [
                Option(name: "--interview", value: "interview", summary: "Show the user this interview: the window comes to the front."),
                Option(name: "--at", value: "place", summary: "And in its transcript this paragraph (p40-59), these words (w24-26) or this mark (u24)."),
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
            name: "review confirm", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Says uncertain words (u) are right, as Looks Right does.", run: { try act(on: $0, .confirm) }),
        Command(
            name: "review accept", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Puts in what a suggestion (s) or the second opinion (h) proposes, or a smoothing change (r) held back or taken back.",
            run: { try act(on: $0, .accept) }),
        Command(
            name: "review dismiss", arguments: ["project", "interview", "mark"], options: [dryRun, json],
            summary: "Dismisses a suggestion (s), or keeps the words the second opinion heard differently (h).",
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
                Option(name: "--force", value: nil, summary: "Also an interview with a transcript, a copy of which goes to the Trash."),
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
            summary: "Writes the recording of a paragraph (p40-59), words (w24-26) or a mark (u24) to an audio file (.m4a or .wav).",
            run: clip),
        Command(
            name: "code list", arguments: ["project"], options: [json],
            summary: "The project's codes as Codes shows them, each with its subcodes under it, its number of passages, its definition and its example.",
            run: listCodes),
        Command(
            name: "code add", arguments: ["project", "name"],
            options: [
                Option(name: "--parent", value: "code", summary: "Make it a subcode of this code."),
                Option(name: "--definition", value: "text", summary: "What the code means."),
                dryRun, json,
            ],
            summary: "Adds a code, last among the main codes or among the subcodes of --parent.", run: addCode),
        Command(name: "code rename", arguments: ["project", "code", "name"], options: [dryRun, json], summary: "Renames a code.", run: renameCode),
        Command(
            name: "code define", arguments: ["project", "code", "definition"], options: [dryRun, json],
            summary: "Writes what a code means, its definition; empty removes it.", run: defineCode),
        Command(
            name: "code move", arguments: ["project", "code"],
            options: [
                Option(name: "--parent", value: "code|none", summary: "Make it a subcode of this code, or a main code (none); without it, it stays under its parent."),
                Option(name: "--before", value: "code", summary: "Put it before this code; without it, last."),
                dryRun, json,
            ],
            summary: "Moves a code under another code, among the main codes, or to another place among its siblings.", run: moveCode),
        Command(
            name: "code delete", arguments: ["project", "code"], options: [dryRun, json],
            summary: "Deletes a code with its subcodes: every passage loses them, a passage left without codes and note goes, and so do their summaries.",
            run: deleteCode),
        Command(
            name: "code example", arguments: ["project", "code", "interview", "place"], options: [dryRun, json],
            summary: "Makes the passage at a place (w24-80, or p40-59 for a passage on a whole paragraph), which has the code or one of its subcodes, the code's example.",
            run: setExample),
        Command(
            name: "code example remove", arguments: ["project", "code"], options: [dryRun, json], summary: "Removes a code's example.",
            run: removeExample),
        Command(
            name: "passage list", arguments: ["project"],
            options: [
                Option(name: "--interview", value: "interview", summary: "Only this interview's passages."),
                Option(name: "--code", value: "code", summary: "Only the passages with this code or one of its subcodes."),
                json,
            ],
            summary: "The passages by interview, each with its place, paragraph, time, codes, note and its text as it reads.", run: listPassages),
        Command(
            name: "passage code", arguments: ["project", "interview", "place", "code..."],
            options: [Option(name: "--note", value: "text", summary: "Also write the passage's note."), dryRun, json],
            summary: "Codes a paragraph (p40-59) or words (w24-80) with one or more codes, as Code Selection… does: the passage on exactly those words gets them, or a new one.",
            run: codePassage),
        Command(
            name: "passage uncode", arguments: ["project", "interview", "place", "code..."], options: [dryRun, json],
            summary: "Takes codes off the passage at a place; a passage left without codes and note goes.", run: uncodePassage),
        Command(
            name: "passage note", arguments: ["project", "interview", "place", "text"], options: [dryRun, json],
            summary: "Writes the note of the passage at a place, as Note… does, or a note in the margin where there is none; empty text removes it.",
            run: notePassage),
        Command(
            name: "passage remove", arguments: ["project", "interview", "place"], options: [dryRun, json],
            summary: "Removes the passage at a place, with its codes and note.", run: removePassage),
        Command(
            name: "fact add", arguments: ["project", "name"], options: [dryRun, json],
            summary: "Adds a fact that each interview has a value of, such as Group or Age: a column of the table.", run: addFact),
        Command(name: "fact rename", arguments: ["project", "fact", "name"], options: [dryRun, json], summary: "Renames a fact.", run: renameFact),
        Command(
            name: "fact delete", arguments: ["project", "fact"], options: [dryRun, json],
            summary: "Deletes a fact, with each interview's value of it.", run: deleteFact),
        Command(
            name: "fact set", arguments: ["project", "interview", "fact", "value"], options: [dryRun, json],
            summary: "Sets an interview's value of a fact; empty removes it.", run: setFact),
        Command(
            name: "summary set", arguments: ["project", "interview", "code", "text"], options: [dryRun, json],
            summary: "Writes the summary of an interview under a main code, a cell of the table; empty removes it.", run: setSummary),
        Command(
            name: "case-summary set", arguments: ["project", "interview", "text"], options: [dryRun, json],
            summary: "Writes an interview's case summary, about the whole interview; empty removes it.", run: setCaseSummary),
        Command(
            name: "table show", arguments: ["project"], options: [json],
            summary: "The table as Table shows it: each interview's facts and case summary, and under each main code its number of passages and its summary.",
            run: showTable),
        Command(
            name: "guide set", arguments: ["project", "file"], options: [dryRun, json],
            summary: "Sets the project's interview guide from a text file (- for standard input): a question a line, numbered (3.1) or not. An empty file removes it.",
            run: setGuide),
        Command(
            name: "guide show", arguments: ["project"],
            options: [Option(name: "--interview", value: "interview", summary: "Only where this interview asks them."), json],
            summary: "The interview guide's questions, and where each transcript asks each, as its Questions pop-up shows.", run: showGuide),
        Command(
            name: "history", arguments: ["project", "interview"], options: [json],
            summary: "An interview's changes since its project opened in the app, the newest first, and who made each.",
            run: history),
        Command(
            name: "undo", arguments: ["project", "interview"], options: [json],
            summary: "Takes back an interview's newest change, as Edit > Undo does, if an agent made it.", run: undo),
        Command(
            name: "project history", arguments: ["project"], options: [json],
            summary: "The changes of the project's codes, facts and guide since it opened in the app, the newest first, and who made each.",
            run: history),
        Command(
            name: "project undo", arguments: ["project"], options: [json],
            summary: "Takes back the newest change of the project's codes, facts and guide, as Edit > Undo does, if an agent made it.",
            run: undo),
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
    static let colorNames = ["terracotta", "moss", "plum", "teal", "rose", "olive"]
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
                throw Failure.usage("Unknown command “\(arguments.prefix(2).joined(separator: " "))”. Run `rigo help` for the commands.")
            }
            try command.run(parse(Array(arguments.dropFirst(command.name.split(separator: " ").count)), for: command))
            return 0
        } catch let failure as Failure {
            FileHandle.standardError.write(Data("rigo: \(failure.message)\n".utf8))
            return failure.code
        } catch {
            FileHandle.standardError.write(Data("rigo: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func parse(_ arguments: [String], for command: Command) throws -> Invocation {
        var invocation = Invocation(arguments: [], values: [:], flags: [])
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("--") else {
                invocation.arguments.append(argument)
                continue
            }
            guard let option = command.options.first(where: { $0.name == argument }) else {
                throw Failure.usage("`\(command.name)` has no option \(argument). Usage: rigo \(command.usage)")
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
            throw Failure.usage("Usage: rigo \(command.usage)")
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
                var project = Project(interviews: snapshot.interviews, codes: snapshot.codes, facts: snapshot.facts, guide: snapshot.guide)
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
    private static func read(_ url: URL) throws -> FileWrapper {
        let file: FileWrapper
        if url.pathExtension == "transcript" {
            file = FileWrapper(regularFileWithContents: try Data(contentsOf: url))
        } else {
            let index = try Data(contentsOf: url.appending(path: "Project.json"))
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
                        + "the user to open Rigo, or run this command outside the sandbox.")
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

    private static func guide(_ invocation: Invocation) throws {
        guard let url = Bundle.main.url(forResource: "Guide", withExtension: "md"), let text = try? String(contentsOf: url, encoding: .utf8)
        else { throw Failure(code: 1, message: "The guide is missing from the app.") }
        print(text, terminator: "")
    }

    private static func version(_ invocation: Invocation) throws {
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

    private static func models(_ invocation: Invocation) throws {
        struct Model: Encodable {
            var name: String
            var downloaded: Bool
            var size: String
            /// When the app downloads it.
            var needed: String
        }
        let models = [
            Model(
                name: "Parakeet, the speech model", downloaded: Pipeline.speechModelIsDownloaded, size: "630 MB",
                needed: "with the first transcription"),
            Model(
                name: "the speaker model", downloaded: Pipeline.speakerModelIsDownloaded, size: "200 MB",
                needed: "with the first transcription"),
            Model(
                name: "the word-checking model", downloaded: Pipeline.judgeIsDownloaded, size: "36 MB",
                needed: "with the first transcription, or the first dictionary check"),
            Model(
                name: "Cohere Transcribe", downloaded: Pipeline.cohereIsDownloaded, size: "2.4 GB",
                needed: "with the first transcription while the cohere setting is on (it is \(Agent.setting("cohere")))"),
            Model(
                name: "the cleanup model", downloaded: Pipeline.cleanupIsDownloaded, size: "580 MB",
                needed: "with the first German transcription while the cleanup setting is on (it is \(Agent.setting("cleanup")))"),
            Model(
                name: "the smoothing model (Gemma 4)", downloaded: Pipeline.smoothingIsDownloaded, size: "5.2 GB",
                needed: "with the first German transcription while the smooth setting is on (it is \(Agent.setting("smooth"))), or the first `rigo smooth`"),
        ]
        let note = "Apple's speech recognizer, the second opinion, is macOS's: it downloads it for each language the first time. "
            + "Laughter is heard by macOS's sound classifier, which needs no download."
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

    private static func showSettings(_ invocation: Invocation) throws {
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var settings: [String: String]
            }
            try printJSON(Output(settings: Dictionary(uniqueKeysWithValues: Agent.settings.map { ($0.name, Agent.setting($0.name)) })))
        } else {
            print("cohere: \(Agent.setting("cohere"))  Transcribe unclear passages again with a larger model (Settings), Cohere Transcribe, for fewer wrong "
                + "words where the audio is hard: 2.4 GB to download once, about 4 GB of memory while it runs; for recordings transcribed from then on.")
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

    private static func changeSetting(_ invocation: Invocation) throws {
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
                case "codes": print("  shows Codes")
                case "table": print("  shows Table")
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

    private static func search(_ invocation: Invocation) throws {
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

    private static func showTranscript(_ invocation: Invocation) throws {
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

    private static func listReview(_ invocation: Invocation) throws {
        let filter: ReviewFilter
        switch invocation.values["--kind"] {
        case nil: filter = .everything
        case "uncertain": filter = .uncertain
        case "heard": filter = .heard
        case "suggestions": filter = .suggestions
        case "names": filter = .names
        case "corrections": filter = .corrections
        case "smoothing": return try listSmoothing(invocation)
        case let other?: throw Failure.usage("--kind is uncertain, heard, suggestions, names, corrections or smoothing, not “\(other)”.")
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
                address: transcript.address(of: item.mark, in: paragraph, tokens: paragraphTokens), kind: "",
                paragraph: Transcript.address(of: paragraph), text: item.text, before: item.before, after: item.after, time: item.time,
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
            case "heard": line += " “\(item.proposal ?? "")” (second opinion)"
            case "correction": line += item.original?.isEmpty == false ? " of “\(item.original!)”" : " (added words)"
            default: break
            }
            print("\(line)\n    …\(item.before) [\(item.text)] \(item.after)…")
        }
    }

    /// Every change the smoothing recorded, in the order of the words: applied, held back by its guard (with the
    /// reason), or taken back.
    private static func listSmoothing(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        struct Item: Encodable {
            var address, state, kind, before, after: String
            /// Why the guard held it back: a content word from the paragraph before (ctx), a negation (neg), number
            /// (num) or degree word (deg) that changes, a new content word (new), or words marked to check (marked)
            /// or said to be right (confirmed).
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

    // MARK: Changing projects, in the app

    private static func file(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    private static func existingProject(_ path: String) throws -> URL {
        let url = file(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notFound("There is no project at \(path).") }
        return url
    }

    /// Changes go to projects only: the app cannot save them in a transcript from an earlier version.
    private static func refuseOldTranscript(_ url: URL) throws {
        guard url.pathExtension == "transcript" else { return }
        throw Failure(
            code: 1,
            message: "\(url.lastPathComponent) is a transcript from an earlier version, which the app cannot save changes in. "
                + "Ask the user to open it and save it as a project with File > Save As….")
    }

    private static func timeout(of invocation: Invocation) throws -> Double? {
        guard let given = invocation.values["--timeout"] else { return nil }
        guard let seconds = Double(given), seconds >= 0 else { throw Failure.usage("--timeout is a number of seconds, not “\(given)”.") }
        return seconds
    }

    private static func createProject(_ invocation: Invocation) throws {
        let url = file(invocation.arguments[0])
        guard url.pathExtension == "rigo" else { throw Failure.usage("A project's file name ends in .rigo.") }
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
            print("Created the project \(url.canonicalPath). `rigo add` adds recordings to it.")
        }
    }

    private static func openProject(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        var request = Agent.Request(kind: .open, path: url.canonicalPath)
        var shown: String?
        if let name = invocation.values["--interview"] {
            let project = try load(url.path).project
            let interview = try interview(name, in: project)
            request.interview = interview.id.uuidString
            shown = "“\(interview.title)”"
            if let address = invocation.values["--at"] {
                let found = try place(address, in: try transcript(of: interview, in: project))
                (request.words, request.mark) = (found.words, found.mark)
                shown = "\(address) of “\(interview.title)”"
            }
        } else if invocation.values["--at"] != nil {
            throw Failure.usage("--at needs --interview: a place is in an interview's transcript.")
        }
        let reply = try change(request, of: url)
        if let shown {
            // macOS lets an app come in front of the one the user works in when it is opened, as from the Dock, and not
            // when it asks itself.
            final class Outcome: Sendable {
                let error = Mutex<String?>(nil)
            }
            let outcome = Outcome(), opened = DispatchSemaphore(value: 0)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
                if let error { outcome.error.withLock { $0 = error.localizedDescription } }
                opened.signal()
            }
            let failure = opened.wait(timeout: .now() + 10) == .timedOut ? "macOS did not answer." : outcome.error.withLock { $0 }
            if let failure {
                warn(
                    "The window shows \(shown), but it could not come to the front: \(failure) An agent's sandbox blocks it, most "
                        + "likely. Ask the user to look at Rigo's window.")
            } else if !invocation.json {
                print("The project's window shows the user \(shown), in front.")
            }
        } else if !invocation.json {
            print("The project is open in the app.")
        }
        // Opening it went well, whatever happened to its interviews before.
        try report(reply.project?.interviews ?? [], of: url, json: invocation.json, failedIsError: false)
    }

    private static func add(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        try refuseOldTranscript(url)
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
            print("The app transcribes in the project's window; `rigo wait` waits until it is done.")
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
        let timeout = try timeout(of: invocation)
        let reply = try change(Agent.Request(kind: .retry, path: loaded.url.canonicalPath, interview: id), of: loaded.url)
        var interviews = reply.project?.interviews.filter { $0.id == id } ?? []
        if invocation.flags.contains("--wait") {
            interviews = try waitFor(loaded.url, interviews: [id], timeout: timeout)
        }
        try report(interviews, of: loaded.url, json: invocation.json)
        if let reason = interviews.first?.smoothingFailed {
            throw Failure(code: 1, message: "“\(interview.title)” could not be smoothed: \(reason)")
        }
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
            var interviews = project?.interviews ?? []
            if project == nil {
                // The window closed, or the app quit: the file says how far each interview got.
                let file = try load(url.path).project
                interviews = file.interviews.map { interview in
                    Agent.InterviewStatus(
                        id: interview.id.uuidString, title: interview.title,
                        state: interview.queued != nil ? "waiting" : "transcribed",
                        sidebar: interview.queued != nil
                            ? String(localized: "Waiting")
                            : file.transcripts[interview.id].map { InterviewRow.summary(of: interview, $0) } ?? "")
                }
            }
            let watched = interviews.filter { ids?.contains($0.id) ?? true }
            if let ids, watched.count < ids.count {
                throw Failure(
                    code: 1,
                    message: "The user removed " + ids.subtracting(watched.map(\.id)).sorted().joined(separator: ", ") + " from the project.")
            }
            let going = watched.filter { $0.state == "waiting" || $0.state == "working" }
            if going.isEmpty { return watched }
            guard project != nil else {
                // Only the project's window transcribes.
                throw Failure(
                    code: 1,
                    message: "The project is not open in the app, so nothing transcribes "
                        + going.map { "“\($0.title)”" }.joined(separator: ", ") + ". `rigo project open` resumes.")
            }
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
                        + going.map { "“\($0.title)” (\($0.id))" }.joined(separator: ", ") + ". `rigo wait` waits again.")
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
                    + " `rigo retry` tries again.")
        }
        if !problems.isEmpty { throw Failure(code: 1, message: problems.joined(separator: " ")) }
    }

    // MARK: Editing, in the app

    /// The project, interview and transcript a change is for, as the app has them.
    private static func target(_ invocation: Invocation) throws -> (loaded: Loaded, interview: Interview, transcript: Transcript) {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        return (loaded, interview, try transcript(of: interview, in: loaded.project))
    }

    /// Has the app make a change as the agent's, and says what it did and where the user sees it; `details` say more
    /// about it, after the paragraphs.
    @discardableResult
    private static func make(
        _ change: Change, of interview: Interview, in loaded: Loaded, _ invocation: Invocation, details: [String] = []
    ) throws -> Agent.Changed {
        try refuseOldTranscript(loaded.url)
        let reply = try CLI.change(
            Agent.Request(
                kind: .change, path: loaded.url.canonicalPath, interview: interview.id.uuidString, change: change,
                dryRun: invocation.flags.contains("--dry-run"), fixLater: invocation.flags.contains("--fix-later")),
            of: loaded.url)
        guard let changed = reply.changed else { throw Failure(code: 1, message: "The app did not say what it changed.") }
        try report(changed, of: interview, json: invocation.json, details: details)
        return changed
    }

    private static func report(
        _ changed: Agent.Changed, of interview: Interview, json: Bool, undo: Bool = false, details: [String] = []
    ) throws {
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
        if !details.isEmpty { print("\n" + details.joined(separator: "\n")) }
        if !changed.dryRun { printPlace(of: changed) }
    }

    /// Says where the user sees a change.
    private static func printPlace(of changed: Agent.Changed) {
        switch changed.place {
        case "sidebar": print("\nThe sidebar shows the name.")
        case "dictionary": print("\nThe Dictionary tab of the window's inspector shows the terms.")
        case "codes": print(changed.shown ? "\nThe user sees it in Codes now." : "\nThe user sees it in Codes, in the sidebar.")
        case "table": print(changed.shown ? "\nThe user sees it in the table now." : "\nThe user sees it in Table, in the sidebar.")
        case "questions": print("\nThe user sees it in the Questions pop-up above each transcript.")
        default: print(changed.shown ? "\nThe user sees it in the window now." : "\nThe user sees it once they open the interview's transcript.")
        }
    }

    /// Recognized words by a paragraph's address or their own (`Transcript.words(at:)`).
    private static func words(at place: String, in transcript: Transcript) throws -> (words: Range<Int>, paragraph: Bool) {
        do { return try transcript.words(at: place) } catch { throw Failure(error) }
    }

    /// A place in a transcript, by a paragraph's address, its recognized words' or a mark's, and when it is in the
    /// recording.
    private static func place(_ address: String, in transcript: Transcript) throws -> (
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
                "There is no \(address): a place is a paragraph (p40-59), words (w24-26) or a mark from `rigo review list` (u24).")
        }
        // A smoothing change that left words out has no tokens: it is where the words it replaced were.
        if case .smoothed(let c) = mark.kind, let words = transcript.smoothing?.changes[c].words {
            return (nil, address, transcript.words[words.lowerBound].start, transcript.words[words.upperBound - 1].end)
        }
        return (nil, address, tokens[mark.tokens.lowerBound].word.start, tokens[mark.tokens.upperBound - 1].word.end)
    }

    /// A speaker by number, from 1, or by name; "new" for a new one where `new` allows it.
    private static func speaker(_ name: String, in transcript: Transcript, new: Bool = false) throws -> Int {
        do { return try transcript.speaker(named: name, new: new) } catch { throw Failure(error) }
    }

    /// A laugh by its address (l83.4).
    private static func laugh(_ address: String, in transcript: Transcript) throws -> Transcript.Laugh {
        do { return try transcript.laugh(at: address) } catch { throw Failure(error) }
    }

    /// Who laughed, by `--who`.
    private static func laughers(_ invocation: Invocation, in transcript: Transcript, default fallback: [Int]) throws -> [Int] {
        switch invocation.values["--who"] {
        case nil: return fallback
        case "unknown": return []
        case "all": return Array(0..<transcript.speakerCount)
        case let who?:
            return Set(try who.split(separator: ",").map { try speaker($0.trimmingCharacters(in: .whitespaces), in: transcript) }).sorted()
        }
    }

    private static func edit(_ invocation: Invocation) throws {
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

    private static func act(on invocation: Invocation, _ action: Change.MarkAction) throws {
        let (loaded, interview, _) = try target(invocation)
        try make(.mark(invocation.arguments[2], action), of: interview, in: loaded, invocation)
    }

    private static func revertAll(_ invocation: Invocation) throws {
        let (loaded, interview, _) = try target(invocation)
        try make(invocation.flags.contains("--smoothing") ? .revertSmoothing : .revertAll, of: interview, in: loaded, invocation)
    }

    private static func smooth(_ invocation: Invocation) throws {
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

    private static func setSpeaker(_ invocation: Invocation) throws {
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

    private static func assignSpeaker(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let (words, paragraph) = try words(at: invocation.arguments[2], in: transcript)
        // A new speaker is the app's to number, when it makes the change.
        let speaker = try speaker(invocation.arguments[3], in: transcript, new: true)
        try make(
            .assign(words, to: speaker < transcript.speakerCount ? speaker : nil, paragraph: paragraph), of: interview, in: loaded,
            invocation)
    }

    private static func addLaugh(_ invocation: Invocation) throws {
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

    private static func setLaugh(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let old = try laugh(invocation.arguments[2], in: transcript)
        guard invocation.values["--who"] != nil else { throw Failure.usage("Say with --who who laughed.") }
        var new = old
        new.speakers = try laughers(invocation, in: transcript, default: old.speakers)
        try make(.laugh(old: old, new: new), of: interview, in: loaded, invocation)
    }

    private static func removeLaugh(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        try make(.laugh(old: laugh(invocation.arguments[2], in: transcript), new: nil), of: interview, in: loaded, invocation)
    }

    private static func changeDictionary(_ invocation: Invocation, adding: Bool) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let terms = invocation.arguments.dropFirst(2).map(Style.term).filter { !$0.isEmpty }
        let changed = try make(
            adding ? .dictionary(add: terms, remove: []) : .dictionary(add: [], remove: terms), of: interview, in: loaded, invocation)
        if adding, !invocation.json, !changed.dryRun, !changed.name.isEmpty {
            print("The app now looks for the new terms in the recording. Clear matches replace the words; `rigo review list --kind suggestions` lists the likely ones.")
        }
    }

    private static func renameInterview(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        try make(.title(invocation.arguments[2]), of: interview, in: loaded, invocation)
    }

    private static func removeInterview(_ invocation: Invocation) throws {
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
    private static func askOpen(_ request: Agent.Request) throws -> Agent.Reply {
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

    /// An interview's history, or with only the project, the history of its codes, facts and guide.
    private static func history(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let interview = try invocation.arguments.dropFirst().first.map { try self.interview($0, in: load(url.path).project) }
        let reply = try askOpen(Agent.Request(kind: .history, path: url.canonicalPath, interview: interview?.id.uuidString))
        let steps = reply.history ?? []
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var id, title: String?
                var steps: [Agent.Step]
            }
            try printJSON(Output(id: interview?.id.uuidString, title: interview?.title, steps: steps))
            return
        }
        let name = interview.map { "“\($0.title)”" } ?? "The project's codes, facts and guide"
        guard !steps.isEmpty else {
            print("\(name) \(interview == nil ? "have" : "has") not changed since the project opened in the app.")
            return
        }
        print("\(name), the newest change first:")
        for step in steps {
            let time = step.date.formatted(date: .omitted, time: .standard)
            print("- \(time)  \(step.name), by the \(step.actor.rawValue)" + (step.undone ? " (taken back; Edit > Redo makes it again)" : ""))
        }
    }

    /// Takes back an interview's newest change, or with only the project, the newest of its codes, facts and guide.
    private static func undo(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        let interview = try invocation.arguments.dropFirst().first.map { try self.interview($0, in: load(url.path).project) }
        let reply = try askOpen(Agent.Request(kind: .undo, path: url.canonicalPath, interview: interview?.id.uuidString))
        guard let changed = reply.changed else { throw Failure(code: 1, message: "The app did not say what it took back.") }
        if let interview {
            try report(changed, of: interview, json: invocation.json, undo: true)
        } else {
            try report(changed, json: invocation.json, undo: true)
        }
    }

    private static func clip(_ invocation: Invocation) throws {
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

    private static func exportCoding(_ invocation: Invocation) throws {
        let given = invocation.values["--part"] ?? Export.Coding.passages.rawValue
        guard let part = Export.Coding(rawValue: given) else {
            throw Failure.usage("--part is \(Export.Coding.allCases.map(\.rawValue).joined(separator: ", ")), not “\(given)”.")
        }
        let loaded = try load(invocation.arguments[0])
        guard !loaded.project.codes.isEmpty else { throw Failure(code: 1, message: "The project has no codes; `rigo code add` adds one.") }
        let data = try ExportSheet.data(of: loaded.project, part)
        let url = URL(fileURLWithPath: (invocation.arguments[1] as NSString).expandingTildeInPath).standardizedFileURL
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
                var source, file, part: String
            }
            try printJSON(Output(source: loaded.source, file: url.path, part: part.rawValue))
        } else {
            print("Exported the \(part == .passages ? "passages by code" : part.rawValue) to \(url.path).")
        }
    }
}


// MARK: Coding

extension CLI {
    /// Has the app make a change of the project's codes, facts or guide as the agent's, and says what it did and where
    /// the user sees it; `details` say more about it.
    @discardableResult
    private static func make(_ change: ProjectChange, in loaded: Loaded, _ invocation: Invocation, details: [String] = []) throws -> Agent.Changed {
        try refuseOldTranscript(loaded.url)
        let reply = try CLI.change(
            Agent.Request(
                kind: .change, path: loaded.url.canonicalPath, projectChange: change, dryRun: invocation.flags.contains("--dry-run")),
            of: loaded.url)
        guard let changed = reply.changed else { throw Failure(code: 1, message: "The app did not say what it changed.") }
        try report(changed, json: invocation.json, details: details)
        return changed
    }

    private static func report(_ changed: Agent.Changed, json: Bool, undo: Bool = false, details: [String] = []) throws {
        if json {
            struct Output: Encodable {
                var schema = 1
                var changed: Agent.Changed
            }
            try printJSON(Output(changed: changed))
            return
        }
        guard !changed.name.isEmpty else {
            print("Nothing changed: the project is like that already.")
            return
        }
        print(
            undo ? "Took back “\(changed.name)”."
                : changed.dryRun ? "“\(changed.name)” would change the project; nothing changed yet."
                : "Made “\(changed.name)”; Edit > Undo names it “\(changed.name) (Agent)”.")
        if !details.isEmpty { print(details.joined(separator: "\n")) }
        if !changed.dryRun { printPlace(of: changed) }
    }

    /// A code by its name, its path ("Arbeit > Belastung") or its id (`Project.code(named:)`).
    private static func code(_ name: String, in project: Project) throws -> Code {
        do { return try project.code(named: name) } catch { throw Failure(error) }
    }

    private static func fact(_ name: String, in project: Project) throws -> Fact {
        do { return try project.fact(named: name) } catch { throw Failure(error) }
    }

    /// A code's path from its main code, as Codes shows it and `code(_:in:)` reads it.
    private static func path(of id: UUID, in project: Project) -> String {
        project.path(of: id).map(\.name).joined(separator: " > ")
    }

    /// Recognized words' address: w24, or w24-80.
    private static func address(_ words: Range<Int>) -> String {
        words.count == 1 ? "w\(words.lowerBound)" : "w\(words.lowerBound)-\(words.upperBound - 1)"
    }

    /// A passage in a line: its place, codes and note.
    private static func line(_ passage: Transcript.Passage, in project: Project) -> String {
        let note = passage.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return address(passage.words) + "  "
            + (passage.codes.isEmpty ? "(note in the margin)" : passage.codes.map { path(of: $0, in: project) }.joined(separator: ", "))
            + (note.isEmpty ? "" : "  Note: \(note)")
    }

    // MARK: Codes

    private static func listCodes(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        struct Example: Encodable {
            var interview, title, place: String
        }
        struct Item: Encodable {
            var id, name, path: String
            var parent: String?
            /// 0 for a main code, 1 for its subcodes, and so on.
            var depth: Int
            /// The passages with the code or one of its subcodes, as Codes counts them.
            var passages: Int
            var definition: String
            var example: Example?
        }
        var items: [Item] = []
        let counts = project.counts()
        func add(under parent: UUID?, depth: Int) {
            for code in project.subcodes(of: parent) {
                let example = project.example(of: code.id).map { found in
                    Example(
                        interview: found.interview.uuidString, title: project.interviews.first { $0.id == found.interview }?.title ?? "",
                        place: address(found.passage.words))
                }
                items.append(Item(
                    id: code.id.uuidString, name: code.name, path: path(of: code.id, in: project), parent: code.parent?.uuidString,
                    depth: depth, passages: counts[code.id] ?? 0, definition: code.definition, example: example))
                add(under: code.id, depth: depth + 1)
            }
        }
        add(under: nil, depth: 0)
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source: String
                var codes: [Item]
            }
            try printJSON(Output(source: loaded.source, codes: items))
            return
        }
        guard !items.isEmpty else {
            print("The project has no codes yet; `rigo code add` adds one, and `rigo guide set` the interview guide.")
            return
        }
        print("\(items.count) code\(items.count == 1 ? "" : "s"), in the order Codes shows them:")
        for item in items {
            let indent = String(repeating: "  ", count: item.depth)
            print("\(indent)\(item.name)  \(item.passages) passage\(item.passages == 1 ? "" : "s")  (\(item.id.prefix(8)))")
            if !item.definition.isEmpty { print("\(indent)    Definition: \(item.definition)") }
            if let example = item.example { print("\(indent)    Example: \(example.place) in “\(example.title)”") }
        }
    }

    private static func addCode(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let parent = try invocation.values["--parent"].map { try code($0, in: loaded.project).id }
        try make(
            .newCode(Code(name: invocation.arguments[1], parent: parent, definition: invocation.values["--definition"] ?? "")),
            in: loaded, invocation)
    }

    private static func renameCode(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.renameCode(code(invocation.arguments[1], in: loaded.project).id, invocation.arguments[2]), in: loaded, invocation)
    }

    private static func defineCode(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.defineCode(code(invocation.arguments[1], in: loaded.project).id, invocation.arguments[2]), in: loaded, invocation)
    }

    private static func moveCode(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let moved = try code(invocation.arguments[1], in: loaded.project)
        let parent = try invocation.values["--parent"].map { $0 == "none" ? nil : try code($0, in: loaded.project).id } ?? moved.parent
        let before = try invocation.values["--before"].map { try code($0, in: loaded.project).id }
        try make(.moveCode(moved.id, parent: parent, before: before), in: loaded, invocation)
    }

    private static func deleteCode(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        let code = try code(invocation.arguments[1], in: project)
        let passages = project.passages(coded: code.id)
        let subcodes = project.subtree(of: code.id).count - 1
        let interviews = Set(passages.map(\.interview)).count
        try make(.deleteCode(code.id), in: loaded, invocation, details: [
            "“\(code.name)”" + (subcodes == 0 ? "" : " and its \(subcodes) subcode\(subcodes == 1 ? "" : "s")")
                + " \(invocation.flags.contains("--dry-run") ? "would come" : "came") off \(passages.count) passage\(passages.count == 1 ? "" : "s")"
                + " in \(interviews) interview\(interviews == 1 ? "" : "s").",
        ])
    }

    private static func setExample(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let code = try code(invocation.arguments[1], in: loaded.project)
        let interview = try interview(invocation.arguments[2], in: loaded.project)
        let transcript = try transcript(of: interview, in: loaded.project)
        let words = try words(at: invocation.arguments[3], in: transcript).words
        guard let passage = transcript.passage(at: words) else {
            throw Failure.notFound("There is no passage \(address(words)) in “\(interview.title)”; `rigo passage list` lists the passages.")
        }
        try make(.example(code.id, PassageRef(interview: interview.id, passage: passage.id)), in: loaded, invocation)
    }

    private static func removeExample(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.example(code(invocation.arguments[1], in: loaded.project).id, nil), in: loaded, invocation)
    }

    // MARK: Passages

    private static func listPassages(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        let only = try invocation.values["--interview"].map { try interview($0, in: project) }
        let code = try invocation.values["--code"].map { try self.code($0, in: project) }
        let codes = code.map { project.subtree(of: $0.id) }
        struct Item: Encodable {
            var id, place, paragraph: String
            var start, end: TimeInterval
            var codes: [String]
            var note: String?
            var text: String
        }
        struct Interview: Encodable {
            var id, title: String
            var passages: [Item]
        }
        var interviews: [Interview] = []
        var durations: [TimeInterval] = []
        for interview in project.interviews where only.map({ $0.id == interview.id }) ?? true {
            guard let transcript = project.transcripts[interview.id] else { continue }
            let passages = transcript.passages.filter { passage in codes.map { !$0.isDisjoint(with: passage.codes) } ?? true }
            guard !passages.isEmpty else { continue }
            let paragraphs = transcript.paragraphs
            interviews.append(Interview(
                id: interview.id.uuidString, title: interview.title,
                passages: transcript.quotes(of: passages).map { quote in
                    Item(
                        id: quote.passage.id.uuidString, place: address(quote.passage.words),
                        paragraph: quote.parts.first.map { Transcript.address(of: paragraphs[$0.paragraph]) } ?? "", start: quote.start,
                        end: quote.end, codes: quote.passage.codes.map { path(of: $0, in: project) }, note: quote.passage.note, text: quote.text)
                }))
            durations.append(transcript.duration)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source: String
                var code: String?
                var interviews: [Interview]
            }
            try printJSON(Output(source: loaded.source, code: code.map { path(of: $0.id, in: project) }, interviews: interviews))
            return
        }
        let count = interviews.map(\.passages.count).reduce(0, +)
        print((code.map { "“\(path(of: $0.id, in: project))”" + (project.subcodes(of: $0.id).isEmpty ? ": " : " and its subcodes: ") } ?? "")
            + "\(count) passage\(count == 1 ? "" : "s") in \(interviews.count) interview\(interviews.count == 1 ? "" : "s")")
        for (interview, duration) in zip(interviews, durations) {
            print("\n\(interview.title) (\(interview.id))")
            for item in interview.passages {
                print("\(item.place)  \(item.paragraph)  \(Style.clock(item.start, duration: duration))  "
                    + (item.codes.isEmpty ? "(note in the margin)" : item.codes.joined(separator: ", ")))
                print("    \(item.text)")
                if let note = item.note { print("    Note: \(note)") }
            }
        }
    }

    private static func codePassage(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let words = try words(at: invocation.arguments[2], in: transcript).words
        let codes = try invocation.arguments.dropFirst(3).map { try code($0, in: loaded.project).id }
        let change = transcript.coding(words, with: codes, note: invocation.values["--note"])
        try makePassage(change, of: interview, in: loaded, invocation)
    }

    private static func uncodePassage(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let old = try passage(at: invocation.arguments[2], of: interview, in: transcript)
        let codes = try invocation.arguments.dropFirst(3).map { try code($0, in: loaded.project).id }
        var new = old
        new.codes.removeAll(where: codes.contains)
        try makePassage(.passage(old: old, new: new), of: interview, in: loaded, invocation)
    }

    private static func notePassage(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let words = try words(at: invocation.arguments[2], in: transcript).words
        let note = invocation.arguments[3].trimmingCharacters(in: .whitespacesAndNewlines)
        let old = transcript.passage(at: words)
        var new = old ?? Transcript.Passage(words: words, codes: [])
        new.note = note.isEmpty ? nil : note
        try makePassage(.passage(old: old, new: new), of: interview, in: loaded, invocation)
    }

    private static func removePassage(_ invocation: Invocation) throws {
        let (loaded, interview, transcript) = try target(invocation)
        let old = try passage(at: invocation.arguments[2], of: interview, in: transcript)
        try makePassage(.passage(old: old, new: nil), of: interview, in: loaded, invocation)
    }

    /// The passage at a place, which must be one.
    private static func passage(at place: String, of interview: Interview, in transcript: Transcript) throws -> Transcript.Passage {
        let words = try words(at: place, in: transcript).words
        guard let passage = transcript.passage(at: words) else {
            throw Failure.notFound("There is no passage \(address(words)) in “\(interview.title)”; `rigo passage list` lists the passages.")
        }
        return passage
    }

    /// Has the app make a change of a passage, and says how the passage is then.
    private static func makePassage(_ change: Change, of interview: Interview, in loaded: Loaded, _ invocation: Invocation) throws {
        guard case .passage(let old, let new) = change else { return }
        var details: [String] = []
        if let new, !new.codes.isEmpty || new.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            details.append(line(new, in: loaded.project))
        } else if let old {
            details.append("\(address(old.words)) is no passage any more.")
        }
        try make(change, of: interview, in: loaded, invocation, details: details)
    }

    // MARK: Facts, summaries and the table

    private static func addFact(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.newFact(Fact(name: invocation.arguments[1])), in: loaded, invocation)
    }

    private static func renameFact(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.renameFact(fact(invocation.arguments[1], in: loaded.project).id, invocation.arguments[2]), in: loaded, invocation)
    }

    private static func deleteFact(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        try make(.deleteFact(fact(invocation.arguments[1], in: loaded.project).id), in: loaded, invocation)
    }

    private static func setFact(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let fact = try fact(invocation.arguments[2], in: loaded.project)
        try make(.fact(fact.id, invocation.arguments[3]), of: interview, in: loaded, invocation)
    }

    private static func setSummary(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        let code = try code(invocation.arguments[2], in: loaded.project)
        if let parent = code.parent.flatMap(loaded.project.code) {
            throw Failure.usage("Summaries are of main codes, the table's columns; “\(code.name)” is a subcode of “\(parent.name)”.")
        }
        try make(.summary(code.id, invocation.arguments[3]), of: interview, in: loaded, invocation)
    }

    private static func setCaseSummary(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let interview = try interview(invocation.arguments[1], in: loaded.project)
        try make(.caseSummary(invocation.arguments[2]), of: interview, in: loaded, invocation)
    }

    private static func showTable(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        let main = project.subcodes(of: nil)
        struct Cell: Encodable {
            var code, name: String
            /// The interview's passages with the code or one of its subcodes.
            var passages: Int
            var summary: String?
        }
        struct Row: Encodable {
            var id, title: String
            /// Its value of each fact, by the fact's name.
            var facts: [String: String]
            var caseSummary: String
            var codes: [Cell]
        }
        let rows = project.interviews.map { interview in
            let passages = project.transcripts[interview.id]?.passages ?? []
            return Row(
                id: interview.id.uuidString, title: interview.title,
                facts: Dictionary(uniqueKeysWithValues: project.facts.compactMap { fact in interview.facts[fact.id].map { (fact.name, $0) } }),
                caseSummary: interview.caseSummary,
                codes: main.map { code in
                    let codes = project.subtree(of: code.id)
                    return Cell(
                        code: code.id.uuidString, name: code.name, passages: passages.count { !codes.isDisjoint(with: $0.codes) },
                        summary: interview.summaries[code.id])
                })
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source: String
                var facts, codes: [String]
                var interviews: [Row]
            }
            try printJSON(Output(source: loaded.source, facts: project.facts.map(\.name), codes: main.map(\.name), interviews: rows))
            return
        }
        print("Facts: " + (project.facts.isEmpty ? "none (`rigo fact add`)" : project.facts.map(\.name).joined(separator: ", ")))
        print("Main codes: " + (main.isEmpty ? "none (`rigo code add`)" : main.map(\.name).joined(separator: ", ")))
        for row in rows {
            print("\n\(row.title) (\(row.id))")
            for fact in project.facts { print("  \(fact.name): \(row.facts[fact.name] ?? "–")") }
            if !row.caseSummary.isEmpty { print("  Case summary: \(row.caseSummary)") }
            for cell in row.codes {
                print("  \(cell.name): " + (cell.passages == 0 ? "–" : "\(cell.passages) passage\(cell.passages == 1 ? "" : "s")")
                    + (cell.summary.map { "; \($0)" } ?? ""))
            }
        }
    }

    // MARK: The guide

    private static func setGuide(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let file = invocation.arguments[1]
        let text: String
        do {
            text = file == "-"
                ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                : try String(contentsOf: URL(fileURLWithPath: (file as NSString).expandingTildeInPath), encoding: .utf8)
        } catch {
            throw Failure(code: 1, message: "\(file) could not be read: \(error.localizedDescription)")
        }
        let questions = GuideQuestion.questions(in: text, keeping: loaded.project.guide)
        try make(
            .guide(questions), in: loaded, invocation,
            details: questions.map { ($0.number.isEmpty ? "" : "\($0.number)  ") + $0.text })
    }

    private static func showGuide(_ invocation: Invocation) throws {
        let loaded = try load(invocation.arguments[0])
        let project = loaded.project
        let only = try invocation.values["--interview"].map { try interview($0, in: project) }
        struct Asked: Encodable {
            var question: String
            /// The paragraph that asks it, and when; nil where it is not asked.
            var paragraph: String?
            var time: TimeInterval?
        }
        struct Interview: Encodable {
            var id, title: String
            /// Whether a speaker interviews: without one, no question is found.
            var interviewer: Bool
            var asked: [Asked]
        }
        var interviews: [Interview] = []
        var durations: [TimeInterval] = []
        for interview in project.interviews where only.map({ $0.id == interview.id }) ?? true {
            guard let transcript = project.transcripts[interview.id] else { continue }
            let paragraphs = transcript.paragraphs
            let asked = zip(project.guide, transcript.asked(project.guide)).map { question, found in
                Asked(
                    question: question.id.uuidString,
                    paragraph: found.flatMap { found in paragraphs.first { $0.words == found.words }.map(Transcript.address) },
                    time: found?.time)
            }
            interviews.append(Interview(
                id: interview.id.uuidString, title: interview.title, interviewer: transcript.roles.contains(.interviewer), asked: asked))
            durations.append(transcript.duration)
        }
        if invocation.json {
            struct Output: Encodable {
                var schema = 1
                var source: String
                var questions: [GuideQuestion]
                var interviews: [Interview]
            }
            try printJSON(Output(source: loaded.source, questions: project.guide, interviews: interviews))
            return
        }
        guard !project.guide.isEmpty else {
            print("The project has no interview guide; `rigo guide set` sets it.")
            return
        }
        let name = { (question: GuideQuestion) in (question.number.isEmpty ? "" : "\(question.number)  ") + question.text }
        print("The guide, \(project.guide.count) question\(project.guide.count == 1 ? "" : "s"):")
        for question in project.guide { print(name(question)) }
        for (interview, duration) in zip(interviews, durations) {
            print("\n\(interview.title) (\(interview.id))")
            guard interview.interviewer else {
                print("  Nobody interviews here, so no question is found; `rigo speaker set --interviewer yes` gives the role.")
                continue
            }
            for (question, asked) in zip(project.guide, interview.asked) {
                print("  " + (asked.paragraph.map { "\($0)  \(Style.clock(asked.time ?? 0, duration: duration))" } ?? "not asked")
                    + "  \(name(question))")
            }
        }
    }
}

extension Array {
    fileprivate var nonEmpty: Self? { isEmpty ? nil : self }
}
