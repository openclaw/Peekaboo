import Foundation

actor OptimizedAnimationQueue {
    private let maxConcurrentAnimations = 5

    private let batchInterval: TimeInterval = 0.016 // ~60 FPS

    private var activeAnimations = Set<UUID>()

    private var queuedAnimations: [QueuedAnimation] = []

    private var batchTimerTask: Task<Void, Never>?

    private nonisolated func getPerformanceMonitor() async -> PerformanceMonitor {
        await MainActor.run {
            PerformanceMonitor.shared
        }
    }

    enum Priority: Int, Comparable {
        case low = 0
        case normal = 1
        case high = 2
        case critical = 3

        static func < (lhs: Priority, rhs: Priority) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    func enqueue(
        priority: Priority = .normal,
        animation: @Sendable @escaping () async -> Bool) async -> Bool
    {
        let id = UUID()

        if self.activeAnimations.count < self.maxConcurrentAnimations, self.queuedAnimations.isEmpty {
            return await self.runAnimation(id: id, animation: animation)
        }

        let queuedAnimation = QueuedAnimation(
            id: id,
            priority: priority,
            animation: animation)

        self.queuedAnimations.append(queuedAnimation)
        self.queuedAnimations.sort { $0.priority > $1.priority }

        self.startBatchTimerIfNeeded()

        return await queuedAnimation.completion
    }

    func getStatus() -> (active: Int, queued: Int) {
        (self.activeAnimations.count, self.queuedAnimations.count)
    }

    private func runAnimation(id: UUID, animation: @escaping () async -> Bool) async -> Bool {
        self.activeAnimations.insert(id)

        let performanceMonitor = await getPerformanceMonitor()
        let tracker = await MainActor.run {
            performanceMonitor.recordAnimationStart(type: "Animation-\(id)")
        }

        let result = await animation()

        await MainActor.run {
            performanceMonitor.recordAnimationComplete(tracker: tracker)
        }

        self.activeAnimations.remove(id)

        await self.processNextBatch()

        return result
    }

    private func startBatchTimerIfNeeded() {
        guard self.batchTimerTask == nil else { return }

        self.batchTimerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self.batchInterval))
                if !Task.isCancelled {
                    await self.processBatch()
                }
            }
        }
    }

    private func processBatch() async {
        await self.processNextBatch()
    }

    private func processNextBatch() async {
        let availableSlots = self.maxConcurrentAnimations - self.activeAnimations.count
        guard availableSlots > 0 else { return }

        let animationsToRun = Array(queuedAnimations.prefix(availableSlots))
        self.queuedAnimations.removeFirst(min(availableSlots, self.queuedAnimations.count))

        await withTaskGroup(of: Void.self) { group in
            for queued in animationsToRun {
                group.addTask { [weak self] in
                    guard let self else { return }
                    let result = await self.runAnimation(id: queued.id, animation: queued.animation)
                    queued.complete(with: result)
                }
            }
        }

        if self.queuedAnimations.isEmpty, self.activeAnimations.isEmpty {
            self.batchTimerTask?.cancel()
            self.batchTimerTask = nil
        }
    }

    private final class QueuedAnimation: @unchecked Sendable {
        let id: UUID
        let priority: Priority
        let animation: @Sendable () async -> Bool
        private var continuation: CheckedContinuation<Bool, Never>?

        init(id: UUID = UUID(), priority: Priority, animation: @Sendable @escaping () async -> Bool) {
            self.id = id
            self.priority = priority
            self.animation = animation
        }

        var completion: Bool {
            get async {
                await withCheckedContinuation { continuation in
                    self.continuation = continuation
                }
            }
        }

        func complete(with result: Bool) {
            self.continuation?.resume(returning: result)
        }
    }
}
