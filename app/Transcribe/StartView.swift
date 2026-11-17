import AppKit
import SwiftUI

/// The window the app opens with when no project is open: recordings dropped on it start a new project, and the
/// projects opened last are a click away.
struct StartView: View {
    static let id = "start"

    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument
    @State private var recents: [URL] = []
    @State private var choosing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                Text("Transcribe")
                    .font(.title2.weight(.semibold))
            }
            .padding(.bottom, 20)
            DropZone(
                title: "Drop recordings here",
                detail: "A new project starts with them. Or [choose files…](transcribe:choose)",
                doodle: true, choose: { choosing = true }, drop: start)
                .frame(height: recents.isEmpty ? 260 : 190)
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent Projects")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10)
                        .padding(.bottom, 4)
                    ForEach(recents, id: \.self) { url in
                        RecentRow(url: url) { open(url) }
                    }
                }
                .padding(.top, 22)
            }
            HStack {
                Button("Open Project…") { NSDocumentController.shared.openDocument(nil) }
                    .buttonStyle(.link)
                Spacer()
                if recents.isEmpty {
                    Text("Transcription runs on this Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 14)
        }
        .padding(EdgeInsets(top: 40, leading: 40, bottom: 28, trailing: 40))
        .frame(width: 640)
        .background(Color(nsColor: Palette.paper))
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audiovisualContent], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { start(urls) }
        }
        .onAppear {
            recents = Array(
                NSDocumentController.shared.recentDocumentURLs
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                    .prefix(3))
        }
    }

    /// A new project that adds the recordings when its window opens.
    private func start(_ urls: [URL]) {
        newDocument { ProjectDocument(adding: urls) }
    }

    private func open(_ url: URL) {
        Task {
            do {
                try await openDocument(at: url)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

/// A project opened lately: its name and folder, and when it last changed.
private struct RecentRow: View {
    let url: URL
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 20, height: 20)
                (Text(url.deletingPathExtension().lastPathComponent).fontWeight(.semibold)
                    + Text("  " + (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    Text(modified, format: .relative(presentation: .named))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
