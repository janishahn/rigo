import SwiftUI
import TranscribeKit
import UniformTypeIdentifiers

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var document: ProjectDocument
    let transcriber: Transcriber
    let name: String
    @Binding var selection: SidebarItem?
    let query: String
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    let add: () -> Void
    let remove: (Interview) -> Void
    let rename: (UUID) -> Void

    var body: some View {
        if query.count >= Transcript.shortestSearch {
            SearchResults(document: document, query: query, reveal: reveal)
        } else {
            interviews
        }
    }

    private var interviews: some View {
        List(selection: $selection) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(name).font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, Space.xxs)
            .selectionDisabled()
            if !document.project.interviews.isEmpty {
                Section {
                    ForEach(document.project.interviews) { interview in
                        InterviewRow(
                            document: document, interview: interview, transcriber: transcriber,
                            selected: selection == .interview(interview.id))
                            .tag(SidebarItem.interview(interview.id))
                            .contextMenu {
                                Button("Rename") { rename(interview.id) }
                                    .disabled(!renamable(interview))
                                Button("Remove", role: .destructive) { remove(interview) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onKeyPress(.return) {
            guard case .interview(let id) = selection, let interview = document.project.interviews.first(where: { $0.id == id }),
                renamable(interview)
            else { return .ignored }
            rename(id)
            return .handled
        }
        // The rows scrolled under Add Recording… don't show through its label.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .onDeleteCommand {
            if case .interview(let id) = selection, let interview = document.project.interviews.first(where: { $0.id == id }) {
                remove(interview)
            }
        }
        .safeAreaBar(edge: .bottom) {
            Button(action: add) {
                HStack {
                    Label("Add Recording…", systemImage: "plus")
                    Spacer()
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Add Recording…")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.row)
        }
    }

    /// Whether the interview shows its transcript, whose header holds its name.
    private func renamable(_ interview: Interview) -> Bool {
        interview.queued == nil && !transcriber.finished.contains(interview.id)
    }

    private var summary: String {
        let interviews = document.project.interviews
        guard !interviews.isEmpty else { return String(localized: "No interviews yet") }
        let seconds = interviews.reduce(0) { total, interview in
            total + (interview.queued?.duration ?? document.project.transcripts[interview.id]?.duration ?? 0)
        }
        return String(localized: "\(ProgressDetail.total(seconds)) in \(interviews.count) interviews")
    }
}

/// An interview in the sidebar: its name, a line that says where it is with its step's percent at the end, and the
/// number of words left to check.
struct InterviewRow: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber
    /// Whether the sidebar has the row selected: red does not read on its selection's background.
    var selected = false
    /// Increased on a selected row, whose background is the accent colour.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(interview.title)
                .lineLimit(1)
                .truncationMode(.middle)
            // A long step's name is cut at its end; its percent stays in view at the row's end.
            HStack(spacing: Space.s) {
                Text(state.text)
                    .truncationMode(.tail)
                if let percent {
                    Spacer(minLength: 0)
                    Text(percent)
                        .fixedSize()
                }
            }
            .font(.caption)
            .foregroundStyle(state.isProblem && !selected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .monospacedDigit()
            .lineLimit(1)
            // Kept from when the interview waits to be transcribed or smoothed until it is, also through steps that
            // report no progress, so the row keeps its height. Not for a dictionary check, whose line has the percent,
            // nor for one that failed, which waits for Try Again.
            if (interview.queued != nil && transcriber.failures[interview.id] == nil) || transcriber.toSmooth.contains(interview.id)
                || transcriber.job(interview.id)?.kind == .smoothing
            {
                // Drawn rather than a ProgressView, which eases to each new value: it lagged the percent beside it and
                // refilled from empty at each step. The height is a mini bar's.
                Capsule()
                    .fill(.quaternary)
                    .overlay(alignment: .leading) {
                        GeometryReader { size in
                            Capsule().fill(prominence == .increased ? Color.white : Color.accentColor)
                                .frame(width: size.size.width * (state.fraction ?? 0))
                        }
                    }
                    .frame(height: 6)
                    .frame(height: 12)
                    // Hidden also while a dictionary check runs in a slot kept for smoothing.
                    .opacity(state.fraction == nil || transcriber.job(interview.id)?.kind == .dictionaryCheck ? 0 : 1)
                    // The percent beside the step says it.
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, Space.xxs)
        // As Mail counts unread messages: nothing when none are left.
        .badge(toCheck ?? 0)
    }

    /// The line under the interview's name, also what `rigo status` reports for it: where it is.
    var line: String { state.text }

    /// How far the step under way has got, at the end of the line.
    var percent: String? { state.fraction.map(ProgressDetail.percent) }

    /// The words left to check in the interview's transcript, as Review counts them; nil before it has one.
    var toCheck: Int? {
        guard interview.queued == nil, let transcript = document.project.transcripts[interview.id] else { return nil }
        let revision = document.project.revisions[interview.id] ?? 0
        if let counted = Self.counted[ObjectIdentifier(document)]?[interview.id], counted.revision == revision {
            return counted.count
        }
        let count = transcript.review.filter(\.mark.needsCheck).count
        Self.counted[ObjectIdentifier(document), default: [:]][interview.id] = (revision, count)
        return count
    }

    /// The words to check of each document's transcripts as last counted, by the transcript's revision: Review's list
    /// takes long to build, and the rows are drawn again on every change in the project and every step of progress. By
    /// document, as a copy of a project has the same interviews.
    private static var counted: [ObjectIdentifier: [UUID: (revision: Int, count: Int)]] = [:]

    /// Where the interview is, and how far its step has got: never all the way while it runs.
    var state: (text: String, isProblem: Bool, fraction: Double?) {
        if let failure = transcriber.failures[interview.id] {
            switch failure {
            case .noSpeech: return (String(localized: "No speech found"), true, nil)
            case .download: return (String(localized: "Couldn’t download the models"), true, nil)
            case .unreadable: return (String(localized: "Recording not found"), true, nil)
            case .failed: return (String(localized: "Couldn’t be transcribed"), true, nil)
            }
        }
        if let job = transcriber.job(interview.id) {
            // A download is the line while the work waits for it; those beside the work show on the progress page.
            if let download = job.download, download.blocks(job.stage) || job.kind == .dictionaryCheck {
                return (download.name, false, min(download.fraction, 0.99))
            }
            let step: String
            switch job.stage {
            case _ where job.kind == .dictionaryCheck: step = String(localized: "Looking for dictionary terms")
            case _ where job.kind == .laughter: return (String(localized: "Finding laughter"), false, nil)
            case .downloadingSmoothing: step = String(localized: "Downloading the smoothing model")
            case .preparing: step = String(localized: "Loading models")
            case .transcribing: step = String(localized: "Recognizing words")
            case .findingSpeakers: step = String(localized: "Finding speakers")
            case .cleaningUp: step = String(localized: "Removing fillers")
            case .smoothing: step = String(localized: "Smoothing")
            }
            return (step, false, job.fraction.map { min($0, 0.99) })
        }
        if interview.queued != nil { return (String(localized: "Waiting"), false, nil) }
        guard let transcript = document.project.transcripts[interview.id] else { return ("", false, nil) }
        return (ProgressDetail.length(transcript.duration), false, nil)
    }
}

// MARK: - Overview

/// A project without interviews: where recordings come in.
struct Overview: View {
    let add: () -> Void
    let drop: ([URL]) -> Void

    var body: some View {
        // Lower in a short window, which it never makes taller.
        DropZone(title: "Drop a recording here", detail: "Or [choose a file…](transcribe:choose)", choose: add, drop: drop)
            .frame(maxHeight: 260)
            .frame(maxWidth: 520)
            .padding(Space.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: Palette.paper))
    }

    /// A made-up conversation for the empty project's illustration.
    static let doodle: [SpeakerSpan] = [(0, 24, 0), (24, 90, 1), (90, 106, 0), (106, 172, 1), (172, 188, 0), (188, 200, 1)]
        .map { SpeakerSpan(start: $0.0, end: $0.1, color: Color(nsColor: Palette.speakers[$0.2])) }
    static let doodleLevels: [Float] = (0..<46).map { Float(0.35 + 0.35 * abs(Sketch.wobble($0 * 7))) }
}

/// Where recordings are dropped, in a hand-drawn outline, with a link that chooses them instead.
struct DropZone: View {
    let title: LocalizedStringKey
    /// Markdown whose `transcribe:choose` link calls `choose`.
    let detail: LocalizedStringKey
    let choose: () -> Void
    let drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: Space.s) {
            PencilWaveform(levels: Overview.doodleLevels, spans: Overview.doodle, duration: 200, progress: 1, height: 28)
                .frame(width: 160)
            Text(title)
                .font(.title2.weight(.semibold))
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .environment(\.openURL, OpenURLAction { _ in
                    choose()
                    return .handled
                })
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            SketchedOutline()
                .stroke(
                    targeted ? Color.accentColor : Color(nsColor: .tertiaryLabelColor),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: targeted ? [] : [5, 4]))
                .background(targeted ? Color.accentColor.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 16))
        }
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls)
            return true
        } isTargeted: { targeted = $0 }
    }
}

