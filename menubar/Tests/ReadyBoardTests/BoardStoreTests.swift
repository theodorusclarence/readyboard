import XCTest
@testable import ReadyBoard

@MainActor
final class BoardStoreTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("ready-to-merge.json") }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testMissingFileHasNoBoard() {
        let store = BoardStore(fileURL: file)
        XCTAssertNil(store.board)
        XCTAssertFalse(store.latestReadFailed)
    }

    func testDecodesTheRealBoard() throws {
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ReadyBoard/board.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: real.path))
        let store = BoardStore(fileURL: real)
        XCTAssertNotNil(store.board)
        XCTAssertNotNil(store.board?.generatedDate)
    }

    func testRealBoardDevinBucketsMatchCounts() throws {
        let real = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ReadyBoard/board.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: real.path))
        let data = try Data(contentsOf: real)
        let board = try JSONDecoder().decode(Board.self, from: data)
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let counts = raw?["counts"] as? [String: Int] ?? [:]
        XCTAssertEqual(board.ready.count, counts["ready"] ?? board.ready.count)
        XCTAssertEqual(board.stackReady.count, counts["stackReady"] ?? 0)
        XCTAssertEqual(board.needsYourPrecheck.count, counts["needsYourPrecheck"] ?? 0)
        XCTAssertEqual(board.needsReview.count, counts["needsReview"] ?? board.needsReview.count)
        XCTAssertEqual(board.draft.count, counts["draft"] ?? board.draft.count)
        XCTAssertTrue(board.stackReady.allSatisfy { $0.selfApproved == true })
        XCTAssertTrue(board.needsYourPrecheck.allSatisfy { $0.selfApproved != true })
    }

    func testOldBoardWithoutDevinBucketsDecodes() throws {
        let json = #"{"generatedAt":"2026-09-29T16:50:09+07:00","generatedAtLabel":"now","ready":[],"needsReview":[],"draft":[]}"#
        let board = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        XCTAssertTrue(board.stackReady.isEmpty)
        XCTAssertTrue(board.needsYourPrecheck.isEmpty)
    }

    func testBadges() {
        var row = pr(1, "dashboard")
        XCTAssertNil(row.badge)
        row.isDevin = false
        XCTAssertEqual(row.badge, "yours")
        row.isDevin = true
        row.selfApproved = true
        XCTAssertEqual(row.badge, "Devin · you ✓")
        row.selfApproved = false
        XCTAssertEqual(row.badge, "Devin · needs you")
    }

    func testRecheckNeedsPushAfterComment() {
        var row = pr(1, "dashboard")
        row.isDevin = true
        XCTAssertFalse(row.needsRecheck)
        row.commentedButNotApproved = true
        row.lastCommentAt = "2026-10-05T10:00:00Z"
        row.lastPushAt = "2026-10-05T09:00:00Z"
        XCTAssertFalse(row.needsRecheck)
        row.lastPushAt = "2026-10-05T11:00:00.123Z"
        XCTAssertTrue(row.needsRecheck)
        XCTAssertEqual(row.badge, "Devin · re-check")
    }

    func testShareCombinesStackReadyAndNeedsReview() throws {
        let row = #"{"number":1,"title":"t","repo":"r","repoShort":"web","githubUrl":"https://x/1","devinSessionUrl":null,"thirdPartyApprovers":[],"labels":[]}"#
        let json = #"{"generatedAt":"2026-09-29T16:50:09+07:00","generatedAtLabel":"now","ready":[],"stackReady":[\#(row)],"needsYourPrecheck":[\#(row),\#(row)],"needsReview":[\#(row)],"draft":[]}"#
        let board = try JSONDecoder().decode(Board.self, from: Data(json.utf8))
        XCTAssertEqual(board.shareCount, 2)
        XCTAssertEqual(board.precheckCount, 2)
        XCTAssertTrue(board.recheck.isEmpty)
    }

    func testPicksUpAtomicReplaceAndKeepsLastGoodBoard() async throws {
        try write(readyNumbers: [3, 1])
        let store = BoardStore(fileURL: file)
        XCTAssertEqual(store.board?.ready.count, 2)

        try write(readyNumbers: [1, 2, 3], atomically: true)
        await waitUntil { store.board?.ready.count == 3 }

        try Data("{broken".utf8).write(to: file)
        await waitUntil { store.latestReadFailed }
        XCTAssertEqual(store.board?.ready.count, 3)

        try FileManager.default.removeItem(at: file)
        await waitUntil { store.board == nil }
    }

    func testGroupsKeepTheWorkersRepoOrderAndSortByNumber() {
        let groups = groupByRepo([pr(11194, "web"), pr(98, "api"), pr(11179, "web")])
        XCTAssertEqual(groups.map(\.repo), ["web", "api"])
        XCTAssertEqual(groups[0].pullRequests.map(\.number), [11179, 11194])
    }

    func testMarkdownListFollowsGroupOrder() {
        let groups = groupByRepo([pr(11194, "web"), pr(98, "api")])
        XCTAssertEqual(markdownList(groups), """
        - [#11194](https://github.com/pr/11194) - t 11194
        - [#98](https://github.com/pr/98) - t 98
        """)
    }

    private func pr(_ number: Int, _ repo: String) -> PullRequest {
        PullRequest(number: number, title: "t \(number)", repo: "acme/\(repo)", repoShort: repo, githubUrl: URL(string: "https://github.com/pr/\(number)")!, devinSessionUrl: nil, thirdPartyApprovers: [], labels: [])
    }

    private func write(readyNumbers: [Int], atomically: Bool = false) throws {
        let rows = readyNumbers.map {
            #"{"number":\#($0),"title":"t","repo":"acme/web-app","repoShort":"web","githubUrl":"https://github.com/x/\#($0)","devinSessionUrl":null,"thirdPartyApprovers":["a"],"labels":[]}"#
        }
        let json = #"{"generatedAt":"2026-09-29T16:50:09+07:00","generatedAtLabel":"now","ready":[\#(rows.joined(separator: ","))],"needsReview":[],"draft":[]}"#
        try Data(json.utf8).write(to: file, options: atomically ? .atomic : [])
    }

    private func waitUntil(timeout: TimeInterval = 6, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(condition())
    }
}
