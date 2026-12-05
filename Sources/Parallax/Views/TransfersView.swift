import SwiftUI

/// Toolbar button with a live progress ring; opens the transfer queue.
struct TransfersButton: View {
    @State private var queue = TransferQueue.shared

    var body: some View {
        @Bindable var queue = queue
        Button { queue.showPanel.toggle() } label: {
            ZStack {
                if queue.hasActive {
                    Circle().stroke(.quaternary, lineWidth: 2.2).frame(width: 19, height: 19)
                    Circle()
                        .trim(from: 0, to: max(0.03, queue.overallProgress))
                        .stroke(.tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 19, height: 19)
                        .animation(.easeOut(duration: 0.3), value: queue.overallProgress)
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 8.5, weight: .bold))
                } else {
                    Image(systemName: "arrow.up.arrow.down.circle")
                }
            }
            .frame(width: 22, height: 22)
        }
        .help(queue.hasActive ? "Transfers — \(queue.activeJobs.count) active" : "Transfers")
        .popover(isPresented: $queue.showPanel, arrowEdge: .bottom) {
            TransfersPanel().frame(width: 420)
        }
    }
}

struct TransfersPanel: View {
    @State private var queue = TransferQueue.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Transfers").font(.headline)
                if queue.totalSpeed > 0 {
                    Text(Fmt.rate(queue.totalSpeed)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                if queue.jobs.contains(where: { $0.state == .running || $0.state == .waiting }) {
                    Button("Pause All") { queue.pauseAll() }
                } else if queue.jobs.contains(where: { $0.state == .paused }) {
                    Button("Resume All") { queue.resumeAll() }
                }
                Button("Clear") { queue.clearFinished() }
                    .disabled(!queue.jobs.contains { !$0.state.isActive })
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            if queue.jobs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.up.arrow.down.circle").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text("No transfers").font(.callout).foregroundStyle(.secondary)
                    Text("Uploads, downloads and server operations appear here.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(queue.jobs) { job in
                            TransferRow(job: job)
                            Divider().padding(.leading, 50)
                        }
                    }
                }
                .frame(maxHeight: 380)
            }
        }
    }
}

struct TransferRow: View {
    let job: TransferJob
    private let queue = TransferQueue.shared

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: job.symbol)
                .font(.system(size: 20))
                .foregroundStyle(tint)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if job.state.isActive {
                    ProgressView(value: job.progress).progressViewStyle(.linear).tint(job.state == .paused ? .secondary : tint)
                }
                Text(status).font(.system(size: 11).monospacedDigit()).foregroundStyle(statusColor).lineLimit(2)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                switch job.state {
                case .running, .waiting:
                    iconButton("pause.circle.fill", "Pause") { queue.pause(job) }
                    iconButton("xmark.circle.fill", "Cancel") { queue.cancel(job) }
                case .paused:
                    iconButton("play.circle.fill", "Resume") { queue.resume(job) }
                    iconButton("xmark.circle.fill", "Cancel") { queue.cancel(job) }
                case .failed, .cancelled:
                    iconButton("arrow.clockwise.circle.fill", "Retry") { queue.retry(job) }
                    iconButton("minus.circle.fill", "Remove") { queue.remove(job) }
                case .done:
                    iconButton("minus.circle.fill", "Remove") { queue.remove(job) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).symbolRenderingMode(.hierarchical)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
    }

    private var tint: Color {
        switch job.state {
        case .failed: .orange
        case .cancelled: .secondary
        case .done: .green
        default: .accentColor
        }
    }

    private var statusColor: Color {
        if case .failed = job.state { return .orange }
        return .secondary
    }

    private var amount: String {
        if job.bytesTotal > 0 { return "\(Fmt.size(job.bytesDone)) of \(Fmt.size(job.bytesTotal))" }
        if job.filesTotal > 0 { return "\(job.filesDone) of \(job.filesTotal)" }
        return ""
    }

    private var status: String {
        switch job.state {
        case .waiting: return "Waiting…"
        case .paused: return ["Paused", amount].filter { !$0.isEmpty }.joined(separator: " — ")
        case .running:
            var parts = [amount]
            if job.speed > 0 && job.bytesTotal > 0 { parts.append(Fmt.rate(job.speed)) }
            if let eta = job.eta { parts.append(Fmt.remaining(eta)) }
            if !job.current.isEmpty && job.filesTotal > 1 { parts.append(job.current) }
            return parts.filter { !$0.isEmpty }.joined(separator: " — ")
        case .done:
            return job.bytesTotal > 0 ? "Done — \(Fmt.size(job.bytesTotal))" : "Done"
        case .cancelled: return "Cancelled"
        case .failed(let why): return why
        }
    }
}

extension Fmt {
    static func rate(_ bytesPerSecond: Double) -> String { size(Int64(bytesPerSecond)) + "/s" }

    static func remaining(_ t: TimeInterval) -> String {
        if t < 1 { return "almost done" }
        if t < 60 { return "\(Int(t.rounded())) s left" }
        if t < 3600 { return "\(Int((t / 60).rounded())) min left" }
        let h = Int(t / 3600), m = Int(t.truncatingRemainder(dividingBy: 3600) / 60)
        return "\(h) h \(m) min left"
    }
}
