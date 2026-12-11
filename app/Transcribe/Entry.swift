import Foundation
import TranscribeKit

@main
enum Entry {
    @MainActor static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let command = arguments.first.map { !$0.hasPrefix("-") || $0 == "--help" || $0 == "-h" } ?? false
        if command, let path = Bundle.main.executablePath {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if real != path { execv(real, CommandLine.unsafeArgv) }
        }
        OldName.moveFolder()
        OldName.copySettings(to: Bundle.main.bundleIdentifier!)
        guard command else {
            TranscribeApp.main()
            return
        }
        exit(CLI.run(arguments))
    }
}
