import Foundation
import Testing
@testable import Peekaboo

@Suite(.tags(.unit, .fast))
@MainActor
struct RunningBundleUpdateGateTests {
    @Test(arguments: [RunningBundleMonitor.Status.replaced, .missing, .untrusted])
    func `a stale user check prompts once and never reaches Sparkle`(status: RunningBundleMonitor.Status) throws {
        let fixture = Fixture(status: status)

        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(status)])
        #expect(fixture.scheduledPrompts.isEmpty)
    }

    @Test
    func `a current user check reaches Sparkle once`() throws {
        let fixture = Fixture(status: .current)

        fixture.checkForUpdates()
        try fixture.gate.mayPerformUpdateCheck()

        #expect(fixture.events == [.sparkle])
        #expect(fixture.scheduledPrompts.isEmpty)
    }

    @Test
    func `a stale background check is refused before prompting`() throws {
        let fixture = Fixture(status: .replaced)

        #expect(throws: RunningBundleUpdateGate.Refusal.self) { try fixture.gate.mayPerformUpdateCheck() }
        #expect(fixture.events.isEmpty)
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced)])
    }

    @Test
    func `pending and visible prompts coalesce and Later allows the next check to prompt`() throws {
        let fixture = Fixture(status: .replaced)
        fixture.whilePrompting = { [unowned fixture] in fixture.checkForUpdates() }

        #expect(throws: RunningBundleUpdateGate.Refusal.self) { try fixture.gate.mayPerformUpdateCheck() }
        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced)])
        #expect(fixture.scheduledPrompts.isEmpty)

        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced), .prompt(.replaced)])
        #expect(fixture.scheduledPrompts.isEmpty)
    }

    @Test
    func `relaunch starts the helper before terminating`() throws {
        let fixture = Fixture(status: .replaced)
        fixture.shouldRelaunch = true

        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced), .startHelper, .terminate])

        fixture.checkForUpdates()
        #expect(fixture.scheduledPrompts.isEmpty)
    }

    @Test
    func `a replacement that loses trust while prompting is not relaunched`() throws {
        let fixture = Fixture(status: .replaced)
        fixture.shouldRelaunch = true
        fixture.whilePrompting = { [unowned fixture] in fixture.status = .untrusted }

        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced), .prompt(.untrusted)])
        #expect(fixture.scheduledPrompts.isEmpty)
    }

    @Test
    func `helper failure shows an error without terminating`() throws {
        let fixture = Fixture(status: .replaced)
        fixture.shouldRelaunch = true
        fixture.failsToStartHelper = true

        fixture.checkForUpdates()
        try fixture.presentScheduledPrompt()

        #expect(fixture.events == [.prompt(.replaced), .startHelper, .relaunchError])
    }

    @Test(.timeLimit(.minutes(1)))
    func `main actor work continues while a scheduled prompt or termination blocks`() async {
        let didRun = await withCheckedContinuation { continuation in
            RunningBundleUpdateGate.performOnMainRunLoop {
                let probe = MainActorProbe()
                Task { @MainActor in probe.didRun = true }
                let deadline = Date(timeIntervalSinceNow: 2)
                while !probe.didRun, Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
                }
                continuation.resume(returning: probe.didRun)
            }
        }

        #expect(didRun)
    }

    private final class MainActorProbe {
        var didRun = false
    }

    private final class Fixture {
        enum Event: Equatable {
            case sparkle
            case prompt(RunningBundleMonitor.Status)
            case startHelper
            case terminate
            case relaunchError
        }

        enum HelperError: Error {
            case cannotStart
        }

        var status: RunningBundleMonitor.Status
        var shouldRelaunch = false
        var failsToStartHelper = false
        var whilePrompting: (() -> Void)?
        var events: [Event] = []
        var scheduledPrompts: [@MainActor () -> Void] = []
        lazy var gate = RunningBundleUpdateGate(
            bundleStatus: { [unowned self] in self.status },
            promptForRelaunch: { [unowned self] status in
                self.events.append(.prompt(status))
                self.whilePrompting?()
                return self.shouldRelaunch
            },
            startRelaunchHelper: { [unowned self] in
                self.events.append(.startHelper)
                if self.failsToStartHelper {
                    throw HelperError.cannotStart
                }
            },
            terminate: { [unowned self] in self.events.append(.terminate) },
            showRelaunchError: { [unowned self] _ in self.events.append(.relaunchError) },
            schedulePrompt: { [unowned self] in self.scheduledPrompts.append($0) })

        init(status: RunningBundleMonitor.Status) {
            self.status = status
        }

        func checkForUpdates() {
            self.gate.checkForUpdates { self.events.append(.sparkle) }
        }

        func presentScheduledPrompt() throws {
            try #require(self.scheduledPrompts.count == 1)
            let prompt = self.scheduledPrompts.removeFirst()
            prompt()
        }
    }
}
