import Foundation

/// Rigo was called Transcribe before it went public, with the bundle identifier `io.github.janishahn.Transcribe`. The
/// first time Rigo runs, it takes over what Transcribe kept, each only while Rigo has none of its own.
public enum OldName {
    /// Moves Transcribe's folder in Application Support, with the models, to Rigo's, and removes the socket that came
    /// along: a Transcribe that still runs answers on it, and Rigo would take it for another copy of itself.
    public static func moveFolder(in support: URL = .applicationSupportDirectory) {
        let new = support.appending(path: "Rigo")
        guard !FileManager.default.fileExists(atPath: new.path(percentEncoded: false)),
            (try? FileManager.default.moveItem(at: support.appending(path: "Transcribe"), to: new)) != nil
        else { return }
        try? FileManager.default.removeItem(at: new.appending(path: "agent.sock"))
    }

    /// Copies Transcribe's settings, among them where the user left off in each transcript, to `domain`.
    public static func copySettings(to domain: String, from old: String = "io.github.janishahn.Transcribe") {
        let defaults = UserDefaults.standard
        guard defaults.persistentDomain(forName: domain)?.isEmpty ?? true, let settings = defaults.persistentDomain(forName: old)
        else { return }
        defaults.setPersistentDomain(settings, forName: domain)
    }
}
