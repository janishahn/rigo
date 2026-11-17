import AppKit
import Darwin
import TranscribeKit

/// What the command line (`CLI`) and the running app say to each other: one request per connection to a Unix socket,
/// as a line of JSON, and one reply. The app answers what its windows show; the command line does the rest itself.
enum Agent {
    /// Raised when a request or reply changes, so a command line of one version does not misread an app of another.
    static let protocolVersion = 1
    static let socketPath = URL.applicationSupportDirectory.appending(path: "Transcribe/agent.sock").path

    struct Request: Codable {
        enum Kind: String, Codable { case status, snapshot }
        var `protocol` = Agent.protocolVersion
        var kind: Kind
        /// For a snapshot: the project file, as `URL.canonicalPath`.
        var path: String?
    }

    struct Reply: Codable {
        var `protocol` = Agent.protocolVersion
        var status: AppStatus?
        /// For a snapshot: the project as its window has it, or nil when no window has it open.
        var snapshot: Snapshot?
        var error: String?
    }

    /// What the app shows.
    struct AppStatus: Codable {
        var version: String
        var app: String
        var pid: Int32
        /// Whether the app is in front, where the user sees it.
        var active: Bool
        var startWindow: Bool
        /// The text of a dialog that blocks the whole app until it is answered.
        var dialog: [String]?
        var projects: [ProjectStatus]
    }

    struct ProjectStatus: Codable {
        /// Nil for a project never saved.
        var path: String?
        var name: String
        var edited: Bool?
        /// Whether its window is the one the user works in.
        var front: Bool?
        var minimized: Bool?
        /// "overview", "transcript" or "progress".
        var shows: String
        var interview: InterviewStatus?
        /// "review" or "dictionary", when the panel on the right is open.
        var panel: String?
        /// What a sheet over the window shows, until it is answered.
        var sheet: [String]?
        var interviews: [InterviewStatus]
    }

    struct InterviewStatus: Codable {
        var id: String
        var title: String
        /// "waiting", "working", "failed" or "transcribed".
        var state: String
        /// The line under its name in the sidebar, as the user reads it.
        var sidebar: String
    }

    /// A project's contents as a window has them, with what was typed last.
    struct Snapshot: Codable {
        var interviews: [Interview]
        var appliesClearMatches: Bool
        var transcripts: [String: Transcript]
        var edited: Bool?
    }
}

extension URL {
    /// The one form of a file's path that the app and the command line compare: absolute, links resolved, and
    /// `/tmp` as `/private/tmp`.
    var canonicalPath: String {
        let resolved = standardizedFileURL.resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? resolved.path
    }
}

/// The project windows that are open, for the command line. Each window registers itself.
@MainActor
final class OpenProjects {
    static let shared = OpenProjects()

    struct Window {
        let url: URL?
        let document: ProjectDocument
        let transcriber: Transcriber
        /// What the window shows: the sidebar's selection, the panel on the right if it is open, and whether the
        /// export sheet is.
        let view: @MainActor () -> (selection: SidebarItem?, panel: InspectorTab?, exporting: Bool)
        /// Stores what was typed last into the document, as before saving.
        let storeEdits: @MainActor () -> Void
    }

    var windows: [UUID: Window] = [:]

    func reply(to request: Agent.Request) -> Agent.Reply {
        guard request.protocol == Agent.protocolVersion else {
            return Agent.Reply(error: "This app speaks version \(Agent.protocolVersion) of the protocol, not \(request.protocol).")
        }
        switch request.kind {
        case .status:
            return Agent.Reply(status: status())
        case .snapshot:
            guard let path = request.path,
                let window = windows.values.first(where: { $0.url?.canonicalPath == path })
            else { return Agent.Reply() }
            window.storeEdits()
            let project = window.document.project
            return Agent.Reply(snapshot: Agent.Snapshot(
                interviews: project.interviews, appliesClearMatches: project.appliesClearMatches,
                transcripts: Dictionary(uniqueKeysWithValues: project.transcripts.map { ($0.uuidString, $1) }),
                edited: document(of: window)?.isDocumentEdited))
        }
    }

