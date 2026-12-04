import CoreGraphics
import Darwin
import Foundation
import PeekabooAutomationKitTestSupport
import PeekabooFoundation
import Testing
@testable import PeekabooAutomationKit

@Suite(.serialized)
struct DesktopOperationLaneCoordinatorTests {
    @Test
    func `Sibling window writes can overlap while the same window remains exclusive`() async throws {
        let root = Self.temporaryDirectory(named: "siblings")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let first = Self.window(windowID: 41)
        let second = Self.window(windowID: 42)
        let firstRelease = AsyncTestLatch()
        let firstStarted = AsyncTestLatch()
        let siblingStarted = AsyncTestLatch()
        let sameWindowStarted = AsyncTestLatch()

        let firstTask = Task {
            try await coordinator.run(scope: .window(first), access: .write) {
                await firstStarted.open()
                await firstRelease.wait()
            }
        }
        await firstStarted.wait()

        let siblingTask = Task {
            try await coordinator.run(scope: .window(second), access: .write) {
                await siblingStarted.open()
            }
        }
        let sameWindowTask = Task {
            try await coordinator.run(scope: .window(first), access: .write) {
                await sameWindowStarted.open()
            }
        }

        #expect(await siblingStarted.opensWithin(.seconds(1)))
        #expect(await !(sameWindowStarted.opensWithin(.milliseconds(100))))
        await firstRelease.open()
        try await firstTask.value
        try await siblingTask.value
        try await sameWindowTask.value
        #expect(await sameWindowStarted.isOpen)
    }

    @Test
    func `Window key ignores mutable receipt fields but includes process generation`() async throws {
        let root = Self.temporaryDirectory(named: "stable-window-key")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let original = Self.window(windowID: 51, bounds: CGRect(x: 1, y: 2, width: 300, height: 200))
        let changedState = WindowMutationIdentity(
            windowID: original.windowID,
            ownerProcessIdentifier: original.ownerProcessIdentifier,
            ownerProcessStartIdentity: original.ownerProcessStartIdentity,
            capturedBounds: CGRect(x: 9, y: 8, width: 700, height: 600),
            isMinimized: true)
        let recycledGeneration = WindowMutationIdentity(
            windowID: original.windowID,
            ownerProcessIdentifier: original.ownerProcessIdentifier,
            ownerProcessStartIdentity: original.ownerProcessStartIdentity + 1,
            capturedBounds: original.capturedBounds,
            isMinimized: false)
        let release = AsyncTestLatch()
        let started = AsyncTestLatch()
        let sameStableIdentityStarted = AsyncTestLatch()
        let recycledStarted = AsyncTestLatch()

        let owner = Task {
            try await coordinator.run(scope: .window(original), access: .write) {
                await started.open()
                await release.wait()
            }
        }
        await started.wait()
        let sameStableIdentity = Task {
            try await coordinator.run(scope: .window(changedState), access: .write) {
                await sameStableIdentityStarted.open()
            }
        }
        let recycled = Task {
            try await coordinator.run(scope: .window(recycledGeneration), access: .write) {
                await recycledStarted.open()
            }
        }

        #expect(await !(sameStableIdentityStarted.opensWithin(.milliseconds(100))))
        #expect(await recycledStarted.opensWithin(.seconds(1)))
        await release.open()
        try await owner.value
        try await sameStableIdentity.value
        try await recycled.value
    }

    @Test
    func `Process write blocks its child windows but not a recycled process generation`() async throws {
        let root = Self.temporaryDirectory(named: "process")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let process = ApplicationProcessIdentity(processIdentifier: 700, processStartIdentity: 100)
        let sameProcessWindow = Self.window(windowID: 61, process: process)
        let recycledWindow = Self.window(
            windowID: 61,
            process: ApplicationProcessIdentity(processIdentifier: 700, processStartIdentity: 101))
        let release = AsyncTestLatch()
        let processStarted = AsyncTestLatch()
        let sameProcessStarted = AsyncTestLatch()
        let recycledStarted = AsyncTestLatch()

        let owner = Task {
            try await coordinator.run(scope: .process(process), access: .write) {
                await processStarted.open()
                await release.wait()
            }
        }
        await processStarted.wait()
        let sameProcess = Task {
            try await coordinator.run(scope: .window(sameProcessWindow), access: .write) {
                await sameProcessStarted.open()
            }
        }
        let recycled = Task {
            try await coordinator.run(scope: .window(recycledWindow), access: .write) {
                await recycledStarted.open()
            }
        }

        #expect(await !(sameProcessStarted.opensWithin(.milliseconds(100))))
        #expect(await recycledStarted.opensWithin(.seconds(1)))
        await release.open()
        try await owner.value
        try await sameProcess.value
        try await recycled.value
    }

