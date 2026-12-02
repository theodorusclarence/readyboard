import Foundation

struct Board: Decodable {
    let generatedAt: String
    let generatedAtLabel: String
    /// Third-party approved.
    let ready: [PullRequest]
    /// Devin PRs you approved, no third-party approval yet.
    let stackReady: [PullRequest]
    /// Devin PRs you haven't approved yet.
    let needsYourPrecheck: [PullRequest]
    /// Non-Devin PRs waiting on review.
    let needsReview: [PullRequest]
    let draft: [PullRequest]
    /// PRs you hid, by the bucket they'd otherwise show in. The lists above leave them out.
    let hiddenReady: [PullRequest]
    let hiddenShare: [PullRequest]
    let hiddenPrecheck: [PullRequest]
    let hiddenDraft: [PullRequest]

    var generatedDate: Date? {
        parseISODate(generatedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, generatedAtLabel, ready, stackReady, needsYourPrecheck, needsReview, draft
    }

    /// Older boards lack the Devin buckets (and could lack any list), so missing lists decode as empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decode(String.self, forKey: .generatedAt)
        generatedAtLabel = try c.decode(String.self, forKey: .generatedAtLabel)
        func list(_ key: CodingKeys) throws -> [PullRequest] { try c.decodeIfPresent([PullRequest].self, forKey: key) ?? [] }
        let (ready, hiddenReady) = split(try list(.ready))
        let (stackReady, hiddenStackReady) = split(try list(.stackReady))
        let (needsYourPrecheck, hiddenPrecheck) = split(try list(.needsYourPrecheck))
        let (needsReview, hiddenNeedsReview) = split(try list(.needsReview))
        let (draft, hiddenDraft) = split(try list(.draft))
        self.ready = ready
        self.stackReady = stackReady
        self.needsYourPrecheck = needsYourPrecheck
        self.needsReview = needsReview
        self.draft = draft
        self.hiddenReady = hiddenReady
        self.hiddenShare = hiddenStackReady + hiddenNeedsReview
        self.hiddenPrecheck = hiddenPrecheck
        self.hiddenDraft = hiddenDraft
    }
}

/// Splits a list into (shown, hidden).
private func split(_ pullRequests: [PullRequest]) -> ([PullRequest], [PullRequest]) {
    (pullRequests.filter { $0.hidden != true }, pullRequests.filter { $0.hidden == true })
}

struct PullRequest: Decodable, Identifiable {
    let number: Int
    let title: String
    let repo: String
    let repoShort: String
    let githubUrl: URL
    let devinSessionUrl: URL?
    var slackTriggerUrl: URL? = nil
    var slackReviewUrl: URL? = nil
    var unresolvedThreads: Int? = nil
    var checks: Checks? = nil
    var hidden: Bool? = nil
    let thirdPartyApprovers: [String]
    let labels: [String]
    var isDevin: Bool? = nil
    var selfApproved: Bool? = nil
    // Re-check fields. Optional so boards written before they existed still decode.
    var commentedButNotApproved: Bool? = nil
    var lastCommentAt: String? = nil
    var lastPushAt: String? = nil

    var id: String { "\(repoShort)#\(number)" }

    /// Someone commented without approving and Devin pushed since, so you should
    /// re-check before asking for a re-review.
    var needsRecheck: Bool {
        guard isDevin != false, commentedButNotApproved == true,
              let comment = lastCommentAt.flatMap(parseISODate),
              let push = lastPushAt.flatMap(parseISODate) else { return false }
        return push > comment
    }

    var badge: String? {
        switch isDevin {
        case true?:
            if needsRecheck { return "Devin · re-check" }
            if selfApproved == true { return "Devin · you ✓" }
            if selfApproved == false { return "Devin · needs you" }
            return "Devin"
        case false?:
            return "yours"
        case nil:
            return nil
        }
    }
}

/// Made once: `needsRecheck` parses dates for every row on every redraw, and a formatter is costly to create.
private let isoFormatter = ISO8601DateFormatter()
private let isoFractionalFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

private func parseISODate(_ string: String) -> Date? {
    isoFormatter.date(from: string) ?? isoFractionalFormatter.date(from: string)
}

extension Board {
    /// Devin PRs updated since a non-approving comment, waiting on your re-check.
    var recheck: [PullRequest] { (needsYourPrecheck + stackReady).filter(\.needsRecheck) }
    /// Share = what you send to others for review.
    var shareStackReady: [PullRequest] { stackReady.filter { !$0.needsRecheck } }
    var shareYours: [PullRequest] { needsReview }
    var shareCount: Int { shareStackReady.count + shareYours.count }
    var precheck: [PullRequest] { needsYourPrecheck.filter { !$0.needsRecheck } }
    var precheckCount: Int { recheck.count + precheck.count }
}

struct Checks: Decodable {
    let fail: Int
}

struct RepoGroup: Identifiable {
    let repo: String
    let pullRequests: [PullRequest]

    var id: String { repo }
}

/// Groups keep the order repos first appear in, which is the order the Worker's rules.json lists them.
func groupByRepo(_ pullRequests: [PullRequest]) -> [RepoGroup] {
    var order: [String] = []
    for pullRequest in pullRequests where !order.contains(pullRequest.repoShort) { order.append(pullRequest.repoShort) }
    let groups = Dictionary(grouping: pullRequests, by: \.repoShort)
    return order.map { repo in RepoGroup(repo: repo, pullRequests: groups[repo, default: []].sorted { $0.number < $1.number }) }
}

func markdownList(_ groups: [RepoGroup]) -> String {
    groups.flatMap(\.pullRequests)
        .map { "- [#\($0.number)](\($0.githubUrl.absoluteString)) - \($0.title)" }
        .joined(separator: "\n")
}
