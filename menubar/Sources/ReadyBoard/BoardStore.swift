import Foundation

/// Where the board comes from: the readyboard Worker, or a JSON file on disk.
enum BoardSource {
    case remote(url: URL, token: String)
    case file(URL)
}

/// Keeps the last copy of the board that parsed.
@MainActor
final class BoardStore: ObservableObject {
    @Published private(set) var board: Board?
    @Published var tab = BoardTab.ready
    @Published private(set) var latestReadFailed = false
    @Published private(set) var isRebuilding = false
    /// PRs whose review threads are being resolved, by `PullRequest.id`.
    @Published private(set) var resolving: Set<String> = []
    /// PRs whose hidden state is being saved, by `PullRequest.id`.
    @Published private(set) var hiding: Set<String> = []

    let source: BoardSource
    private var lastModified: Date?
    /// The Worker's ETag for the board last fetched, so an unchanged board comes back as a 304.
    private var etag: String?
    private var directorySource: DispatchSourceFileSystemObject?
    private var pollTimer: Timer?

    convenience init(fileURL: URL) {
        self.init(source: .file(fileURL))
    }

    /// Where the board is read from, for the empty state.
    var location: String {
        switch source {
        case let .remote(url, _): url.absoluteString
        case let .file(url): url.path
        }
    }

    /// The board as a web page: the Worker's page (signed in by its key), or the HTML beside the file.
    var pageURL: URL? {
        switch source {
        case let .remote(url, token):
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.path = "/"
            components?.queryItems = [URLQueryItem(name: "key", value: token)]
            return components?.url
        case let .file(url):
            let page = url.deletingPathExtension().appendingPathExtension("html")
            return FileManager.default.fileExists(atPath: page.path) ? page : nil
        }
    }

    init(source: BoardSource) {
        self.source = source
        switch source {
        case .remote:
            Task { await fetch() }
            pollTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
                Task { await self?.fetch() }
            }
        case let .file(url):
            reloadFile(url)
            watchDirectory(of: url)
            pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.reloadFileIfChanged(url) }
            }
        }
    }

    /// Fetches now, e.g. when the popover opens, instead of waiting for the next poll.
    func refresh() {
        if case .remote = source { Task { await fetch() } }
    }

    /// Whether the board can be rebuilt on demand (only the Worker can).
    var canRebuild: Bool {
        if case .remote = source { return true }
        return false
    }

    /// Asks the Worker to rebuild from GitHub now and shows the result.
    func rebuild() async {
        guard case let .remote(url, token) = source, !isRebuilding else { return }
        isRebuilding = true
        defer { isRebuilding = false }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/refresh"
        components?.query = nil
        guard let refreshURL = components?.url else { return }
        var request = URLRequest(url: refreshURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        authorize(&request, token: token)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                latestReadFailed = true
                return
            }
            apply(data)
        } catch {
            latestReadFailed = true
        }
    }

    /// Hides or unhides a PR on the Worker, then shows the updated board.
    func setHidden(_ pullRequest: PullRequest, _ hide: Bool) async {
        guard case let .remote(url, token) = source, !hiding.contains(pullRequest.id) else { return }
        hiding.insert(pullRequest.id)
        defer { hiding.remove(pullRequest.id) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/hide"
        components?.query = nil
        guard let hideURL = components?.url else { return }
        var request = URLRequest(url: hideURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        authorize(&request, token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["repo": pullRequest.repo, "number": pullRequest.number, "hidden": hide])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                latestReadFailed = true
                return
            }
            apply(data)
        } catch {
            latestReadFailed = true
        }
    }

    /// Resolves every open review thread on a PR through the Worker, then shows the rebuilt board.
    func resolveThreads(_ pullRequest: PullRequest) async {
        guard case let .remote(url, token) = source, !resolving.contains(pullRequest.id) else { return }
        resolving.insert(pullRequest.id)
        defer { resolving.remove(pullRequest.id) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = "/resolve"
        components?.query = nil
        guard let resolveURL = components?.url else { return }
        var request = URLRequest(url: resolveURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "POST"
        authorize(&request, token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["repo": pullRequest.repo, "number": pullRequest.number])
        struct Result: Decodable { let board: Board }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let result = try? JSONDecoder().decode(Result.self, from: data) else {
                latestReadFailed = true
                return
            }
            board = result.board
            latestReadFailed = false
        } catch {
            latestReadFailed = true
        }
    }

    private func fetch() async {
        guard case let .remote(url, token) = source else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        authorize(&request, token: token)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            // Unchanged since the last poll: skip the download and the redraw.
            if http?.statusCode == 304 {
                latestReadFailed = false
                return
            }
            guard http?.statusCode == 200 else {
                latestReadFailed = true
                return
            }
            apply(data)
            etag = latestReadFailed ? nil : http?.value(forHTTPHeaderField: "ETag")
        } catch {
            latestReadFailed = true
        }
    }

    /// The board key, plus a Cloudflare Access service token when one is set
    /// (`defaults write com.theodorusclarence.readyboard accessClientId …` and `accessClientSecret …`).
    private func authorize(_ request: inout URLRequest, token: String) {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "accessClientId"), let secret = defaults.string(forKey: "accessClientSecret") {
            request.setValue(id, forHTTPHeaderField: "CF-Access-Client-Id")
            request.setValue(secret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
    }

    private func apply(_ data: Data) {
        do {
            board = try JSONDecoder().decode(Board.self, from: data)
            latestReadFailed = false
        } catch {
            latestReadFailed = true
        }
    }

    /// A writer may replace the file with an atomic rename, which a watch on the
    /// file itself would miss, so the watch is on the folder. The poll covers in-place writes.
    private func watchDirectory(of fileURL: URL) {
        let fd = open(fileURL.deletingLastPathComponent().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in self?.reloadFileIfChanged(fileURL) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        directorySource = source
    }

    private func reloadFileIfChanged(_ fileURL: URL) {
        let modified = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
        guard modified != lastModified else { return }
        reloadFile(fileURL)
    }

    private func reloadFile(_ fileURL: URL) {
        lastModified = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate] as? Date
        guard let data = try? Data(contentsOf: fileURL) else {
            board = nil
            latestReadFailed = false
            return
        }
        apply(data)
    }
}
