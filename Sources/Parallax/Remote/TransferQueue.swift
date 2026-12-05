import Foundation
import SwiftUI

/// Thread-safe progress counters a running job writes to; the queue reads them a few times a second.
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var bytesDone: Int64 = 0
    private var bytesTotal: Int64 = 0
    private var filesDone = 0
    private var filesTotal = 0
    private var current = ""
    /// Files finished in an earlier attempt; a retry skips them.
    private var completed: Set<String> = []

    func setTotals(bytes: Int64, files: Int) { lock.withLock { bytesTotal = bytes; filesTotal = files } }
    func add(_ n: Int64) { lock.withLock { bytesDone += n } }
    func begin(_ name: String) { lock.withLock { current = name } }
    func finish(_ key: String) { lock.withLock { filesDone += 1; completed.insert(key) } }
    func isCompleted(_ key: String) -> Bool { lock.withLock { completed.contains(key) } }
    func resetCounters() { lock.withLock { bytesDone = 0; filesDone = 0; current = "" } }

    var snapshot: (done: Int64, total: Int64, files: Int, filesTotal: Int, current: String) {
        lock.withLock { (bytesDone, bytesTotal, filesDone, filesTotal, current) }
    }
}

typealias TransferWork = @Sendable (TransferControl, TransferProgress) async throws -> Void

/// One queued transfer (or other server operation), Transmit-style.
@Observable @MainActor
final class TransferJob: Identifiable {
    enum State: Equatable {
        case waiting, running, paused, failed(String), done, cancelled
        var isActive: Bool { self == .waiting || self == .running || self == .paused }
    }

    let id = UUID()
    let title: String
    let symbol: String
    let created = Date()
    var state: State = .waiting
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var filesDone = 0
    var filesTotal = 0
    var current = ""
    /// Bytes per second, smoothed.
    var speed: Double = 0

    var progress: Double {
        if state == .done { return 1 }
        if bytesTotal > 0 { return min(Double(bytesDone) / Double(bytesTotal), 1) }
        if filesTotal > 0 { return Double(filesDone) / Double(filesTotal) }
        return 0
    }

    var eta: TimeInterval? {
        guard state == .running, speed > 1, bytesTotal > bytesDone else { return nil }
        return Double(bytesTotal - bytesDone) / speed
    }

    @ObservationIgnored let sink = TransferProgress()
    @ObservationIgnored var control = TransferControl()
    @ObservationIgnored let work: TransferWork
    @ObservationIgnored var onComplete: (@MainActor (Bool) -> Void)?
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate var lastSample: (time: Date, bytes: Int64)?

    init(title: String, symbol: String, work: @escaping TransferWork) {
        self.title = title
        self.symbol = symbol
        self.work = work
    }

    fileprivate func refresh() {
        let s = sink.snapshot
        let now = Date()
        if state == .running, let last = lastSample {
            let dt = now.timeIntervalSince(last.time)
            if dt > 0.05 {
                let inst = Double(max(s.done - last.bytes, 0)) / dt
                speed = speed == 0 ? inst : speed * 0.75 + inst * 0.25
            }
        } else if state == .paused {
            speed = 0
        }
        lastSample = (now, s.done)
        bytesDone = s.done; bytesTotal = s.total
        filesDone = s.files; filesTotal = s.filesTotal
        current = s.current
    }
}

@Observable @MainActor
final class TransferQueue {
    static let shared = TransferQueue()

    var jobs: [TransferJob] = []
    var showPanel = false
    @ObservationIgnored private var ticker: Task<Void, Never>?

    var activeJobs: [TransferJob] { jobs.filter { $0.state.isActive } }
    var hasActive: Bool { jobs.contains { $0.state.isActive } }
    var overallProgress: Double {
        let a = activeJobs
        let total = a.reduce(Int64(0)) { $0 + $1.bytesTotal }
        guard total > 0 else { return a.isEmpty ? 1 : 0 }
        return Double(a.reduce(Int64(0)) { $0 + $1.bytesDone }) / Double(total)
    }
    var totalSpeed: Double { jobs.filter { $0.state == .running }.reduce(0) { $0 + $1.speed } }

    private var limit: Int { max(1, UserDefaults.standard.integer(forKey: Pref.transferConcurrency)) }

    @discardableResult
    func add(_ title: String, symbol: String, work: @escaping TransferWork, onComplete: (@MainActor (Bool) -> Void)? = nil) -> TransferJob {
        let job = TransferJob(title: title, symbol: symbol, work: work)
        job.onComplete = onComplete
        withAnimation(.spring(duration: 0.3)) { jobs.insert(job, at: 0) }
        pump()
        return job
    }

    /// Starts waiting jobs, oldest first, up to the concurrency limit.
    func pump() {
        // A job paused before it started doesn't hold a slot.
        let busy = jobs.filter { $0.state == .running || ($0.state == .paused && $0.task != nil) }.count
        let waiting = jobs.filter { $0.state == .waiting }.sorted { $0.created < $1.created }
        for job in waiting.prefix(max(0, limit - busy)) { start(job) }
        startTicker()
    }

    private func start(_ job: TransferJob) {
        job.state = .running
        job.speed = 0
        job.lastSample = nil
        let control = job.control, sink = job.sink, work = job.work
        job.task = Task { [weak self, weak job] in
            var failure: String?
            do {
                try await work(control, sink)
            } catch is CancellationError {
                failure = nil
            } catch {
                failure = control.isCancelled ? nil : error.localizedDescription
            }
            guard let job else { return }
            job.refresh()
            if control.isCancelled {
                job.state = .cancelled
            } else if let failure {
                job.state = .failed(failure)
            } else {
                job.state = .done
                job.speed = 0
            }
            job.onComplete?(job.state == .done)
            self?.pump()
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while let self, self.hasActive {
                for j in self.jobs where j.state.isActive { j.refresh() }
                try? await Task.sleep(for: .milliseconds(400))
            }
            self?.ticker = nil
        }
    }

    // MARK: Controls

    func pause(_ j: TransferJob) {
        guard j.state == .running || j.state == .waiting else { return }
        j.control.pause()
        j.state = .paused
    }

    func resume(_ j: TransferJob) {
        guard j.state == .paused else { return }
        j.control.resume()
        if j.task == nil { j.state = .waiting; pump() } else { j.state = .running; j.lastSample = nil }
    }

    func cancel(_ j: TransferJob) {
        guard j.state.isActive else { return }
        j.control.cancel()
        if j.task == nil { j.state = .cancelled; pump() }
    }

    func retry(_ j: TransferJob) {
        guard case .failed = j.state else { if j.state == .cancelled { restart(j) }; return }
        restart(j)
    }

    private func restart(_ j: TransferJob) {
        j.control = TransferControl()
        j.sink.resetCounters()
        j.task = nil
        j.state = .waiting
        pump()
    }

    func remove(_ j: TransferJob) {
        if j.state.isActive { cancel(j) }
        withAnimation { jobs.removeAll { $0.id == j.id } }
    }

    func clearFinished() {
        withAnimation { jobs.removeAll { !$0.state.isActive } }
    }

    func pauseAll() { for j in jobs where j.state == .running || j.state == .waiting { pause(j) } }
    func resumeAll() { for j in jobs where j.state == .paused { resume(j) } }
}
