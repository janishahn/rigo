import AppKit
import SwiftUI

struct StartView: View {
    static let id = "start"

    @Environment(\.newDocument) private var newDocument
    @Environment(\.openDocument) private var openDocument
    @State private var choosing = false

    private var transcribing: [(key: UUID, value: OpenProjects.Window)] {
        OpenProjects.shared.windows.filter { $0.value.transcriber.windowClosed }.sorted { $0.value.name < $1.value.name }
    }

    private var recents: [URL] {
        let open = Set(OpenProjects.shared.windows.values.compactMap { $0.url?.canonicalPath })
        return Array(
            NSDocumentController.shared.recentDocumentURLs
                .filter { !open.contains($0.canonicalPath) && FileManager.default.fileExists(atPath: $0.path) }
                .prefix(3))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.row) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                Text("Rigo")
                    .font(.title2.weight(.semibold))
            }
            .padding(.bottom, Space.xl)
            DropZone(
                title: "Drop recordings here",
                detail: "Or [choose files…](transcribe:choose)",
                choose: { choosing = true }, drop: start)
                .frame(height: recents.isEmpty && transcribing.isEmpty ? 260 : 190)
            if !transcribing.isEmpty {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Still transcribing")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, Space.xs)
                    ForEach(transcribing, id: \.key) { project in
                        TranscribingRow(project: project.value)
                    }
                    .padding(.horizontal, -Space.row)
                }
                .padding(.top, Space.xxl)
            }
            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Recent projects")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, Space.xs)
                    ForEach(recents, id: \.self) { url in
                        RecentRow(url: url) { open(url) }
                    }
                    .padding(.horizontal, -Space.row)
                }
                .padding(.top, Space.xxl)
            }
            HStack {
                Button("Open Project…") { NSDocumentController.shared.openDocument(nil) }
                    .buttonStyle(.link)
                Spacer(minLength: Space.m)
                UpdateLine()
            }
            .frame(height: 22)
            .padding(.top, Space.m)
        }
        .padding(EdgeInsets(top: Space.page, leading: Space.page, bottom: Space.xxl, trailing: Space.page))
        .frame(width: 640)
        .background(Color(nsColor: Palette.paper))
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audiovisualContent], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { start(urls) }
        }
    }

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

private struct TranscribingRow: View {
    let project: OpenProjects.Window
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Space.row) {
            Button(action: project.show) {
                HStack(spacing: Space.row) {
                    Image(nsImage: NSWorkspace.shared.icon(for: .rigoProject))
                        .resizable()
                        .frame(width: 20, height: 20)
                    let row = row
                    Text(project.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(row?.line ?? "")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: Space.m)
                    if let percent = row?.percent {
                        Text(percent)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Stop", action: project.close)
                .controlSize(.small)
                .help("Closes the project; the rest resumes when you reopen it.")
        }
        .padding(.horizontal, Space.row)
        .padding(.vertical, Space.xs)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovering = $0 }
    }

    private var row: InterviewRow? {
        let interviews = project.document.project.interviews
        guard let interview = interviews.first(where: { project.transcriber.job($0.id) != nil })
            ?? interviews.filter({ $0.queued != nil }).min(by: { $0.added < $1.added })
        else { return nil }
        return InterviewRow(document: project.document, interview: interview, transcriber: project.transcriber)
    }
}

private struct RecentRow: View {
    let url: URL
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: Space.row) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 20, height: 20)
                let folder = Text("  " + (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("\(Text(url.deletingPathExtension().lastPathComponent).fontWeight(.semibold))\(folder)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Space.m)
                if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    Text(modified, format: .relative(presentation: .named))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Space.row)
            .padding(.vertical, Space.xs)
            .contentShape(Rectangle())
            .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
