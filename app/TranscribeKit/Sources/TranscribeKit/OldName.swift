import Foundation

public enum OldName {
    public static func moveFolder(in support: URL = .applicationSupportDirectory) {
        let new = support.appending(path: "Rigo")
        guard !FileManager.default.fileExists(atPath: new.path(percentEncoded: false)),
            (try? FileManager.default.moveItem(at: support.appending(path: "Transcribe"), to: new)) != nil
        else { return }
        try? FileManager.default.removeItem(at: new.appending(path: "agent.sock"))
    }

    public static func copySettings(to domain: String, from old: String = "io.github.janishahn.Transcribe") {
        let defaults = UserDefaults.standard
        guard defaults.persistentDomain(forName: domain)?.isEmpty ?? true, let settings = defaults.persistentDomain(forName: old)
        else { return }
        defaults.setPersistentDomain(settings, forName: domain)
    }
}
