import Foundation

public enum Agent {
    public static let protocolVersion = 9
    public static let launchedKey = "launchedByAgent"

    public static let settings: [(name: String, values: [String])] = [
        ("cleanup", ["on", "off"]), ("smooth", ["on", "off"]), ("rewind", ["0", "1", "2", "3", "5"]),
    ]

    public struct Request: Codable, Sendable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            case status, snapshot, open, add, retry, smooth, remove, setting, change, undo, history
        }

        public var `protocol` = Agent.protocolVersion
        public var kind: Kind
        public var path: String?
        public var recordings: [String]?
        public var interview: String?
        public var words: Range<Int>?
        public var mark: String?
        public var setting: String?
        public var value: String?
        public var force: Bool?
        public var change: Change?
        public var dryRun: Bool?
        public var fixLater: Bool?

        public init(
            `protocol`: Int = Agent.protocolVersion, kind: Kind, path: String? = nil, recordings: [String]? = nil,
            interview: String? = nil, words: Range<Int>? = nil, mark: String? = nil, setting: String? = nil,
            value: String? = nil, force: Bool? = nil, change: Change? = nil, dryRun: Bool? = nil,
            fixLater: Bool? = nil
        ) {
            self.protocol = `protocol`
            self.kind = kind
            self.path = path
            self.recordings = recordings
            self.interview = interview
            self.words = words
            self.mark = mark
            self.setting = setting
            self.value = value
            self.force = force
            self.change = change
            self.dryRun = dryRun
            self.fixLater = fixLater
        }
    }

    public struct Reply: Codable, Sendable {
        public var `protocol` = Agent.protocolVersion
        public var status: AppStatus?
        public var snapshot: Snapshot?
        public var project: ProjectStatus?
        public var added: [String]?
        public var unreadable: [String]?
        public var changed: Changed?
        public var history: [Step]?
        public var trashed: String?
        public var error: String?

        public init(
            `protocol`: Int = Agent.protocolVersion, status: AppStatus? = nil, snapshot: Snapshot? = nil,
            project: ProjectStatus? = nil, added: [String]? = nil, unreadable: [String]? = nil,
            changed: Changed? = nil, history: [Step]? = nil, trashed: String? = nil, error: String? = nil
        ) {
            self.protocol = `protocol`
            self.status = status
            self.snapshot = snapshot
            self.project = project
            self.added = added
            self.unreadable = unreadable
            self.changed = changed
            self.history = history
            self.trashed = trashed
            self.error = error
        }
    }

    public struct Changed: Codable, Sendable, Equatable {
        public var name: String
        public var dryRun: Bool
        public var place: String
        public var shown: Bool
        public var paragraphs: [ParagraphChange]
        public var later: [WordChange]

        public init(
            name: String, dryRun: Bool, place: String, shown: Bool, paragraphs: [ParagraphChange],
            later: [WordChange]
        ) {
            self.name = name
            self.dryRun = dryRun
            self.place = place
            self.shown = shown
            self.paragraphs = paragraphs
            self.later = later
        }
    }

    public struct ParagraphChange: Codable, Sendable, Equatable {
        public struct Reading: Codable, Sendable, Equatable {
            public var speaker: String
            public var text: String

            public init(speaker: String, text: String) {
                self.speaker = speaker
                self.text = text
            }
        }

        public var address: String
        public var before: Reading?
        public var after: Reading

        public init(address: String, before: Reading?, after: Reading) {
            self.address = address
            self.before = before
            self.after = after
        }
    }

    public struct WordChange: Codable, Sendable, Equatable {
        public var address: String
        public var before: String
        public var after: String

        public init(address: String, before: String, after: String) {
            self.address = address
            self.before = before
            self.after = after
        }
    }

    public struct Step: Codable, Sendable {
        public var name: String
        public var actor: Actor
        public var date: Date
        public var undone: Bool

        public init(name: String, actor: Actor, date: Date, undone: Bool) {
            self.name = name
            self.actor = actor
            self.date = date
            self.undone = undone
        }
    }

    public struct AppStatus: Codable, Sendable, Equatable {
        public var version: String
        public var app: String
        public var pid: Int32
        public var active: Bool
        public var startWindow: Bool
        public var dialog: [String]?
        public var projects: [ProjectStatus]

        public init(
            version: String, app: String, pid: Int32, active: Bool, startWindow: Bool, dialog: [String]?,
            projects: [ProjectStatus]
        ) {
            self.version = version
            self.app = app
            self.pid = pid
            self.active = active
            self.startWindow = startWindow
            self.dialog = dialog
            self.projects = projects
        }
    }

    public struct ProjectStatus: Codable, Sendable, Equatable {
        public var path: String?
        public var name: String
        public var edited: Bool?
        public var front: Bool?
        public var minimized: Bool?
        public var closed: Bool?
        public var shows: String
        public var interview: InterviewStatus?
        public var panel: String?
        public var sheet: [String]?
        public var interviews: [InterviewStatus]

        public init(
            path: String?, name: String, edited: Bool?, front: Bool?, minimized: Bool?, closed: Bool?,
            shows: String, interview: InterviewStatus?, panel: String?, sheet: [String]?,
            interviews: [InterviewStatus]
        ) {
            self.path = path
            self.name = name
            self.edited = edited
            self.front = front
            self.minimized = minimized
            self.closed = closed
            self.shows = shows
            self.interview = interview
            self.panel = panel
            self.sheet = sheet
            self.interviews = interviews
        }
    }

    public struct InterviewStatus: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        public var state: String
        public var sidebar: String
        public var percent: String?
        public var toCheck: Int?
        public var smoothingFailed: String?

        public init(
            id: String, title: String, state: String, sidebar: String, percent: String? = nil, toCheck: Int? = nil,
            smoothingFailed: String? = nil
        ) {
            self.id = id
            self.title = title
            self.state = state
            self.sidebar = sidebar
            self.percent = percent
            self.toCheck = toCheck
            self.smoothingFailed = smoothingFailed
        }
    }

    public struct Snapshot: Codable, Sendable {
        public var interviews: [Interview]
        public var transcripts: [String: Transcript]
        public var edited: Bool?

        public init(interviews: [Interview], transcripts: [String: Transcript], edited: Bool?) {
            self.interviews = interviews
            self.transcripts = transcripts
            self.edited = edited
        }
    }

    public struct Failure: Error, Sendable, Equatable {
        public var message: String

        public init(message: String) {
            self.message = message
        }
    }
}
