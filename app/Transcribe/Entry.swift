import Foundation

/// The app's executable is also its command line: with a command as its first argument it runs that and exits, and
/// otherwise it starts the app. macOS starts the app with options, which begin with a dash, or none.
@main
enum Entry {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let first = arguments.first, !first.hasPrefix("-") || first == "--help" || first == "-h" else {
            TranscribeApp.main()
            return
        }
        // Run through a link, as Settings installs it, the executable finds the app's files only from its real place.
        if let path = Bundle.main.executablePath {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if real != path { execv(real, CommandLine.unsafeArgv) }
        }
        exit(CLI.run(arguments))
    }
}
