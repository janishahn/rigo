import AppKit
import Foundation
import Synchronization
import TranscribeKit

extension CLI {
    // MARK: Changing projects, in the app

    static func file(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    static func existingProject(_ path: String) throws -> URL {
        let url = file(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.notFound("There is no project at \(path).") }
        return url
    }

    /// Changes go to projects only: the app cannot save them in a transcript from an earlier version.
    static func refuseOldTranscript(_ url: URL) throws {
        guard url.pathExtension == "transcript" else { return }
        throw Failure(
            code: 1,
            message: "\(url.lastPathComponent) is a transcript from an earlier version, which the app cannot save changes in. "
                + "Ask the user to open it and save it as a project with File > Save As….")
    }

    static func timeout(of invocation: Invocation) throws -> Double? {
        guard let given = invocation.values["--timeout"] else { return nil }
        guard let seconds = Double(given), seconds >= 0 else { throw Failure.usage("--timeout is a number of seconds, not “\(given)”.") }
        return seconds
    }

    static func createProject(_ invocation: Invocation) throws {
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

    static func openProject(_ invocation: Invocation) throws {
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

    static func add(_ invocation: Invocation) throws {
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

    static func waitForProject(_ invocation: Invocation) throws {
        let url = try existingProject(invocation.arguments[0])
        try report(waitFor(url, interviews: nil, timeout: timeout(of: invocation)), of: url, json: invocation.json)
    }

    static func retry(_ invocation: Invocation) throws {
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
    static func waitFor(_ url: URL, interviews ids: Set<String>?, timeout: Double?) throws -> [Agent.InterviewStatus] {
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
                            : file.transcripts[interview.id].map { ProgressDetail.length($0.duration) } ?? "",
                        toCheck: interview.queued != nil ? nil : file.transcripts[interview.id]?.review.filter(\.mark.needsCheck).count)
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
                let step = interview.sidebar
                if let last = said[interview.id], last.step == step, Date.now.timeIntervalSince(last.at) < 30 { continue }
                said[interview.id] = (step, .now)
                FileHandle.standardError.write(Data("“\(interview.title)”: \(sidebar(interview))\n".utf8))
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

    /// An interview's row in the sidebar in words: its line, the step's percent and the words left to check.
    static func sidebar(_ interview: Agent.InterviewStatus) -> String {
        "“\(interview.sidebar)”" + (interview.percent.map { " at \($0)" } ?? "")
            + (interview.toCheck.map { ", \($0) words to check" } ?? "")
    }

    /// Prints interviews as the sidebar shows them; fails when one failed or a file could not be read.
    static func report(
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
                print("- \(interview.title) (\(interview.id)): \(interview.state), \(sidebar(interview))")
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

}
