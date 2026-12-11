import AppKit
import Darwin
import TranscribeKit

extension Agent {
    static let socketPath = URL.applicationSupportDirectory.appending(path: "Rigo/agent.sock").path

    static func setting(_ name: String) -> String {
        switch name {
        case "cleanup": Transcriber.cleanup ? "on" : "off"
        case "smooth": Transcriber.smooth ? "on" : "off"
        default: String(Int(UserDefaults.standard.object(forKey: "resumeRewind") as? Double ?? 2))
        }
    }

    static func store(_ name: String, _ value: String) {
        switch name {
        case "cleanup": UserDefaults.standard.set(value == "on", forKey: Transcriber.cleanupKey)
        case "smooth": UserDefaults.standard.set(value == "on", forKey: Transcriber.smoothKey)
        default: if let number = Double(value) { UserDefaults.standard.set(number, forKey: "resumeRewind") }
        }
    }
}

/// The app's end of the socket: it answers on a thread of its own, and reads the windows on the main thread.
@MainActor
enum AgentServer {
    /// Whether the socket is this copy's of the app, and so its to remove.
    private static var listening = false

    static func start() {
        let path = Agent.socketPath
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Another copy of the app that answers keeps its socket.
        if case .connected(let fd) = Socket.connect(to: path) {
            close(fd)
            return
        }
        unlink(path)
        guard let fd = Socket.listen(at: path) else { return }
        listening = true
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                // Each on a thread of its own: opening a project waits for its window, and reading a recording may wait
                // for the user to let the app into a folder, while other commands go on.
                Thread.detachNewThread {
                    // A client that hung up, or sends or reads nothing for a while, gets no answer.
                    var timeout = timeval(tv_sec: 10, tv_usec: 0)
                    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    if let line = Socket.readLine(client) {
                        Socket.write((try? JSONEncoder().encode(reply(to: line))) ?? Data(), to: client)
                    }
                    close(client)
                }
            }
        }
    }

    nonisolated private static func reply(to line: Data) -> Agent.Reply {
        // The version first: a request of another version may not be read at all.
        struct Version: Decodable { var `protocol`: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: line) else {
            return Agent.Reply(error: "The app could not read the request.")
        }
        guard version.protocol == Agent.protocolVersion else {
            return Agent.Reply(error: """
                This copy of Rigo, at \(Bundle.main.bundlePath), speaks version \(Agent.protocolVersion) of the command \
                line's protocol, not \(version.protocol): run the command line of the copy that is running.
                """)
        }
        guard let request = try? JSONDecoder().decode(Agent.Request.self, from: line) else {
            return Agent.Reply(error: "The app could not read the request.")
        }
        func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
            DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
        }
        guard request.kind != .status else { return onMain { Agent.Reply(status: OpenProjects.shared.status()) } }
        if request.kind == .setting {
            guard let name = request.setting, let value = request.value,
                Agent.settings.contains(where: { $0.name == name && $0.values.contains(value) })
            else { return Agent.Reply(error: "There is no such setting or value.") }
            onMain {
                Agent.store(name, value)
                Task { await Transcriber.removeSwitchedOffModels() }
            }
            return Agent.Reply()
        }
        guard let path = request.path else { return Agent.Reply(error: "The request names no project.") }
        if request.kind == .snapshot { return onMain { OpenProjects.shared.snapshot(of: path) } }
        // A history lives in a project's window while it is open; opening one gives an empty one.
        if request.kind == .history || request.kind == .undo, onMain({ OpenProjects.shared.window(of: path) == nil }) {
            return Agent.Reply(error: """
                The project is not open in the app, so its interviews have no history: a project's window keeps the \
                history of its changes while it is open.
                """)
        }

        // The window registers once SwiftUI shows it.
        let deadline = DispatchTime.now() + .seconds(20)
        var project: Agent.ProjectStatus?
        while project == nil {
            switch onMain({ OpenProjects.shared.openOrWait(path, shows: request.kind == .open) }) {
            case .failed(let failure): return Agent.Reply(error: failure.message)
            case .open(let opened): project = opened
            case .waiting(let semaphore):
                if semaphore.wait(timeout: deadline) == .timedOut {
                    onMain { OpenProjects.shared.stopOpening(path) }
                    return Agent.Reply(error: """
                        The project's window did not open within 20 seconds. macOS may be asking the user whether \
                        Rigo may read its folder; once they answered, run the command again.
                        """)
                }
            }
        }
        switch request.kind {
        case .add:
            var recordings: [Recording] = []
            var unreadable: [String] = []
            // Here rather than on the main thread: macOS may first ask the user whether the app may read the folder.
            for file in request.recordings ?? [] {
                if let recording = Recording(reading: URL(fileURLWithPath: file)) { recordings.append(recording) } else { unreadable.append(file) }
            }
            switch onMain({ OpenProjects.shared.add(recordings, to: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let added): return Agent.Reply(project: added.project, added: added.ids, unreadable: unreadable)
            }
        case .retry:
            switch onMain({ OpenProjects.shared.retry(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        case .smooth:
            switch onMain({ OpenProjects.shared.smooth(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        case .change:
            guard let change = request.change else { return Agent.Reply(error: "The request has no change.") }
            if request.fixLater == true, let language = onMain({ OpenProjects.shared.spellLanguage(of: request.interview, in: path) }) {
                let done = DispatchSemaphore(value: 0)
                Task { @MainActor in
                    await NSSpellChecker.shared.warmWords(of: language)
                    done.signal()
                }
                done.wait()
            }
            let result = onMain {
                OpenProjects.shared.change(
                    change, of: request.interview, in: path, dryRun: request.dryRun ?? false, fixLater: request.fixLater ?? false)
            }
            switch result {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let changed): return Agent.Reply(changed: changed)
            }
        case .undo:
            switch onMain({ OpenProjects.shared.undo(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let changed): return Agent.Reply(changed: changed)
            }
        case .history:
            switch onMain({ OpenProjects.shared.history(of: request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let steps): return Agent.Reply(history: steps)
            }
        case .remove:
            switch onMain({ OpenProjects.shared.remove(request.interview, in: path, force: request.force ?? false) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let removed): return Agent.Reply(project: removed.project, trashed: removed.trashed)
            }
        case .open where request.interview != nil:
            switch onMain({ OpenProjects.shared.show(request.interview, words: request.words, mark: request.mark, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        default:
            return Agent.Reply(project: project)
        }
    }

    /// Removes the socket when the app quits, so the command line knows at once that it is not running.
    static func stop() {
        if listening { unlink(Agent.socketPath) }
    }
}

/// The `rigo` command on the PATH, which the user installs in Settings: a link in /usr/local/bin to the app's
/// executable, which `Entry` follows back into the app.
@MainActor
enum AgentCommand {
    static let link = "/usr/local/bin/rigo"
    private static let folder = "/usr/local/bin"
    /// The command under the app's earlier name, Transcribe, which installing `rigo` replaces.
    private static let oldLink = "/usr/local/bin/transcribe"

    /// Where `oldLink` points, when it is a link to a copy of Transcribe.
    private static var oldLinkDestination: String? {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: oldLink),
            destination.hasSuffix(".app/Contents/MacOS/Transcribe")
        else { return nil }
        return destination
    }

    enum State: Equatable {
        case notInstalled
        case installed
        /// A link to another copy of the app, at this path; it may have moved since.
        case otherCopy(String)
        /// Another program has the name, which the app leaves alone.
        case taken
        /// macOS runs the app from a temporary place until it is moved, so a link to it would not last.
        case translocated
    }

    static var state: State {
        if Bundle.main.bundlePath.contains("/AppTranslocation/") { return .translocated }
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else {
            return FileManager.default.fileExists(atPath: link) ? .taken : .notInstalled
        }
        let target = URL(fileURLWithPath: destination, relativeTo: URL(fileURLWithPath: folder, isDirectory: true))
        guard target.path.hasSuffix(".app/Contents/MacOS/Rigo") else { return .taken }
        if target.canonicalPath == Bundle.main.executableURL!.canonicalPath { return .installed }
        return .otherCopy(target.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)
    }

    /// Links the command to this copy of the app, in place of a link to another copy. macOS asks for the user's
    /// password when the folder needs it; nothing happens when they cancel.
    static func install() throws {
        // Settings may show an older state: a program that took the name since stays.
        switch state {
        case .notInstalled, .otherCopy: break
        default: return
        }
        let executable = Bundle.main.executableURL!.path
        let old = oldLinkDestination
        if FileManager.default.isWritableFile(atPath: folder) {
            if case .otherCopy = state { try FileManager.default.removeItem(atPath: link) }
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: executable)
            if old != nil { try FileManager.default.removeItem(atPath: oldLink) }
        } else {
            let seen = unchanged(try? FileManager.default.destinationOfSymbolicLink(atPath: link))
            let removeOld = old.map { "; if [ \"$(readlink \(quoted(oldLink)))\" = \(quoted($0)) ]; then rm -f \(quoted(oldLink)); fi" } ?? ""
            try asAdministrator(
                "mkdir -p \(quoted(folder)) && if \(seen); then ln -sfn \(quoted(executable)) \(quoted(link)); fi\(removeOld)")
        }
    }

    static func remove() throws {
        guard state == .installed, let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return }
        if FileManager.default.isWritableFile(atPath: folder) {
            try FileManager.default.removeItem(atPath: link)
        } else {
            try asAdministrator("if \(unchanged(destination)); then rm -f \(quoted(link)); fi")
        }
    }

    /// A shell test that the command's name is as the app saw it before macOS asked for the password, which the user
    /// may take their time over: a link to `destination`, or nothing when nil.
    private static func unchanged(_ destination: String?) -> String {
        destination.map { "[ \"$(readlink \(quoted(link)))\" = \(quoted($0)) ]" }
            ?? "[ ! -e \(quoted(link)) ] && [ ! -L \(quoted(link)) ]"
    }

    /// At launch, when that needs no password: after the app moved, a link left pointing at its old place points at
    /// it again, and the `transcribe` command of Transcribe becomes `rigo`.
    static func repair() {
        guard FileManager.default.isWritableFile(atPath: folder) else { return }
        switch state {
        case .otherCopy(let app) where !FileManager.default.fileExists(atPath: app): try? install()
        case .notInstalled where oldLinkDestination != nil: try? install()
        default: break
        }
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static func asAdministrator(_ command: String) throws {
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(literal)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error, error[NSAppleScript.errorNumber] as? Int != userCanceledErr else { return }
        throw Failure(errorDescription: error[NSAppleScript.errorMessage] as? String)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A Unix socket, at the level of file descriptors.
enum Socket {
    enum Connection {
        case connected(Int32)
        /// Nothing listens: the app is not running.
        case absent
        /// The system refused, most likely an agent's sandbox, with the error number.
        case refused(Int32)
    }

    static func connect(to path: String) -> Connection {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .refused(errno) }
        ignoreHangUps(fd)
        guard var address = address(of: path) else {
            close(fd)
            return .refused(ENAMETOOLONG)
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let error = errno
            close(fd)
            return error == ENOENT || error == ECONNREFUSED ? .absent : .refused(error)
        }
        return .connected(fd)
    }

    static func listen(at path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var address = address(of: path) else { return nil }
        // The sockets it accepts inherit this, even one whose client hung up before it was accepted.
        ignoreHangUps(fd)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, SOMAXCONN) == 0 else {
            close(fd)
            return nil
        }
        // Only this user may talk to the app.
        guard chmod(path, 0o600) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Writing to a socket whose other end hung up then fails instead of ending the process with SIGPIPE.
    static func ignoreHangUps(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Nil when the path does not fit a socket address.
    private static func address(of path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        return address
    }

    static func readLine(_ fd: Int32) -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            if byte == 10 { return line }
            line.append(byte)
        }
        return line.isEmpty ? nil : line
    }

    static func readAll(_ fd: Int32) -> Data {
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return out }
            out.append(contentsOf: chunk[0..<n])
        }
    }

    static func write(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }
}