    @Test
    func `Global writer excludes every scoped operation`() async throws {
        let root = Self.temporaryDirectory(named: "global")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let release = AsyncTestLatch()
        let globalStarted = AsyncTestLatch()
        let processStarted = AsyncTestLatch()
        let windowStarted = AsyncTestLatch()

        let owner = Task {
            try await coordinator.run(scope: .global, access: .write) {
                await globalStarted.open()
                await release.wait()
            }
        }
        await globalStarted.wait()
        let process = Task {
            try await coordinator.run(
                scope: .process(ApplicationProcessIdentity(processIdentifier: 800, processStartIdentity: 1)),
                access: .read)
            {
                await processStarted.open()
            }
        }
        let window = Task {
            try await coordinator.run(scope: .window(Self.window(windowID: 71)), access: .write) {
                await windowStarted.open()
            }
        }

        #expect(await !(processStarted.opensWithin(.milliseconds(100))))
        #expect(await !(windowStarted.opensWithin(.milliseconds(100))))
        await release.open()
        try await owner.value
        try await process.value
        try await window.value
    }

    @Test
    func `Queued cancellation releases partial ancestor claims and never dispatches`() async throws {
        let root = Self.temporaryDirectory(named: "queued-cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstCoordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let retryRelease = AsyncStream<Void>.makeStream()
        defer { retryRelease.continuation.finish() }
        let waiterQueued = AsyncStream<Void>.makeStream()
        let secondCoordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                waiterQueued.continuation.yield()
                for await _ in retryRelease.stream {}
                try Task.checkCancellation()
            })
        let target = Self.window(windowID: 81)
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let ownerStarted = AsyncStream<Void>.makeStream()
        let waiterDispatched = AsyncTestLatch()

