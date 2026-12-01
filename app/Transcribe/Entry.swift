import Foundation
import TranscribeKit

/// The app's executable is also its command line: with a command as its first argument it runs that and exits, and
/// otherwise it starts the app. macOS starts the app with options, which begin with a dash, or none.
@main
enum Entry {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first.map { !$0.hasPrefix("-") || $0 == "--help" || $0 == "-h" } ?? false
        // Run through a link, as Settings installs it, the executable finds the app's files only from its real place.
        if command, let path = Bundle.main.executablePath {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if real != path { execv(real, CommandLine.unsafeArgv) }
        }
        // Before anything reads them, what the app kept under its earlier name, Transcribe.
        OldName.moveFolder()
        OldName.copySettings(to: Bundle.main.bundleIdentifier!)
        guard command else {
            TranscribeApp.main()
            return
        }
        exit(CLI.run(arguments))
    }
}
