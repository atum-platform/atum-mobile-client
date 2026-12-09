import Observation
import XCTest
@testable import AtumChat

@available(macOS 14.0, iOS 17.0, *)
@MainActor
@Observable
private final class MemoSource {
    var number = 0
    var unrelated = 0
    var other: MemoSource?
}

/// Owns a memo the way the app model does: the memo's closure holds it weakly.
@available(macOS 14.0, iOS 17.0, *)
@MainActor
private final class MemoOwner {
    let source = MemoSource()
    private(set) var builds = 0
    private(set) lazy var memo = ObservedMemo<Int> { [weak self] in
        guard let self else { return -1 }
        self.builds += 1
        return self.source.number
    }
}

@available(macOS 14.0, iOS 17.0, *)
@MainActor
final class ObservedMemoTests: XCTestCase {
    private var builds = 0

    override func setUp() async throws {
        builds = 0
    }

    /// The memo tells its readers on the main-actor turn after a change.
    private func settle() async {
        for _ in 0..<8 { await Task.yield() }
    }

    private func memo(of source: MemoSource, _ value: @escaping @MainActor (MemoSource) -> Int = { $0.number })
        -> ObservedMemo<Int> {
        ObservedMemo { [weak self] in
            self?.builds += 1
            return value(source)
        }
    }

    /// How often a reader of a value the memo already holds is told to read
    /// again. Like a view, it reads once more each time it is told.
    private func invalidations(of memo: ObservedMemo<Int>) -> () -> Int {
        _ = memo.value
        let count = OSAllocatedUnfairLockBox()
        func track() {
            withObservationTracking { _ = memo.value } onChange: {
                count.increment()
                Task { @MainActor in track() }
            }
        }
        track()
        return { count.value }
    }

    func testBuildsOnFirstReadAndThenServesTheSameValue() {
        let source = MemoSource()
        let memo = memo(of: source)
        XCTAssertEqual(builds, 0, "nothing is built before the first read")
        XCTAssertEqual(memo.value, 0)
        XCTAssertEqual(memo.value, 0)
        XCTAssertEqual(memo.value, 0)
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(memo.revision, 0)
    }

    func testRebuildsOncePerInputChange() async {
        let source = MemoSource()
        let memo = memo(of: source)
        _ = memo.value

        source.number = 1
        XCTAssertEqual(memo.value, 1, "a read after a change is never the old value")
        XCTAssertEqual(memo.value, 1)
        await settle()
        XCTAssertEqual(memo.value, 1)
        XCTAssertEqual(builds, 2)

        // Several changes in one turn are one rebuild.
        source.number = 2
        source.number = 3
        source.number = 4
        await settle()
        XCTAssertEqual(memo.value, 4)
        XCTAssertEqual(builds, 3)
    }

    func testAnUnrelatedPropertyDoesNotRebuild() async {
        let source = MemoSource()
        let memo = memo(of: source)
        let told = invalidations(of: memo)
        XCTAssertEqual(builds, 1)

        source.unrelated = 1
        source.unrelated = 2
        await settle()

        XCTAssertEqual(memo.value, 0)
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(memo.revision, 0)
        XCTAssertEqual(told(), 0)
    }

    func testRevisionMovesOnlyWhenTheValueDiffers() async {
        let source = MemoSource()
        let memo = memo(of: source) { $0.number / 10 }
        let told = invalidations(of: memo)

        // The input changed, the value did not: built again, nobody told.
        source.number = 5
        await settle()
        XCTAssertEqual(builds, 2)
        XCTAssertEqual(memo.revision, 0)
        XCTAssertEqual(told(), 0)
        source.number = 9
        await settle()
        XCTAssertEqual(builds, 3)
        XCTAssertEqual(told(), 0)

        source.number = 10
        await settle()
        XCTAssertEqual(builds, 4)
        XCTAssertEqual(memo.revision, 1)
        XCTAssertEqual(told(), 1)
        XCTAssertEqual(memo.value, 1)
        XCTAssertEqual(builds, 4, "the reader got the value the memo already built")
    }

