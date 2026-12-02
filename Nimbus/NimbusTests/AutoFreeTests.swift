import Foundation
import Testing

@testable import Nimbus

/// #207: which downloaded files a cloud's rule frees.
@Suite("Auto free selection")
struct AutoFreeTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let gb: Int64 = 1_000_000_000

    private func file(_ id: String, _ size: Int64, daysAgo: Double?) -> MaterializedEntry {
        MaterializedEntry(identifier: id, filename: (id as NSString).lastPathComponent, size: size, isFolder: false,
                          lastUsed: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) })
    }

    private func plan(_ entries: [MaterializedEntry], pinned: Set<String> = [], days: Int? = nil, limit: Int64? = nil) -> [String] {
        AutoFree.plan(entries, pinned: pinned, rule: AutoFreeRule(unopenedDays: days, limitBytes: limit), now: now)
    }

    @Test func offFreesNothing() {
        #expect(plan([file("g:a", gb, daysAgo: 400)]).isEmpty)
    }

    @Test func ageOnly() {
        let entries = [file("g:new", gb, daysAgo: 3), file("g:old", gb, daysAgo: 40), file("g:edge", gb, daysAgo: 30)]
        #expect(plan(entries, days: 30) == ["g:old"])
        #expect(plan(entries, days: 7) == ["g:old", "g:edge"])
    }

    @Test func limitOnly() {
        let entries = [file("g:a", 4 * gb, daysAgo: 1), file("g:b", 4 * gb, daysAgo: 5), file("g:c", 4 * gb, daysAgo: 9)]
        // 12 GB, limit 10: the oldest goes, 8 GB remain.
        #expect(plan(entries, limit: 10 * gb) == ["g:c"])
        #expect(plan(entries, limit: 12 * gb).isEmpty)
    }

    @Test func stopsAtTheLimit() {
        let entries = (1...10).map { file("g:\($0)", gb, daysAgo: Double($0)) }
        #expect(plan(entries, limit: 7 * gb) == ["g:10", "g:9", "g:8"])
    }

    @Test func bothRulesFormAUnionWithoutDoubleCounting() {
        let entries = [file("g:a", 5 * gb, daysAgo: 1), file("g:b", 5 * gb, daysAgo: 2), file("g:old", 5 * gb, daysAgo: 100)]
        // Age frees "old"; 10 GB remain, which the 10 GB limit allows.
        #expect(plan(entries, days: 30, limit: 10 * gb) == ["g:old"])
        // A 6 GB limit then takes the next oldest as well.
        #expect(plan(entries, days: 30, limit: 6 * gb) == ["g:old", "g:b"])
    }

    @Test func keptFilesAndFoldersAreNeverChosen() {
        var folder = file("g:Photos", 0, daysAgo: 500)
        folder.isFolder = true
        let entries = [file("g:keep.pdf", gb, daysAgo: 500), file("g:Photos/1.jpg", gb, daysAgo: 500), folder,
                       file("g:Photoshop.psd", gb, daysAgo: 500)]
        #expect(plan(entries, pinned: ["g:keep.pdf", "g:Photos"], days: 7, limit: 0) == ["g:Photoshop.psd"])
    }

    @Test func unknownLastUseIsNeverChosen() {
        let entries = [file("g:unknown", 9 * gb, daysAgo: nil), file("g:known", gb, daysAgo: 1)]
        #expect(plan(entries, days: 7, limit: gb) == ["g:known"])
    }

    @Test func oldestFirstStableOnTies() {
        let entries = [file("g:b", gb, daysAgo: 50), file("g:a", gb, daysAgo: 50), file("g:c", gb, daysAgo: 60)]
        #expect(plan(entries, days: 7) == ["g:c", "g:a", "g:b"])
    }

    @Test func keptFilesOverTheLimitFreeEverythingElse() {
        let entries = [file("g:keep", 20 * gb, daysAgo: 1), file("g:a", gb, daysAgo: 1), file("g:b", gb, daysAgo: 2)]
        #expect(plan(entries, pinned: ["g:keep"], limit: 10 * gb) == ["g:b", "g:a"])
    }

    @Test func lastUsePicksTheLaterDateOrTheOnePresent() {
        let early = Date(timeIntervalSinceReferenceDate: 1), late = Date(timeIntervalSinceReferenceDate: 2)
        #expect(MaterializedEntry.lastUse(accessed: early, modified: late) == late)
        #expect(MaterializedEntry.lastUse(accessed: late, modified: early) == late)
        #expect(MaterializedEntry.lastUse(accessed: early, modified: nil) == early)
        #expect(MaterializedEntry.lastUse(accessed: nil, modified: late) == late)
        #expect(MaterializedEntry.lastUse(accessed: nil, modified: nil) == nil)
    }

    @Test func aRuleRoundTripsAsJSON() throws {
        let rule = AutoFreeRule(unopenedDays: 30, limitBytes: 50 * gb)
        #expect(try JSONDecoder().decode(AutoFreeRule.self, from: JSONEncoder().encode(rule)) == rule)
        #expect(AutoFreeRule().isOff)
    }
}
