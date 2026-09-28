import SwiftUI
import TranscribeKit

/// A window without a recording: drop one here or choose one.
struct EmptyPane: View {
    let choose: () -> Void
    let drop: (URL) -> Void
    @State private var targeted = false

    /// A made-up stretch of speech for the illustration.
    static let doodle: [Float] = (0..<28).map { i in
        let envelope = sin(Double(i) / 27 * .pi)
        return Float(0.25 + 0.75 * envelope * (0.55 + 0.45 * Double(Sketch.wobble(i &* 7))))
    }

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 14) {
                SketchedWaveform(levels: Self.doodle)
                    .frame(width: 112, height: 40)
                Text("No Recording")
            }
        } description: {
            Text("Drop an audio or video file here or choose one. It is transcribed on this Mac and never uploaded.")
        } actions: {
            Button("Choose Recording…", action: choose)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if targeted {
                SketchedOutline()
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [9, 7]))
                    .padding(14)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            drop(url)
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// A recording being transcribed: its waveform fills as the words come in, and a checklist says what happens now.
struct ProgressPane: View {
    let recording: String
    let duration: TimeInterval
    /// The recording's waveform, once it is read.
    let levels: [Float]?
    let stage: Pipeline.Stage
    let cancelling: Bool
    let cancel: () -> Void

    /// The download size of both models, for showing downloaded megabytes.
    static let modelMegabytes = 1030.0

    enum Step { case waiting, active, done }

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 4) {
                Text(recording)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                    .foregroundStyle(.secondary)
            }
            SketchedWaveform(levels: levels ?? Array(repeating: 0.04, count: 90), progress: transcribed)
                .frame(width: 360, height: 56)
            VStack(alignment: .leading, spacing: 10) {
                row(modelsStep, stage.isDownloading ? "Downloading the models" : "Loading the models", modelsDetail)
                row(transcribingStep, "Transcribing", transcribingDetail)
                row(speakersStep, "Telling the speakers apart", nil)
            }
            .frame(width: 320)
            // Always laid out, so the pane keeps its height from stage to stage.
            Text("The models download once and then stay on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(stage.isDownloading ? 1 : 0)
                .accessibilityHidden(!stage.isDownloading)
            Button(cancelling ? "Cancelling…" : "Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(cancelling)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ step: Step, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: 10) {
            Group {
                switch step {
                case .done: SketchedCheck()
                case .active: SketchedCircle(active: true)
                case .waiting: SketchedCircle(active: false)
                }
            }
            .frame(width: 16, height: 16)
            Text(title)
                .foregroundStyle(step == .waiting ? .secondary : .primary)
            Spacer()
            if let detail {
                Text(detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var transcribed: Double {
        switch stage {
        case .preparing, .downloading: 0
        case .transcribing(let fraction): fraction
        case .findingSpeakers: 1
        }
    }

    private var modelsStep: Step {
        switch stage {
        case .preparing, .downloading: .active
        case .transcribing, .findingSpeakers: .done
        }
    }

    private var transcribingStep: Step {
        switch stage {
        case .preparing, .downloading: .waiting
        case .transcribing: .active
        case .findingSpeakers: .done
        }
    }

    private var speakersStep: Step {
        if case .findingSpeakers = stage { .active } else { .waiting }
    }

    private var modelsDetail: String? {
        guard case .downloading(let fraction) = stage else { return nil }
        return "\(Int(fraction * Self.modelMegabytes)) of \(Int(Self.modelMegabytes)) MB"
    }

    private var transcribingDetail: String? {
        guard case .transcribing(let fraction) = stage else { return nil }
        return "\(clock(fraction * duration)) of \(clock(duration))"
    }

    private func clock(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

extension Pipeline.Stage {
    var isDownloading: Bool {
        if case .downloading = self { true } else { false }
    }
}