        try await withTestReleaseWatchdog(
            "Timed out waiting for queued lane cancellation; releasing the owner",
            release: {
                release.continuation.finish()
                retryRelease.continuation.finish()
            }, operation: {
                let owner = Task {
                    defer { ownerStarted.continuation.finish() }
                    try await firstCoordinator.run(scope: .window(target), access: .write) {
                        ownerStarted.continuation.yield()
                        for await _ in release.stream {}
                    }
                }
                var ownerStarts = ownerStarted.stream.makeAsyncIterator()
                try #require(await ownerStarts.next() != nil, "Owner completed before acquiring its lane")
                let waiter = Task {
                    defer { waiterQueued.continuation.finish() }
                    try await secondCoordinator.run(scope: .window(target), access: .write) {
                        await waiterDispatched.open()
                    }
                }
                var waiterRetries = waiterQueued.stream.makeAsyncIterator()
                #expect(await waiterRetries.next() != nil, "Waiter completed before reporting contention")
                waiter.cancel()
                await #expect(throws: CancellationError.self) {
                    try await waiter.value
                }
                #expect(await !(waiterDispatched.isOpen))
                release.continuation.finish()
                try await owner.value
                try await secondCoordinator.run(scope: .global, access: .write) {}
            })
    }

    @Test
    func `Active body that ignores cancellation retains its lease`() async throws {
        let root = Self.temporaryDirectory(named: "active-cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let activeRelease = AsyncStream<Void>.makeStream()
        defer { activeRelease.continuation.finish() }
        // Awaiting an unstructured task keeps this gate independent of the active body's cancellation.
        let activeReleased = Task { for await _ in activeRelease.stream {} }
        let activeCompleted = AsyncStream<Void>.makeStream()
        let contenderQueued = AsyncStream<Void>.makeStream()
        let coordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                contenderQueued.continuation.yield()
                for await _ in activeCompleted.stream {}
            })
        let target = Self.window(windowID: 91)
        let activeStarted = AsyncStream<Void>.makeStream()
        let activeFinished = AsyncTestLatch()
        let contenderStarted = AsyncTestLatch()

        try await withTestReleaseWatchdog(
            "Timed out waiting for active lane retention; releasing the active body",
            release: {
                activeRelease.continuation.finish()
            }, operation: {
                let active = Task {
                    defer {
                        activeStarted.continuation.finish()
                        activeCompleted.continuation.finish()
                    }
                    try await coordinator.run(scope: .window(target), access: .write) {
                        activeStarted.continuation.yield()
                        await activeReleased.value
                        await activeFinished.open()
                    }
                }
                var activeStarts = activeStarted.stream.makeAsyncIterator()
                try #require(await activeStarts.next() != nil, "Active operation completed before acquiring its lane")
                active.cancel()
                let contender = Task {
                    defer { contenderQueued.continuation.finish() }
                    try await coordinator.run(scope: .window(target), access: .write) {
                        await contenderStarted.open()
                    }
                }

                var contenderRetries = contenderQueued.stream.makeAsyncIterator()
                #expect(await contenderRetries.next() != nil, "Contender completed before reporting contention")
                #expect(await !contenderStarted.isOpen)
                #expect(await !activeFinished.isOpen)
                activeRelease.continuation.finish()
                _ = try? await active.value
                #expect(await activeFinished.isOpen)
                try await contender.value
                #expect(await contenderStarted.isOpen)
            })
    }

    @Test
    func `Independent process flock excludes the coordinator`() async throws {
        let root = Self.temporaryDirectory(named: "subprocess")
        defer { try? FileManager.default.removeItem(at: root) }
        let child = Process()
        let ready = Pipe()
        let release = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = [
            "-c",
            """
            import fcntl, os, sys
            root = sys.argv[1]
            os.makedirs(root, mode=0o700, exist_ok=True)
            fd = os.open(os.path.join(root, "global.lock"), os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(fd, fcntl.LOCK_EX)
            sys.stdout.write("ready\\n")
            sys.stdout.flush()
            sys.stdin.buffer.read(1)
            """,
            root.path,
        ]
        child.standardOutput = ready
        child.standardInput = release
        try child.run()
        defer {
            if child.isRunning {
                child.terminate()
            }
        }
        let readyData = try #require(try ready.fileHandleForReading.read(upToCount: 6))
        #expect(String(data: readyData, encoding: .utf8) == "ready\n")

        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        let dispatched = AsyncTestLatch()
        let contender = Task {
            try await coordinator.run(scope: .global, access: .read) {
                await dispatched.open()
            }
        }
        #expect(await !(dispatched.opensWithin(.milliseconds(100))))
        try release.fileHandleForWriting.write(contentsOf: Data([0]))
        child.waitUntilExit()

        try await contender.value
        #expect(await dispatched.isOpen)
    }

    @Test
    func `Unsafe root and hardlinked leaf fail before dispatch`() async throws {
        let parent = Self.temporaryDirectory(named: "unsafe-filesystem")
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let realRoot = parent.appendingPathComponent("real", isDirectory: true)
        let linkedRoot = parent.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: realRoot)
        let symlinkDispatch = AsyncTestLatch()

        await #expect(throws: DesktopOperationLaneError.self) {
            try await DesktopOperationLaneCoordinator(coordinationRootURL: linkedRoot)
                .run(scope: .global, access: .write) {
                    await symlinkDispatch.open()
                }
        }
        #expect(await !(symlinkDispatch.isOpen))

        let hardlinkRoot = parent.appendingPathComponent("hardlink", isDirectory: true)
        try FileManager.default.createDirectory(at: hardlinkRoot, withIntermediateDirectories: false)
        let lock = hardlinkRoot.appendingPathComponent("global.lock", isDirectory: false)
        let alias = hardlinkRoot.appendingPathComponent("alias.lock", isDirectory: false)
        #expect(FileManager.default.createFile(atPath: lock.path, contents: Data()))
        try FileManager.default.linkItem(at: lock, to: alias)
        let hardlinkDispatch = AsyncTestLatch()
        await #expect(throws: DesktopOperationLaneError.self) {
            try await DesktopOperationLaneCoordinator(coordinationRootURL: hardlinkRoot)
                .run(scope: .global, access: .write) {
                    await hardlinkDispatch.open()
                }
        }
        #expect(await !(hardlinkDispatch.isOpen))
    }

    @Test
    func `Held lane lock fails at the deadline and never dispatches`() async throws {
        let root = Self.temporaryDirectory(named: "lock-deadline")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lockURL = root.appendingPathComponent("global.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        #expect(descriptor >= 0)
        #expect(flock(descriptor, LOCK_EX) == 0)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }

        let coordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            lockWait: .milliseconds(80))
        var dispatched = false
        let clock = ContinuousClock()
        let started = clock.now
        do {
            try await coordinator.run(scope: .global, access: .write) {
                dispatched = true
            }
            Issue.record("Expected the held lane lock to time out")
        } catch let failure as DesktopActionFailure {
            Self.expectAdmissionTimeout(failure, path: lockURL.path)
        }
        let elapsed = clock.now - started
        #expect(elapsed >= .milliseconds(60))
        #expect(elapsed < .seconds(2))
        #expect(dispatched == false)
    }

    @Test
    func `Nested acquisition fails instead of deadlocking`() async throws {
        let root = Self.temporaryDirectory(named: "nested")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)

        await #expect(throws: DesktopOperationLaneError.self) {
            try await coordinator.run(scope: .global, access: .write) {
                try await coordinator.run(scope: .window(Self.window(windowID: 101)), access: .write) {}
            }
        }
        try await coordinator.run(scope: .global, access: .write) {}
    }

    @Test
    func `Queued global writer closes the turnstile to later scoped readers`() async throws {
        let root = Self.temporaryDirectory(named: "writer-turnstile")
        defer { try? FileManager.default.removeItem(at: root) }
        let ownerStarted = AsyncStream<Void>.makeStream()
        let ownerRelease = AsyncStream<Void>.makeStream()
        let writerStarted = AsyncStream<Void>.makeStream()
        let writerRelease = AsyncStream<Void>.makeStream()
        defer {
            ownerRelease.continuation.finish()
            writerRelease.continuation.finish()
        }
        let laterReaderStarted = AsyncTestLatch()
        let ownerCompleted = AsyncStream<Void>.makeStream()
        let writerCompleted = AsyncStream<Void>.makeStream()
        let writerQueued = AsyncStream<Void>.makeStream()
        let readerQueued = AsyncStream<Void>.makeStream()
        let coordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                writerQueued.continuation.yield()
                for await _ in ownerCompleted.stream {}
            })
        let readerCoordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                readerQueued.continuation.yield()
                for await _ in writerCompleted.stream {}
            })

        try await withTestReleaseWatchdog(
            "Timed out waiting for turnstile ordering; releasing both owners",
            release: {
                ownerRelease.continuation.finish()
                writerRelease.continuation.finish()
            }, operation: {
                let owner = Task {
                    defer {
                        ownerStarted.continuation.finish()
                        ownerCompleted.continuation.finish()
                    }
                    try await coordinator.run(scope: .global, access: .read) {
                        ownerStarted.continuation.yield()
                        for await _ in ownerRelease.stream {}
                    }
                }
                var ownerStarts = ownerStarted.stream.makeAsyncIterator()
                try #require(await ownerStarts.next() != nil, "Owner completed before acquiring its lane")
                let writer = Task {
                    defer {
                        writerQueued.continuation.finish()
                        writerStarted.continuation.finish()
                        writerCompleted.continuation.finish()
                    }
                    try await coordinator.run(scope: .global, access: .write) {
                        writerQueued.continuation.finish()
                        writerStarted.continuation.yield()
                        for await _ in writerRelease.stream {}
                    }
                }
                var writerRetries = writerQueued.stream.makeAsyncIterator()
                #expect(await writerRetries.next() != nil, "Writer entered or completed before reporting contention")
                let reader = Task {
                    defer { readerQueued.continuation.finish() }
                    let process = ApplicationProcessIdentity(processIdentifier: 910, processStartIdentity: 1)
                    try await readerCoordinator.run(scope: .process(process), access: .read) {
                        await laterReaderStarted.open()
                    }
                }

                // Completion closes the stream too, so a turnstile bypass fails instead of hanging.
                var readerRetries = readerQueued.stream.makeAsyncIterator()
                #expect(await readerRetries.next() != nil, "Reader completed before reporting contention")
                #expect(await !laterReaderStarted.isOpen)
                ownerRelease.continuation.finish()
                var writerStarts = writerStarted.stream.makeAsyncIterator()
                #expect(await writerStarts.next() != nil, "Writer completed before acquiring its lane")
                #expect(await !laterReaderStarted.isOpen)
                writerRelease.continuation.finish()

                try await owner.value
                try await writer.value
                try await reader.value
                #expect(await laterReaderStarted.isOpen)
            })
    }

    @Test
    func `Queued process writer closes its turnstile to later window readers`() async throws {
        let root = Self.temporaryDirectory(named: "process-writer-turnstile")
        defer { try? FileManager.default.removeItem(at: root) }
        let process = ApplicationProcessIdentity(processIdentifier: 920, processStartIdentity: 2)
        let firstWindow = Self.window(windowID: 111, process: process)
        let secondWindow = Self.window(windowID: 112, process: process)
        let ownerStarted = AsyncStream<Void>.makeStream()
        let ownerRelease = AsyncStream<Void>.makeStream()
        let writerStarted = AsyncStream<Void>.makeStream()
        let writerRelease = AsyncStream<Void>.makeStream()
        defer {
            ownerRelease.continuation.finish()
            writerRelease.continuation.finish()
        }
        let laterReaderStarted = AsyncTestLatch()
        let ownerCompleted = AsyncStream<Void>.makeStream()
        let writerCompleted = AsyncStream<Void>.makeStream()
        let writerQueued = AsyncStream<Void>.makeStream()
        let readerQueued = AsyncStream<Void>.makeStream()
        let coordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                writerQueued.continuation.yield()
                for await _ in ownerCompleted.stream {}
            })
        let readerCoordinator = DesktopOperationLaneCoordinator(
            coordinationRootURL: root,
            retrySleep: {
                readerQueued.continuation.yield()
                for await _ in writerCompleted.stream {}
            })

        try await withTestReleaseWatchdog(
            "Timed out waiting for turnstile ordering; releasing both owners",
            release: {
                ownerRelease.continuation.finish()
                writerRelease.continuation.finish()
            }, operation: {
                let owner = Task {
                    defer {
                        ownerStarted.continuation.finish()
                        ownerCompleted.continuation.finish()
                    }
                    try await coordinator.run(scope: .window(firstWindow), access: .read) {
                        ownerStarted.continuation.yield()
                        for await _ in ownerRelease.stream {}
                    }
                }
                var ownerStarts = ownerStarted.stream.makeAsyncIterator()
                try #require(await ownerStarts.next() != nil, "Owner completed before acquiring its lane")
                let writer = Task {
                    defer {
                        writerQueued.continuation.finish()
                        writerStarted.continuation.finish()
                        writerCompleted.continuation.finish()
                    }
                    try await coordinator.run(scope: .process(process), access: .write) {
                        writerQueued.continuation.finish()
                        writerStarted.continuation.yield()
                        for await _ in writerRelease.stream {}
                    }
                }
                var writerRetries = writerQueued.stream.makeAsyncIterator()
                #expect(await writerRetries.next() != nil, "Writer entered or completed before reporting contention")
                let reader = Task {
                    defer { readerQueued.continuation.finish() }
                    try await readerCoordinator.run(scope: .window(secondWindow), access: .read) {
                        await laterReaderStarted.open()
                    }
                }

                // Completion closes the stream too, so a turnstile bypass fails instead of hanging.
                var readerRetries = readerQueued.stream.makeAsyncIterator()
                #expect(await readerRetries.next() != nil, "Reader completed before reporting contention")
                #expect(await !laterReaderStarted.isOpen)
                ownerRelease.continuation.finish()
                var writerStarts = writerStarted.stream.makeAsyncIterator()
                #expect(await writerStarts.next() != nil, "Writer completed before acquiring its lane")
                #expect(await !laterReaderStarted.isOpen)
                writerRelease.continuation.finish()

                try await owner.value
                try await writer.value
                try await reader.value
                #expect(await laterReaderStarted.isOpen)
            })
    }

    @Test
    func `Operation preserves inferred MainActor isolation across suspension`() async throws {
        let root = Self.temporaryDirectory(named: "actor-isolation")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = DesktopOperationLaneCoordinator(coordinationRootURL: root)
        try await Task.detached {
            try await Self.runLaneFromMainActor(coordinator: coordinator)
        }.value
    }

    /// The unannotated closure below inherits MainActor isolation by inference, mirroring
    /// production callers such as DesktopOperationExecutor. An explicit @MainActor
    /// annotation would add a thunk that can hide the inference bug, so it is avoided here.
    /// MainActor work runs on the main thread; checking that records a test failure instead of
    /// trapping like `MainActor.assertIsolated()`, which would take down the whole test process.
    @MainActor
    static func runLaneFromMainActor(coordinator: DesktopOperationLaneCoordinator) async throws {
        try await coordinator.run(scope: .global, access: .write) {
            #expect(pthread_main_np() != 0, "lane operation started off the MainActor")
            try await Task.sleep(for: .milliseconds(10))
            #expect(pthread_main_np() != 0, "lane operation resumed off the MainActor after suspension")
        }
    }

    static func window(
        windowID: Int,
        process: ApplicationProcessIdentity = .init(processIdentifier: 600, processStartIdentity: 10),
        bounds: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100)) -> WindowMutationIdentity
    {
        WindowMutationIdentity(
            windowID: windowID,
            ownerProcessIdentifier: process.processIdentifier,
            ownerProcessStartIdentity: process.processStartIdentity,
            capturedBounds: bounds,
            isMinimized: false)
    }

    static func temporaryDirectory(named name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("peekaboo-operation-lanes-\(name)-\(UUID().uuidString)", isDirectory: true)
    }
}
