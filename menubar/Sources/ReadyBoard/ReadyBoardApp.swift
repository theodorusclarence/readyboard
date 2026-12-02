import AppKit
import Combine
import SwiftUI

/// Read when no Worker is set up: a board.json written there by `worker/scripts/local.ts` or anything else.
private let defaultBoardPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ReadyBoard/board.json").path
private let statusItemName = "ReadyBoard"

/// The Worker when `boardURL` and `boardToken` are set
/// (`defaults write com.theodorusclarence.readyboard boardURL https://…/board.json`), else the local file.
private func boardSource() -> BoardSource {
    let defaults = UserDefaults.standard
    if let url = defaults.string(forKey: "boardURL").flatMap(URL.init(string:)),
       let token = defaults.string(forKey: "boardToken"), !token.isEmpty {
        return .remote(url: url, token: token)
    }
    return .file(URL(fileURLWithPath: defaults.string(forKey: "boardPath") ?? defaultBoardPath))
}

/// Slack thread links open straight in the Slack app, skipping the browser's redirect page.
private func openLink(_ url: URL) {
    NSWorkspace.shared.open(slackDeepLink(url) ?? url)
}

/// Slack.app ignores https archive links, so turn
/// https://<domain>.slack.com/archives/<channel>/p<ts> into slack://channel?team=…&id=…&message=…
/// Returns nil for other links, or when the workspace isn't signed in to Slack.app.
private func slackDeepLink(_ url: URL) -> URL? {
    guard let host = url.host, host.hasSuffix(".slack.com"),
          let team = slackTeams()[String(host.dropLast(".slack.com".count))] else { return nil }
    let parts = url.pathComponents  // ["/", "archives", channel, "p1796019371471979"]
    guard parts.count >= 3, parts[1] == "archives" else { return nil }
    var items = [URLQueryItem(name: "team", value: team), URLQueryItem(name: "id", value: parts[2])]
    if parts.count >= 4, parts[3].hasPrefix("p"), parts[3].count > 7 {
        let digits = parts[3].dropFirst()
        items.append(URLQueryItem(name: "message", value: "\(digits.dropLast(6)).\(digits.suffix(6))"))
    }
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if let thread = query.first(where: { $0.name == "thread_ts" })?.value {
        items.append(URLQueryItem(name: "thread_ts", value: thread))
    }
    var link = URLComponents()
    link.scheme = "slack"
    link.host = "channel"
    link.queryItems = items
    return link.url
}

/// Workspace domain → team ID, from Slack.app's own list of signed-in workspaces.
private func slackTeams() -> [String: String] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let paths = [
        "Library/Application Support/Slack/storage/root-state.json",
        "Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack/storage/root-state.json",
    ]
    for path in paths {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(path)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let workspaces = root["workspaces"] as? [String: [String: Any]] else { continue }
        var teams: [String: String] = [:]
        for (id, workspace) in workspaces {
            if let domain = workspace["domain"] as? String { teams[domain] = id }
        }
        return teams
    }
    return [:]
}

/// A plain AppKit app: a SwiftUI `App` needs a scene, and its only candidate here (an empty
/// Settings scene) opened as a blank window on launch and on reopen.
@main
enum ReadyBoardMain {
    @MainActor private static let delegate = AppDelegate()

    @MainActor static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}

/// NSPopover instead of MenuBarExtra: MenuBarExtra's window keeps its bottom edge
/// when the list shrinks, so it detaches from the menu bar.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var store: BoardStore!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var subscription: AnyCancellable?
    private var outsideClicks: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = BoardStore(source: boardSource())

        // Without a saved position a new item lands at the far left, where Thaw hides it.
        let positionKey = "NSStatusItem Preferred Position \(statusItemName)"
        if UserDefaults.standard.object(forKey: positionKey) == nil {
            UserDefaults.standard.set(300, forKey: positionKey)
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = statusItemName
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "arrow.triangle.merge", accessibilityDescription: "Ready to merge")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover)
        }

        let hosting = NSHostingController(rootView: BoardView(store: store) { [weak self] url in
            openLink(url)
            self?.popover.performClose(nil)
        })
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self

        subscription = store.$board.sink { [weak self] board in
            self?.statusItem.button?.title = board.map { " \($0.ready.count)" } ?? " —"
        }
    }

    /// Opening the app again (Spotlight, Finder, Raycast) shows the popover.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePopover() }
        return false
    }

    /// `open "readyboard://snapshot?tab=share"` opens the popover on that tab and saves what it
    /// draws to ~/Library/Caches/ReadyBoard/snapshot.png. The app draws its own window, so this
    /// needs no Screen Recording permission. The path is fixed so a link can't write elsewhere.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "readyboard" && url.host == "snapshot" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let tab = query.first(where: { $0.name == "tab" })?.value.flatMap(BoardTab.init) { store.tab = tab }
            let wasShown = popover.isShown
            if !wasShown { togglePopover() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.saveSnapshot()
                if !wasShown { self?.popover.performClose(nil) }
            }
        }
    }

    private func saveSnapshot() {
        guard let view = popover.contentViewController?.view.window?.contentView?.superview
            ?? popover.contentViewController?.view,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ReadyBoard")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("snapshot.png"))
    }

    /// `.transient` alone stops closing the popover once a row menu has been open, so a click in
    /// any other app closes it too. A global monitor only sees other apps' events.
    func popoverDidShow(_ notification: Notification) {
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