    private func status() -> Agent.AppStatus {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let start = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(StartView.id) == true && $0.isVisible }
        let projects = windows.values.map { window in
            let shown = window.view()
            let nsWindow = document(of: window)?.windowControllers.first?.window
            let rows = window.document.project.interviews.map { interview in
                let row = InterviewRow(document: window.document, interview: interview, transcriber: window.transcriber)
                let state =
                    window.transcriber.failures[interview.id] != nil ? "failed"
                    : window.transcriber.job(interview.id) != nil ? "working"
                    : interview.queued != nil ? "waiting" : "transcribed"
                return Agent.InterviewStatus(
                    id: interview.id.uuidString, title: interview.title, state: state, sidebar: row.state.text)
            }
            var shows = "overview"
            var selected: Agent.InterviewStatus?
            if case .interview(let id) = shown.selection, let row = rows.first(where: { $0.id == id.uuidString }) {
                selected = row
                let interview = window.document.project.interviews.first { $0.id == id }
                shows = interview?.queued != nil || window.transcriber.finished.contains(id) ? "progress" : "transcript"
            }
            var sheet = nsWindow?.attachedSheet.map(texts)
            if shown.exporting, sheet?.isEmpty ?? true { sheet = ["Export"] }
            return Agent.ProjectStatus(
                path: window.url?.canonicalPath,
                name: window.url?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled"),
                edited: document(of: window)?.isDocumentEdited, front: nsWindow?.isKeyWindow,
                minimized: nsWindow?.isMiniaturized, shows: shows, interview: selected,
                panel: shown.panel.map { $0 == .review ? "review" : "dictionary" }, sheet: sheet, interviews: rows)
        }
        return Agent.AppStatus(
            version: version, app: Bundle.main.bundlePath, pid: getpid(), active: NSApp.isActive, startWindow: start,
            dialog: NSApp.modalWindow.map(texts),
            projects: projects.sorted { ($0.path ?? "") < ($1.path ?? "") })
    }

    /// The AppKit document of a window, found by its file; an untitled one only while it is the only one.
    private func document(of window: Window) -> NSDocument? {
        let documents = NSDocumentController.shared.documents
        if let url = window.url { return documents.first { $0.fileURL?.canonicalPath == url.canonicalPath } }
        let untitled = documents.filter { $0.fileURL == nil }
        return untitled.count == 1 && windows.values.filter({ $0.url == nil }).count == 1 ? untitled.first : nil
    }

    /// What a dialog or sheet says: an open or save panel by its kind, else the texts of its labels and buttons.
    private func texts(of window: NSWindow) -> [String] {
        if window is NSOpenPanel { return ["Open panel", (window as! NSOpenPanel).message].filter { !$0.isEmpty } }
        if window is NSSavePanel { return ["Save panel", (window as! NSSavePanel).message].filter { !$0.isEmpty } }
        var out: [String] = []
        func collect(_ view: NSView) {
            if let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty { out.append(field.stringValue) }
            if let button = view as? NSButton, !button.title.isEmpty, button.bezelStyle != .disclosure {
                out.append("[\(button.title)]")
            }
            view.subviews.forEach(collect)
        }
        window.contentView.map(collect)
        return out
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
                let reply: Agent.Reply
                if let line = Socket.readLine(client), let request = try? JSONDecoder().decode(Agent.Request.self, from: line) {
                    reply = DispatchQueue.main.sync { MainActor.assumeIsolated { OpenProjects.shared.reply(to: request) } }
                } else {
                    reply = Agent.Reply(error: "The app could not read the request.")
                }
                Socket.write((try? JSONEncoder().encode(reply)) ?? Data(), to: client)
                close(client)
            }
        }
    }

    /// Removes the socket when the app quits, so the command line knows at once that it is not running.
    static func stop() {
        if listening { unlink(Agent.socketPath) }
    }
}

/// The `transcribe` command on the PATH, which the user installs in Settings: a link in /usr/local/bin to the app's
/// executable, which `Entry` follows back into the app.
@MainActor
enum AgentCommand {
    static let link = "/usr/local/bin/transcribe"
    private static let folder = "/usr/local/bin"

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
        guard target.path.hasSuffix(".app/Contents/MacOS/Transcribe") else { return .taken }
        if target.canonicalPath == Bundle.main.executableURL!.canonicalPath { return .installed }
        return .otherCopy(target.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)
    }

    /// Links the command to this copy of the app, in place of a link to another copy. macOS asks for the user's
    /// password when the folder needs it; nothing happens when they cancel.
    static func install() throws {
        let executable = Bundle.main.executableURL!.path
        if FileManager.default.isWritableFile(atPath: folder) {
            if case .otherCopy = state { try FileManager.default.removeItem(atPath: link) }
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: executable)
        } else {
            try asAdministrator("mkdir -p \(quoted(folder)) && ln -sfn \(quoted(executable)) \(quoted(link))")
        }
    }

    static func remove() throws {
        if FileManager.default.isWritableFile(atPath: folder) {
            try FileManager.default.removeItem(atPath: link)
        } else {
            try asAdministrator("rm -f \(quoted(link))")
        }
    }

    /// At launch: after the app moved, a link left pointing at its old place points at it again, when that needs no
    /// password.
    static func repair() {
        guard case .otherCopy(let app) = state, !FileManager.default.fileExists(atPath: app),
            FileManager.default.isWritableFile(atPath: folder)
        else { return }
        try? install()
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
        chmod(path, 0o600)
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
