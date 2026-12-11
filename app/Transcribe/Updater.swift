import AppKit
import CryptoKit
import SwiftUI
import Synchronization

struct Release: Sendable, Equatable {
    struct Archive: Sendable, Equatable {
        let url: URL
        let size: Int
        let sha256: String
    }

    let version: String
    let page: URL
    let archive: Archive?
}

func latestRelease() async throws -> Release? {
    struct Response: Decodable {
        struct Asset: Decodable {
            let name: String
            let size: Int
            let digest: String?
            let browserDownloadUrl: URL
        }

        let tagName: String
        let htmlUrl: URL
        let assets: [Asset]
    }
    let (data, response) = try await URLSession.shared.data(
        from: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200:
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Response.self, from: data)
        let archive = release.assets.first { $0.name == "Rigo.zip" }.flatMap { asset in
            asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }.map {
                Release.Archive(url: asset.browserDownloadUrl, size: asset.size, sha256: $0)
            }
        }
        return Release(version: String(release.tagName.trimmingPrefix("v")), page: release.htmlUrl, archive: archive)
    case 404: return nil
    case let status:
        throw URLError(
            .badServerResponse,
            userInfo: [
                NSLocalizedDescriptionKey: "GitHub returned an unexpected response (\(status.map(String.init) ?? "no status"))."
            ])
    }
}

@MainActor @Observable
final class Updater {
    static let shared = Updater()
    nonisolated static let automaticKey = "downloadUpdatesAutomatically"
    nonisolated static var automatic: Bool { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }
    private static let dismissedKey = "dismissedUpdate"

    enum State: Equatable {
        case unchecked
        case checking
        case current
        case checkFailed(String)
        case available(Release)
        case downloading(Release, progress: Double, relaunches: Bool)
        case ready(Release, app: URL)
        case failed(Release, String)
    }

    private(set) var state = State.unchecked
    private(set) var dismissed = UserDefaults.standard.string(forKey: dismissedKey)
    @ObservationIgnored private(set) var relaunching: URL?
    @ObservationIgnored private var projects: [URL] = []
    @ObservationIgnored private var reviewer: Reviewer?
    @ObservationIgnored private var task: Task<Void, Never>?

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    let canInstall: Bool = {
        let app = Bundle.main.bundleURL
        return !app.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }()

    var release: Release? {
        switch state {
        case .available(let release), .downloading(let release, _, _), .ready(let release, _), .failed(let release, _): release
        case .unchecked, .checking, .current, .checkFailed: nil
        }
    }

    var showsNotice: Bool {
        guard let release, release.version != dismissed else { return false }
        if case .downloading(_, _, relaunches: false) = state { return false }
        return true
    }

