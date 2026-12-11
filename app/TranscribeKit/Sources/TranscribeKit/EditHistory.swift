import Foundation

public enum Actor: String, Codable, Sendable, Equatable {
    case user, agent
}

public struct EditHistory: Sendable {
    public struct Entry: Sendable {
        public let name: String
        public let actor: Actor
        public let date: Date
        public let before: InterviewState
        public var after: InterviewState
        public var typing: Int?

        public init(
            name: String, actor: Actor, date: Date, before: InterviewState, after: InterviewState, typing: Int? = nil
        ) {
            self.name = name
            self.actor = actor
            self.date = date
            self.before = before
            self.after = after
            self.typing = typing
        }
    }

    public struct History: Sendable {
        public var done: [Entry] = []
        public var undone: [Entry] = []

        public init(done: [Entry] = [], undone: [Entry] = []) {
            self.done = done
            self.undone = undone
        }
    }

    public enum Origin: Sendable, Equatable {
        case window, agent, undo, redo
    }

    public struct Move: Sendable, Equatable {
        public let id: UUID
        public let origin: Origin
        public let count: Int
    }

    public private(set) var histories: [UUID: History] = [:]
    public private(set) var last: Move?
    private var count = 0
    public static let limit = 500

    public init() {}

    public mutating func record(_ entry: Entry, of id: UUID, from origin: Origin) {
        var history = histories[id] ?? History()
        history.undone = []
        if let typing = entry.typing, let top = history.done.last, top.typing == typing {
            history.done[history.done.count - 1].after = entry.after
        } else {
            if !history.done.isEmpty { history.done[history.done.count - 1].typing = nil }
            history.done.append(entry)
            if history.done.count > Self.limit { history.done.removeFirst() }
        }
        histories[id] = history
        if entry.typing == nil { moved(id, origin) }
    }

    public mutating func closeTyping(_ id: UUID) {
        guard var history = histories[id], !history.done.isEmpty, history.done[history.done.count - 1].typing != nil
        else { return }
        history.done[history.done.count - 1].typing = nil
        histories[id] = history
    }

    public mutating func takeUndo(_ id: UUID) -> Entry? {
        histories[id]?.done.popLast()
    }

    public mutating func takeRedo(_ id: UUID) -> Entry? {
        histories[id]?.undone.popLast()
    }

    public mutating func undid(_ entry: Entry, of id: UUID) {
        var entry = entry
        entry.typing = nil
        histories[id, default: History()].undone.append(entry)
        moved(id, .undo)
    }

    public mutating func redid(_ entry: Entry, of id: UUID) {
        histories[id, default: History()].done.append(entry)
        moved(id, .redo)
    }

    public mutating func forget(_ id: UUID) {
        histories[id] = nil
    }

    private mutating func moved(_ id: UUID, _ origin: Origin) {
        count += 1
        last = Move(id: id, origin: origin, count: count)
    }
}
