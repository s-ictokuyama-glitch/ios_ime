import Dispatch

@MainActor
protocol ConversionTimer: AnyObject {
    var onFire: (@MainActor () -> Void)? { get set }
    func arm(milliseconds: Int)
    func cancel()
}

@MainActor
final class DispatchConversionTimer: ConversionTimer {
    var onFire: (@MainActor () -> Void)?
    private var deadline: UInt64?
    private enum Wakeup {
        case idle, enqueued, scheduled(UInt64)
    }
    private var wakeup = Wakeup.idle
    private lazy var update = DispatchWorkItem { @Sendable [weak self] in
        MainActor.assumeIsolated { self?.fireIfDue() }
    }
    private lazy var source: any DispatchSourceTimer = {
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { @Sendable [weak self] in
            MainActor.assumeIsolated { self?.fireIfDue() }
        }
        source.activate()
        return source
    }()

    func arm(milliseconds: Int) {
        let next = DispatchTime.now().uptimeNanoseconds + UInt64(milliseconds) * 1_000_000
        deadline = next
        switch wakeup {
        case .enqueued: return
        case let .scheduled(time) where time <= next: return
        default: break
        }
        wakeup = .enqueued
        DispatchQueue.main.async(execute: update)
    }

    func cancel() {
        deadline = nil
    }

    private func fireIfDue() {
        wakeup = .idle
        guard let deadline else { return }
        guard DispatchTime.now().uptimeNanoseconds >= deadline else {
            wakeup = .scheduled(deadline)
            source.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline))
            return
        }
        self.deadline = nil
        onFire?()
    }
}
