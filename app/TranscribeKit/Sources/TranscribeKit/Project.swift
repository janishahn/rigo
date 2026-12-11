import CryptoKit
import Foundation

public struct Interview: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var added: Date
    public var queued: Recording?
    public var dictionary: [String] = []
    public var played: [Range<TimeInterval>] = []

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
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        added = try container.decode(Date.self, forKey: .added)
        queued = try container.decodeIfPresent(Recording.self, forKey: .queued)
        dictionary = try container.decodeIfPresent([String].self, forKey: .dictionary) ?? []
        played = try container.decodeIfPresent([Range<TimeInterval>].self, forKey: .played) ?? []
    }

    public func listening(to transcript: Transcript) -> (played: TimeInterval, toEnd: Bool) {
        guard let first = transcript.words.first, let last = transcript.words.last else { return (played.total, false) }
        let speech = first.start..<last.end
        let heard = played.reduce(0) { $0 + max(0, min($1.upperBound, speech.upperBound) - max($1.lowerBound, speech.lowerBound)) }
        return (played.total, !played.isEmpty && speech.upperBound - speech.lowerBound - heard < 1)
    }
}

extension [Range<TimeInterval>] {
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

public struct Project: Sendable {
    public var interviews: [Interview] = []
    public var transcripts: [UUID: Transcript] = [:]
    public var revisions: [UUID: Int] = [:]

    public init(interviews: [Interview] = [], transcripts: [UUID: Transcript] = [:], revisions: [UUID: Int] = [:]) {
        self.interviews = interviews
        self.transcripts = transcripts
        self.revisions = revisions
    }

    public struct Index: Codable {
        public var interviews: [Interview]

        public init(interviews: [Interview]) {
            self.interviews = interviews
        }
    }
}

extension Project {
    public init(file: FileWrapper, isTranscript: Bool) throws {
        let decoder = JSONDecoder()
        if isTranscript {
            guard file.isRegularFile, let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            let transcript = try decoder.decode(Transcript.self, from: data)
            guard transcript.hasValidIndices else { throw CocoaError(.fileReadCorruptFile) }
            let id = SHA256.hash(data: data).withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
            let title = file.filename.map { ($0 as NSString).deletingPathExtension }
                ?? (transcript.recording as NSString).deletingPathExtension
            self.init(
                interviews: [Interview(id: id, title: title, added: .now)], transcripts: [id: transcript],
                revisions: [id: 1])
            return
        }
        guard file.isDirectory, let files = file.fileWrappers,
            let indexFile = files["Project.json"], indexFile.isRegularFile, let index = indexFile.regularFileContents
        else { throw CocoaError(.fileReadCorruptFile) }
        let read = try decoder.decode(Project.Index.self, from: index)
        let folder: [String: FileWrapper]
        if let transcriptsWrapper = files["Transcripts"] {
            guard transcriptsWrapper.isDirectory else { throw CocoaError(.fileReadCorruptFile) }
            folder = transcriptsWrapper.fileWrappers ?? [:]
        } else {
            folder = [:]
        }
        var transcripts: [UUID: Transcript] = [:]
        for interview in read.interviews where interview.queued == nil {
            guard let entry = folder["\(interview.id.uuidString).transcript"], entry.isRegularFile,
                let data = entry.regularFileContents
            else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let transcript = try decoder.decode(Transcript.self, from: data)
            guard transcript.hasValidIndices else { throw CocoaError(.fileReadCorruptFile) }
            transcripts[interview.id] = transcript
        }
        self.init(interviews: read.interviews, transcripts: transcripts)
    }

    public static func package(of project: Project, transcripts: [String: FileWrapper]) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let index = Index(interviews: project.interviews)
        return FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: try encoder.encode(index)),
            "Transcripts": FileWrapper(directoryWithFileWrappers: transcripts),
            "README.md": FileWrapper(regularFileWithContents: Data(readme.utf8)),
        ])
    }

    public static let readme = """
        # Rigo project

        This folder is a project of Rigo, a Mac app that transcribes interviews. The app reads and writes \
        these files; do not change them by hand.

        To read or change the project, use the app's command line. `rigo guide` explains the app, what the \
        user sees in it, and every command. If `rigo` is not on the PATH, run \
        `Rigo.app/Contents/MacOS/Rigo` instead; to find the app, run \
        `mdfind "kMDItemCFBundleIdentifier == io.github.janishahn.Rigo"`.

        - `Project.json`: the interviews, their dictionaries, and the stretches of their recordings that have played.
        - `Transcripts/<interview id>.transcript`: the transcript of each transcribed interview, as JSON.

        The recordings stay where the user keeps them; transcripts find them through a bookmark.

        """

    public typealias Written = [UUID: (revision: Int, made: Date)]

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
