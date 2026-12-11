import Foundation

public enum CLIParser {
    public struct Failure: Error, Sendable, Equatable {
        public var code: Int32
        public var message: String

        public static func usage(_ message: String) -> Failure { Failure(code: 2, message: message) }
        public static func notFound(_ message: String) -> Failure { Failure(code: 3, message: message) }

        public init(code: Int32, message: String) {
            self.code = code
            self.message = message
        }

        public init(_ place: Transcript.PlaceError) {
            self.init(code: place.kind == .usage ? 2 : 3, message: place.message)
        }
    }

    public static let exitCodes: [(code: Int32, meaning: String)] = [
        (0, "Done."),
        (1, "Failed; the message says why."),
        (2, "Used wrongly: an unknown command, option or value, or a name that fits more than one interview or speaker."),
        (3, "Not found: the project, the interview, or its transcript."),
        (4, "The app could not be reached or started, most likely because the agent's sandbox blocks its socket; the message says what to allow."),
        (5, "The wait ended before the transcriptions did; they go on in the app."),
    ]

    public static let colorNames = ["terracotta", "moss", "plum", "teal", "rose", "olive"]

    public struct Option: Sendable, Equatable {
        public let name: String
        public let value: String?
        public let summary: String

        public init(name: String, value: String?, summary: String) {
            self.name = name
            self.value = value
            self.summary = summary
        }
    }

    public struct CommandSpec: Sendable, Equatable {
        public let name: String
        public let arguments: [String]
        public let options: [Option]
        public let summary: String

        public init(name: String, arguments: [String], options: [Option], summary: String) {
            self.name = name
            self.arguments = arguments
            self.options = options
            self.summary = summary
        }

        public var usage: String {
            ([name] + arguments.map { $0.hasSuffix("...") ? "<\($0.dropLast(3))>..." : "<\($0)>" }
                + options.map { option in option.value.map { "[\(option.name) <\($0)>]" } ?? "[\(option.name)]" })
                .joined(separator: " ")
        }
    }

    public struct Invocation: Sendable, Equatable {
        public var arguments: [String]
        public var values: [String: String]
        public var flags: Set<String>
        public var json: Bool { flags.contains("--json") }

        public init(arguments: [String] = [], values: [String: String] = [:], flags: Set<String> = []) {
            self.arguments = arguments
            self.values = values
            self.flags = flags
        }
    }

    public static func match<T>(_ arguments: [String], in commands: [T], name: (T) -> String) -> T? {
        let words = arguments.prefix { !$0.hasPrefix("-") }
        return commands.filter { words.starts(with: name($0).split(separator: " ").map(String.init)) }
            .max { name($0).count < name($1).count }
    }

    public static func parse(_ arguments: [String], for spec: CommandSpec) throws -> Invocation {
        var invocation = Invocation()
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("--") else {
                invocation.arguments.append(argument)
                continue
            }
            guard let option = spec.options.first(where: { $0.name == argument }) else {
                throw Failure.usage("`\(spec.name)` has no option \(argument). Usage: rigo \(spec.usage)")
            }
            if let value = option.value {
                guard let given = rest.popFirst() else { throw Failure.usage("\(argument) needs a value: \(value).") }
                invocation.values[argument] = given
            } else {
                invocation.flags.insert(argument)
            }
        }
        let count = invocation.arguments.count, expected = spec.arguments.count
        guard spec.arguments.last?.hasSuffix("...") == true ? count >= expected : count == expected else {
            throw Failure.usage("Usage: rigo \(spec.usage)")
        }
        return invocation
    }

    public static func interview(_ name: String, in project: Project) throws -> Interview {
        let interviews = project.interviews
        let byID = interviews.filter { $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame }
        let byExactTitle = interviews.filter { $0.title == name }
        let byTitle = interviews.filter { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
        let byPrefix = name.count >= 4 ? interviews.filter { $0.id.uuidString.lowercased().hasPrefix(name.lowercased()) } : []
        let found = !byID.isEmpty ? byID : !byExactTitle.isEmpty ? byExactTitle : !byTitle.isEmpty ? byTitle : byPrefix
        guard let first = found.first else {
            throw Failure.notFound(
                "No interview “\(name)”. The project has: " + interviews.map { "“\($0.title)” (\($0.id.uuidString))" }.joined(separator: ", "))
        }
        guard found.count == 1 else {
            throw Failure.usage("“\(name)” fits several interviews; use an id: " + found.map { "\($0.id.uuidString) “\($0.title)”" }.joined(separator: ", "))
        }
        return first
    }

    public static func transcript(of interview: Interview, in project: Project) throws -> Transcript {
        guard let transcript = project.transcripts[interview.id] else {
            throw Failure.notFound("“\(interview.title)” has no transcript yet: it is waiting to be transcribed.")
        }
        return transcript
    }
}
