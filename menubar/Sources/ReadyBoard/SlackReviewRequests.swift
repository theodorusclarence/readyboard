import Foundation

let slackReviewLabel = "ask-slack-review"

enum SlackReviewState {
    case working
    case labeled
    case failed(String)
}

/// Adds the Slack review label through the user's `gh` login. The board only refreshes when
/// Work Tracker next runs, so the outcome is kept here until the board shows the label.
@MainActor
final class SlackReviewRequests: ObservableObject {
    @Published private(set) var states: [String: SlackReviewState] = [:]

    func state(for pullRequest: PullRequest) -> SlackReviewState? {
        if pullRequest.labels.contains(slackReviewLabel) { return .labeled }
        return states[pullRequest.id]
    }

    func request(_ pullRequest: PullRequest) {
        if case .working = states[pullRequest.id] { return }
        states[pullRequest.id] = .working
        let number = String(pullRequest.number)
        let repo = pullRequest.repo
        Task {
            do {
                let labels = try await gh(["pr", "view", number, "-R", repo, "--json", "labels", "-q", ".labels[].name"])
                if !labels.split(separator: "\n").contains(Substring(slackReviewLabel)) {
                    _ = try await gh(["pr", "edit", number, "-R", repo, "--add-label", slackReviewLabel])
                }
                states[pullRequest.id] = .labeled
            } catch {
                states[pullRequest.id] = .failed(error.localizedDescription)
            }
        }
    }
}

private struct GhError: LocalizedError {
    let errorDescription: String?
}

private func gh(_ arguments: [String]) async throws -> String {
    guard let executable = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else {
        throw GhError(errorDescription: "gh not found")
    }
    return try await withCheckedThrowingContinuation { continuation in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { process in
            let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if process.terminationStatus == 0 {
                continuation.resume(returning: stdout)
            } else {
                continuation.resume(throwing: GhError(errorDescription: stderr.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        do {
            try process.run()
        } catch {
            continuation.resume(throwing: error)
        }
    }
}
