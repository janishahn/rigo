import CryptoKit
import Foundation

/// One interview of a project: a recording, and once it is transcribed, its transcript.
public struct Interview: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var added: Date
    /// The recording waiting to be transcribed; nil once there is a transcript.
    public var queued: Recording?
    /// Names and terms the recognition should know in this interview.
    public var dictionary: [String] = []
    /// The stretches of the recording that have played in the app, in order and apart.
    public var played: [Range<TimeInterval>] = []
    /// The interview's value of each of the project's facts (`Fact`), by the fact's id.
    public var facts: [UUID: String] = [:]
    /// What the user wrote about the interview under each main code (`Code`), by the code's id: a cell of the table.
    public var summaries: [UUID: String] = [:]
    /// What the user wrote about the whole interview.
    public var caseSummary = ""

    public init(
        id: UUID, title: String, added: Date, queued: Recording? = nil, dictionary: [String] = [],
        played: [Range<TimeInterval>] = []
    ) {
        self.id = id
        self.title = title
        self.added = added
        self.queued = queued
        self.dictionary = dictionary
        self.played = played
    }
}

extension Interview {
    // Projects saved before interviews had a dictionary, kept what played, or were coded, have none; facts and
    // summaries are written only where there are some, so a project without them is written as before.
    private enum CodingKeys: String, CodingKey {
        case id, title, added, queued, dictionary, played, facts, summaries, caseSummary
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        added = try container.decode(Date.self, forKey: .added)
        queued = try container.decodeIfPresent(Recording.self, forKey: .queued)
        dictionary = try container.decodeIfPresent([String].self, forKey: .dictionary) ?? []
        played = try container.decodeIfPresent([Range<TimeInterval>].self, forKey: .played) ?? []
        facts = try Self.byID(container.decodeIfPresent([String: String].self, forKey: .facts) ?? [:])
        summaries = try Self.byID(container.decodeIfPresent([String: String].self, forKey: .summaries) ?? [:])
        caseSummary = try container.decodeIfPresent(String.self, forKey: .caseSummary) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(added, forKey: .added)
        try container.encodeIfPresent(queued, forKey: .queued)
        try container.encode(dictionary, forKey: .dictionary)
        try container.encode(played, forKey: .played)
        // Keyed by the ids as text: JSON writes a dictionary with other keys as a list.
        if !facts.isEmpty { try container.encode(Dictionary(uniqueKeysWithValues: facts.map { ($0.uuidString, $1) }), forKey: .facts) }
        if !summaries.isEmpty {
            try container.encode(Dictionary(uniqueKeysWithValues: summaries.map { ($0.uuidString, $1) }), forKey: .summaries)
        }
        if !caseSummary.isEmpty { try container.encode(caseSummary, forKey: .caseSummary) }
    }

    private static func byID(_ values: [String: String]) throws -> [UUID: String] {
        var out: [UUID: String] = [:]
        for (key, value) in values {
            guard let id = UUID(uuidString: key) else { throw CocoaError(.fileReadCorruptFile) }
            out[id] = value
        }
        return out
    }

    /// How long the recording has played, and whether all its speech has, but for a second: the user has listened
    /// to it, though not necessarily checked it.
    public func listening(to transcript: Transcript) -> (played: TimeInterval, toEnd: Bool) {
        guard let first = transcript.words.first, let last = transcript.words.last else { return (played.total, false) }
        let speech = first.start..<last.end
        let heard = played.reduce(0) { $0 + max(0, min($1.upperBound, speech.upperBound) - max($1.lowerBound, speech.lowerBound)) }
        return (played.total, !played.isEmpty && speech.upperBound - speech.lowerBound - heard < 1)
    }
}