    func testAReaderThatRebuildsStillTellsTheOthersOnce() async {
        let source = MemoSource()
        let memo = memo(of: source)
        let told = invalidations(of: memo)

        source.number = 7
        // A view that reads before the memo's own turn rebuilds it there.
        XCTAssertEqual(memo.value, 7)
        XCTAssertEqual(memo.revision, 0, "never moved inside a read")
        await settle()

        XCTAssertEqual(memo.revision, 1)
        XCTAssertEqual(told(), 1)
        XCTAssertEqual(builds, 2)
    }

    func testFollowsAReplacedInputObject() async {
        let source = MemoSource()
        let first = MemoSource()
        first.number = 1
        source.other = first
        let memo = memo(of: source) { $0.other?.number ?? -1 }
        XCTAssertEqual(memo.value, 1)

        // Session replacement: the old object's changes stop counting.
        let second = MemoSource()
        second.number = 2
        source.other = second
        await settle()
        XCTAssertEqual(memo.value, 2)
        let afterSwap = builds

        first.number = 99
        await settle()
        XCTAssertEqual(builds, afterSwap)
        XCTAssertEqual(memo.value, 2)

        second.number = 3
        await settle()
        XCTAssertEqual(memo.value, 3)

        source.other = nil
        await settle()
        XCTAssertEqual(memo.value, -1)
    }

    /// The reader whose own read rebuilt the value is not run again for it:
    /// it tracks the inputs for that pass, and hears of the next change.
    func testAReaderThatRebuiltTracksTheInputsItself() async {
        let source = MemoSource()
        let memo = memo(of: source)
        let told = OSAllocatedUnfairLockBox()
        withObservationTracking { XCTAssertEqual(memo.value, 0) } onChange: { told.increment() }
        XCTAssertEqual(builds, 1)

        source.unrelated = 1
        XCTAssertEqual(told.value, 0)
        source.number = 1
        XCTAssertEqual(told.value, 1, "told by the input, before the memo's own turn")
        await settle()
        XCTAssertEqual(memo.revision, 1)
        XCTAssertEqual(builds, 2)
    }

    func testResetForgetsTheValueAndTellsEveryReader() async {
        let source = MemoSource()
        let memo = memo(of: source)
        memo.reset()
        XCTAssertEqual(memo.resets, 0, "nobody held a value yet")
        XCTAssertEqual(builds, 0)

        // One reader of a held value, one whose own read rebuilt it.
        let rebuilt = OSAllocatedUnfairLockBox()
        withObservationTracking { _ = memo.value } onChange: { rebuilt.increment() }
        let told = invalidations(of: memo)
        XCTAssertEqual(builds, 1)

        memo.reset()
        XCTAssertEqual(memo.resets, 1)
        XCTAssertEqual(memo.revision, 0)
        XCTAssertEqual(rebuilt.value, 1)
        await settle()
        XCTAssertEqual(told(), 1)
        XCTAssertEqual(builds, 2, "the told reader read again, once")
        XCTAssertEqual(memo.value, 0)
        XCTAssertEqual(builds, 2)
    }

    func testResetWithNoReaderBuildsNothingUntilRead() async {
        let source = MemoSource()
        let memo = memo(of: source)
        _ = memo.value
        memo.reset()
        // The change callback of the forgotten value still arrives.
        source.number = 9
        await settle()
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(memo.revision, 0)
        XCTAssertEqual(memo.value, 9)
        XCTAssertEqual(builds, 2)
    }

    func testOwnerAndMemoAreReleased() async {
        var owner: MemoOwner? = MemoOwner()
        weak var weakOwner = owner
        weak var weakMemo = owner?.memo
        let source = owner!.source
        XCTAssertEqual(owner?.memo.value, 0)
        source.number = 1
        XCTAssertEqual(owner?.memo.value, 1)

        owner = nil
        XCTAssertNil(weakOwner)
        XCTAssertNil(weakMemo)

        // The change callback of a memo that is gone does nothing.
        source.number = 2
        await settle()
    }
}

/// A counter the Sendable change callback can write.
private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
