import Foundation
import Testing
@testable import RadialConvert

struct RecentJobTests {
    private func job(_ names: [String]) -> RecentJob {
        RecentJob(result: ConversionResult(message: "Done", outputs: names.map { URL(fileURLWithPath: "/tmp/\($0)") }))
    }

    @Test func newestFirstAndCapped() {
        var list: [RecentJob] = []
        for index in 0..<(RecentJob.limit + 2) { list = RecentJob.adding(job(["\(index).jpg"]), to: list) }
        #expect(list.count == RecentJob.limit)
        #expect(list.first?.title == "\(RecentJob.limit + 1).jpg")
    }

    @Test func jobsWithoutFilesAreNotListed() {
        #expect(RecentJob.adding(job([]), to: []).isEmpty)
    }

    @Test func batchTitleCountsTheRest() {
        #expect(job(["a.jpg", "b.jpg", "c.jpg"]).title == "a.jpg + 2 more")
    }

    @Test func undoOfMissingFilesSaysSoInsteadOfFailing() {
        let result = OutputTrash.moveToTrash([URL(fileURLWithPath: "/tmp/RadialConvertTests-missing-\(UUID().uuidString)")])
        #expect(result.failed == 0)
        #expect(result.message == "Already removed")
    }
}