    func start() {
        Task {
            while true {
                await check()
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    func check() async {
        if case .downloading = state { return }
        let known = release
        if known == nil { state = .checking }
        let latest: Release?
        do {
            latest = try await latestRelease()
        } catch {
            if known == nil { state = .checkFailed(error.localizedDescription) }
            return
        }
        if case .downloading = state { return }
        guard let latest, latest.version.compare(version, options: .numeric) == .orderedDescending else {
            state = .current
            return
        }
        if latest == known { return }
        if let app = Self.staged(latest) {
            state = .ready(latest, app: app)
        } else {
            state = .available(latest)
            downloadIfAutomatic()
        }
    }

    func downloadIfAutomatic() {
        guard Self.automatic, canInstall, case .available(let release) = state, release.archive != nil else { return }
        download(release, relaunches: false)
    }

    func update() {
        guard let release else { return }
        guard canInstall, release.archive != nil else {
            NSWorkspace.shared.open(release.page)
            return
        }
        switch state {
        case .ready(_, let app):
            let transcribing = OpenProjects.shared.windows.values.filter { $0.transcriber.transcribing }
            guard AppDelegate.confirmStopping(Array(transcribing), relaunch: true) else { return }
            let open = Self.openProjects()
            reviewer = Reviewer { [self] reviewed in
                reviewer = nil
                guard reviewed else { return }
                projects = Array(Set(open + Self.openProjects()))
                relaunching = app
                NSApp.terminate(nil)
            }
            NSDocumentController.shared.reviewUnsavedDocuments(
                withAlertTitle: nil, cancellable: true, delegate: reviewer,
                didReviewAllSelector: #selector(Reviewer.documentController(_:didReviewAll:contextInfo:)), contextInfo: nil)
        case .downloading(let release, let progress, relaunches: false):
            state = .downloading(release, progress: progress, relaunches: true)
        case .available, .failed:
            download(release, relaunches: true)
        default:
            break
        }
    }

    func dismiss() {
        guard let release else { return }
        dismissed = release.version
        UserDefaults.standard.set(release.version, forKey: Self.dismissedKey)
    }

    func cancelDownload() {
        guard case .downloading(let release, _, relaunches: true) = state else { return }
        task?.cancel()
        state = .available(release)
    }

    func automaticChanged() {
        if Self.automatic {
            downloadIfAutomatic()
        } else if case .downloading(let release, _, relaunches: false) = state {
            task?.cancel()
            state = .available(release)
        }
    }

    private static func openProjects() -> [URL] {
        OpenProjects.shared.windows.values.filter { !$0.transcriber.windowClosed }.compactMap(\.url)
    }

    func install() throws {
        guard let app = relaunching, let release else { return }
        do {
            let beside = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: Bundle.main.bundleURL, create: true)
            defer { try? FileManager.default.removeItem(at: beside) }
            let copy = beside.appending(path: app.lastPathComponent)
            try FileManager.default.copyItem(at: app, to: copy)
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: copy)
            try? FileManager.default.removeItem(at: Self.folder)
        } catch {
            relaunching = nil
            state = .failed(release, error.localizedDescription)
            dismissed = nil
            throw error
        }
    }

    func relaunch() {
        guard relaunching != nil else { return }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [
            "-c",
            #"pid=$0; app=$1; shift; while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done; for f; do shift; [ -e "$f" ] && set -- "$@" "$f"; done; /usr/bin/open -a "$app" "$@" || exec /usr/bin/open -a "$app""#,
            String(getpid()), Bundle.main.bundlePath,
        ] + projects.map(\.path)
        try? process.run()
    }

    private func download(_ release: Release, relaunches: Bool) {
        task?.cancel()
        state = .downloading(release, progress: 0, relaunches: relaunches)
        task = Task {
            do {
                let app = try await Self.fetch(release) { progress in
                    Task { @MainActor in
                        guard !Task.isCancelled, case .downloading(release, _, let relaunches) = self.state else { return }
                        self.state = .downloading(release, progress: progress, relaunches: relaunches)
                    }
                }
                guard !Task.isCancelled, case .downloading(release, _, let relaunches) = state else { return }
                state = .ready(release, app: app)
                if relaunches { update() }
            } catch {
                guard !Task.isCancelled, case .downloading(release, _, let relaunches) = state else { return }
                state = relaunches ? .failed(release, error.localizedDescription) : .available(release)
            }
        }
    }

    private nonisolated static var folder: URL {
        URL.cachesDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "Rigo")/Update")
    }

    private nonisolated static func staged(_ release: Release) -> URL? {
        let app = folder.appending(path: "Rigo.app")
        let digest = try? String(contentsOf: folder.appending(path: "Rigo.sha256"), encoding: .utf8)
        let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version == release.version && digest != nil && digest == release.archive?.sha256 ? app : nil
    }

    private nonisolated static func fetch(_ release: Release, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let archive = release.archive else { throw UpdateError.noArchive }
        let fileManager = FileManager.default
        let work = folder.appending(path: UUID().uuidString)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }
        let zip = work.appending(path: "Rigo.zip")
        try await download(archive.url, to: zip, progress: progress)

        let data = try Data(contentsOf: zip)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == archive.size, digest == archive.sha256 else { throw UpdateError.damaged }
        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let unpacked = work.appending(path: "Rigo/Rigo.app")
        let bundle = Bundle(url: unpacked)
        guard bundle?.bundleIdentifier == Bundle.main.bundleIdentifier,
            bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.version
        else { throw UpdateError.damaged }
        try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", unpacked.path])

        try Task.checkCancellation()
        let app = folder.appending(path: "Rigo.app"), digestFile = folder.appending(path: "Rigo.sha256")
        try? fileManager.removeItem(at: digestFile)
        try? fileManager.removeItem(at: app)
        try fileManager.moveItem(at: unpacked, to: app)
        try archive.sha256.write(to: digestFile, atomically: true, encoding: .utf8)
        return app
    }

