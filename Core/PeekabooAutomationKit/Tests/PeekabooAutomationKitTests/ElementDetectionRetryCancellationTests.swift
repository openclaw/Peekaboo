import Testing
@testable @_spi(Testing) import PeekabooAutomationKit

@Suite(.serialized) @MainActor
struct ElementDetectionRetryCancellationTests {
    @Test
    func `cancellation during retry delay prevents a second collection`() async {
        var collectionCount = 0
        let task = Task { @MainActor in
            collectionCount += 1
            guard await ElementDetectionWebFocusRetryDelay.wait(nanoseconds: 5_000_000_000) else {
                return
            }
            collectionCount += 1
        }

        while collectionCount == 0 {
            await Task.yield()
        }
        task.cancel()
        await task.value

        #expect(collectionCount == 1)
    }

    @Test
    func `uncancelled retry delay permits the next collection`() async {
        #expect(await ElementDetectionWebFocusRetryDelay.wait(nanoseconds: 1_000_000))
    }

    @Test
    func `cancellation during collection skips discovery`() async {
        await Task { @MainActor in
            let fixture = WebFocusFixture()
            fixture.onCollection = { withUnsafeCurrentTask { $0?.cancel() } }
            await fixture.collect()
            #expect(fixture.collections == 1)
            #expect(fixture.discoveries == 0)
            #expect(fixture.presses.isEmpty)
        }.value
    }

    @Test
    func `cancellation during discovery prevents press`() async {
        await Task { @MainActor in
            let fixture = WebFocusFixture()
            fixture.onDiscovery = { withUnsafeCurrentTask { $0?.cancel() } }
            await fixture.collect()
            #expect(fixture.discoveries == 1)
            #expect(fixture.presses.isEmpty)
        }.value
    }

    @Test
    func `cancellation during receipt check prevents press`() async {
        await Task { @MainActor in
            let fixture = WebFocusFixture()
            fixture.onValidation = {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
            await fixture.collect()
            #expect(fixture.presses.isEmpty)
        }.value
    }

    @Test
    func `expired collection cannot trigger discovery`() async {
        let fixture = WebFocusFixture()
        await fixture.collect(deadline: ContinuousClock.now)
        #expect(fixture.discoveries == 0)
        #expect(fixture.presses.isEmpty)
    }
}