extension [Range<TimeInterval>] {
    /// The stretches with others added, in order, joined where they overlap or nearly touch.
    public func adding(_ more: [Range<TimeInterval>]) -> Self {
        var out: Self = []
        for range in (self + more).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound + 0.25 {
                out[out.count - 1] = last.lowerBound..<Swift.max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    public var total: TimeInterval { reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

/// A recording on disk, found again through a bookmark.
public struct Recording: Codable, Equatable, Sendable {
    public var name: String
    public var bookmark: Data?
    public var duration: TimeInterval

    public init(name: String, bookmark: Data?, duration: TimeInterval) {
        self.name = name
        self.bookmark = bookmark
        self.duration = duration
    }
}

/// A project's contents: the interviews, newest first, and their transcripts, and what coding them needs: the codes,
/// the facts each interview has a value of, and the interview guide.
public struct Project: Sendable {
    public var interviews: [Interview] = []
    public var transcripts: [UUID: Transcript] = [:]
    /// Counts the changes of each transcript, so saving writes only the transcripts that changed.
    public var revisions: [UUID: Int] = [:]
    /// In the order they are shown; a code's subcodes are the codes whose `parent` it is, in the same order.
    public var codes: [Code] = []
    public var facts: [Fact] = []
    public var guide: [GuideQuestion] = []

    public init(
        interviews: [Interview] = [], transcripts: [UUID: Transcript] = [:], revisions: [UUID: Int] = [:], codes: [Code] = [],
        facts: [Fact] = [], guide: [GuideQuestion] = []
    ) {
        self.interviews = interviews
        self.transcripts = transcripts
        self.revisions = revisions
        self.codes = codes
        self.facts = facts
        self.guide = guide
    }

    /// What `Project.json` holds; the transcripts are files of their own. Codes, facts and the guide are written only
    /// when there are some, so a project without them is written as before.
    public struct Index: Codable {
        public var interviews: [Interview]
        public var codes: [Code] = []
        public var facts: [Fact] = []
        public var guide: [GuideQuestion] = []

        public init(interviews: [Interview], codes: [Code] = [], facts: [Fact] = [], guide: [GuideQuestion] = []) {
            self.interviews = interviews
            self.codes = codes
            self.facts = facts
            self.guide = guide
        }

        private enum CodingKeys: String, CodingKey {
            case interviews, codes, facts, guide
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            interviews = try container.decode([Interview].self, forKey: .interviews)
            codes = try container.decodeIfPresent([Code].self, forKey: .codes) ?? []
            facts = try container.decodeIfPresent([Fact].self, forKey: .facts) ?? []
            guide = try container.decodeIfPresent([GuideQuestion].self, forKey: .guide) ?? []
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(interviews, forKey: .interviews)
            if !codes.isEmpty { try container.encode(codes, forKey: .codes) }
            if !facts.isEmpty { try container.encode(facts, forKey: .facts) }
            if !guide.isEmpty { try container.encode(guide, forKey: .guide) }
        }
    }
}

extension Project {
    /// Reads a project file: a package, or a transcript from an earlier version, which opens as a project with one
    /// interview named after the file.
    public init(file: FileWrapper, isTranscript: Bool) throws {
        let decoder = JSONDecoder()
        if isTranscript {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            let transcript = try decoder.decode(Transcript.self, from: data)
            // The same each time the file is read, so the command line and the window name the interview alike, and
            // another for each file, so that each keeps its own place (`Place`).
            let id = SHA256.hash(data: data).withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
            let title = file.filename.map { ($0 as NSString).deletingPathExtension }
                ?? (transcript.recording as NSString).deletingPathExtension
            self.init(
                interviews: [Interview(id: id, title: title, added: .now)], transcripts: [id: transcript],
                revisions: [id: 1])
            return
        }
        guard let files = file.fileWrappers, let index = files["Project.json"]?.regularFileContents
        else { throw CocoaError(.fileReadCorruptFile) }
        let read = try decoder.decode(Project.Index.self, from: index)
        let folder = files["Transcripts"]?.fileWrappers ?? [:]
        var transcripts: [UUID: Transcript] = [:]
        for interview in read.interviews where interview.queued == nil {
            guard let data = folder["\(interview.id.uuidString).transcript"]?.regularFileContents else {
                throw CocoaError(.fileReadCorruptFile)
            }
            transcripts[interview.id] = try decoder.decode(Transcript.self, from: data)
        }
        self.init(interviews: read.interviews, transcripts: transcripts, codes: read.codes, facts: read.facts, guide: read.guide)
    }

    /// A project's package: its index, the transcripts' files, and a README.
    public static func package(of project: Project, transcripts: [String: FileWrapper]) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let index = Index(interviews: project.interviews, codes: project.codes, facts: project.facts, guide: project.guide)
        return FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: try encoder.encode(index)),
            "Transcripts": FileWrapper(directoryWithFileWrappers: transcripts),
            "README.md": FileWrapper(regularFileWithContents: Data(readme.utf8)),
        ])
    }

    /// For whoever finds a project package's files, an agent most likely: what they are, and how to use them.
    public static let readme = """
        # Rigo project

        This folder is a project of Rigo, a Mac app that transcribes interviews. The app reads and writes \
        these files; do not change them by hand.

        To read or change the project, use the app's command line. `rigo guide` explains the app, what the \
        user sees in it, and every command. If `rigo` is not on the PATH, run \
        `Rigo.app/Contents/MacOS/Rigo` instead; to find the app, run \
        `mdfind "kMDItemCFBundleIdentifier == io.github.janishahn.Rigo"`.

        - `Project.json`: the interviews, their dictionaries, and the stretches of their recordings that have played; \
        the codes, the facts and the interview guide, and each interview's facts and summaries.
        - `Transcripts/<interview id>.transcript`: the transcript of each transcribed interview, with its coded \
        passages, as JSON.

        The recordings stay where the user keeps them; transcripts find them through a bookmark.

        """

    /// The revision of each transcript file last made for saving, and when it was made.
    public typealias Written = [UUID: (revision: Int, made: Date)]

    /// The transcripts' files for saving a project, made at `made`, and what they are. An existing file (`existing`,
    /// from the Transcripts folder of the file saved before) is kept when its transcript's revision is the one last
    /// made (`written`); one older than that is from before a save that failed, so it is not taken for the newer.
    public static func transcriptFiles(
        of snapshot: Project, existing: [String: FileWrapper], written: Written, made: Date
    ) throws -> (files: [String: FileWrapper], written: Written) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var files: [String: FileWrapper] = [:]
        var now: Written = [:]
        for (id, transcript) in snapshot.transcripts {
            let name = "\(id.uuidString).transcript"
            let revision = snapshot.revisions[id] ?? 0
            if let old = existing[name], let last = written[id], last.revision == revision,
                let date = old.fileAttributes[FileAttributeKey.modificationDate.rawValue] as? Date, date >= last.made
            {
                // Left as it is: it has its name, and naming it again reads the folders that hold it, which an earlier
                // save may be letting go of on another thread.
                files[name] = old
                now[id] = last
            } else {
                let file = FileWrapper(regularFileWithContents: try encoder.encode(transcript))
                file.preferredFilename = name
                files[name] = file
                now[id] = (revision, made)
            }
        }
        return (files, now)
    }
}