    private nonisolated static func download(
        _ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let box = Mutex<(task: URLSessionDownloadTask?, observation: NSKeyValueObservation?, cancelled: Bool)>((nil, nil, false))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                    let result = Result<Void, any Error> {
                        if let error { throw error }
                        guard let location, (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.damaged }
                        try FileManager.default.moveItem(at: location, to: destination)
                    }
                    continuation.resume(with: result)
                }
                let observation = task.progress.observe(\.fractionCompleted) { reported, _ in progress(reported.fractionCompleted) }
                let cancelled = box.withLock {
                    $0.task = task
                    $0.observation = observation
                    return $0.cancelled
                }
                if cancelled { task.cancel() }
                task.resume()
            }
        } onCancel: {
            box.withLock {
                $0.cancelled = true
                return $0.task
            }?.cancel()
        }
        box.withLock { $0.observation }?.invalidate()
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw UpdateError.damaged }
    }
}

private final class Reviewer: NSObject {
    private let reviewed: (Bool) -> Void

    init(reviewed: @escaping (Bool) -> Void) {
        self.reviewed = reviewed
    }

    @objc func documentController(_ controller: NSDocumentController, didReviewAll: Bool, contextInfo: UnsafeMutableRawPointer?) {
        reviewed(didReviewAll)
    }
}

enum UpdateError: LocalizedError {
    case noArchive
    case damaged

    var errorDescription: String? {
        switch self {
        case .noArchive: String(localized: "The release has no app to download.")
        case .damaged: String(localized: "The download is damaged. Try again.")
        }
    }
}

struct UpdateStatus: View {
    let updater: Updater

    var body: some View {
        switch updater.state {
        case .unchecked, .checking:
            Text("Checking for updates…")
        case .current:
            Text("Rigo \(updater.version) is up to date.")
        case .checkFailed(let message):
            Text("Couldn’t check for updates: \(message)")
        case .available(let release):
            Text("Rigo \(release.version) is available.")
        case .downloading(let release, _, _):
            Text("Downloading Rigo \(release.version)…")
        case .ready(let release, _):
            Text("Rigo \(release.version) is ready to install.")
        case .failed(let release, let message):
            Text("Couldn’t install Rigo \(release.version): \(message)")
        }
    }
}

struct UpdateActions: View {
    let updater: Updater
    var whatsNew = true

    var body: some View {
        HStack(spacing: Space.s) {
            if let release = updater.release {
                if whatsNew {
                    Link("What’s New", destination: release.page)
                    Spacer(minLength: Space.s)
                }
                if case .downloading(_, let progress, _) = updater.state {
                    ProgressView(value: progress)
                        .frame(width: 80)
                    Text(progress, format: .percent.precision(.fractionLength(0)).rounded(rule: .down))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36, alignment: .trailing)
                } else if updater.canInstall && release.archive != nil {
                    if case .failed = updater.state {
                        Button("Try Again") { updater.update() }
                    } else {
                        Button("Update and Relaunch") { updater.update() }
                    }
                } else {
                    Button("Download") { updater.update() }
                }
            }
        }
    }
}

struct UpdateNotice: View {
    var bottom: CGFloat = 0
    @Environment(\.appearsActive) private var active
    private let updater = Updater.shared

    var body: some View {
        if active, updater.showsNotice {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    UpdateStatus(updater: updater)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    UpdateCloseButton(updater: updater)
                }
                UpdateActions(updater: updater)
                    .controlSize(.small)
            }
            .padding(Space.l)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: .separatorColor)))
            .padding(Space.l)
            .padding(.bottom, bottom)
        }
    }
}

struct UpdateLine: View {
    @Environment(\.appearsActive) private var active
    private let updater = Updater.shared

    var body: some View {
        if active, updater.showsNotice {
            HStack(spacing: Space.s) {
                UpdateStatus(updater: updater)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                UpdateActions(updater: updater, whatsNew: false)
                UpdateCloseButton(updater: updater)
            }
            .controlSize(.small)
        }
    }
}

private struct UpdateCloseButton: View {
    let updater: Updater

    var body: some View {
        if case .downloading = updater.state {
            Button("Cancel") { updater.cancelDownload() }
                .buttonStyle(.accessoryBar)
        } else {
            Button { updater.dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(.accessoryBar)
                .foregroundStyle(.secondary)
                .help("Close")
                .accessibilityLabel("Close")
        }
    }
}
