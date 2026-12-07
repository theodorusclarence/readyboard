import AppKit
import ServiceManagement
import SwiftUI

enum BoardTab: String {
    case ready
    case share
    case precheck
    case draft
}

/// The popover: a title bar, the tab picker, and each tab's PRs in rounded inset groups.
/// Every row's actions live in its ⋯ menu (also on right-click).
struct BoardView: View {
    @ObservedObject var store: BoardStore
    @StateObject private var slackReviews = SlackReviewRequests()
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(store: store, open: open)
            if let board = store.board {
                Picker("", selection: $store.tab) {
                    Text(verbatim: "Ready \(board.ready.count)").tag(BoardTab.ready)
                    Text(verbatim: "Share \(board.shareCount)").tag(BoardTab.share)
                    Text(verbatim: "Pre-check \(board.precheckCount)").tag(BoardTab.precheck)
                    Text(verbatim: "Drafts \(board.draft.count)").tag(BoardTab.draft)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
                content(board)
            } else {
                Placeholder(title: "No board yet", detail: store.location)
            }
            Footer(store: store, open: open)
        }
        .frame(width: 420)
        // The popover material is see-through; over a white window that washes out the
        // secondary text, so back the content with a nearly solid window color.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.94).padding(-20))
        .environmentObject(store)
        .environmentObject(slackReviews)
    }

    @ViewBuilder
    private func content(_ board: Board) -> some View {
        let tab = store.tab
        let sections: [ListSection] = switch tab {
        case .ready:
            [ListSection(title: "", pullRequests: board.ready)]
        case .share:
            [
                ListSection(title: "Stack-ready · you ✓", pullRequests: board.shareStackReady, copyable: true),
                ListSection(title: "Yours · waiting on review", pullRequests: board.shareYours, copyable: true),
            ]
        case .precheck:
            [
                ListSection(title: "Re-check · updated since comments", pullRequests: board.recheck),
                ListSection(title: "Needs your pre-check", pullRequests: board.precheck),
            ]
        case .draft:
            [ListSection(title: "", pullRequests: board.draft)]
        }
        let hidden: [PullRequest] = switch tab {
        case .ready: board.hiddenReady
        case .share: board.hiddenShare
        case .precheck: board.hiddenPrecheck
        case .draft: board.hiddenDraft
        }
        if sections.allSatisfy(\.pullRequests.isEmpty) {
            let (title, detail) = emptyText(tab)
            Placeholder(title: title, detail: detail)
        }
        PullRequestList(sections: sections, hidden: hidden, tab: tab, open: open)
    }

    private func emptyText(_ tab: BoardTab) -> (String, String) {
        switch tab {
        case .ready: ("Nothing ready to merge", "PRs land here once someone else approves them.")
        case .share: ("Nothing to share", "Your PRs out of draft and Devin PRs you approved show up here.")
        case .precheck: ("No pre-checks waiting", "Devin PRs assigned to you show up here first.")
        case .draft: ("No drafts", "Draft PRs you or Devin open show up here.")
        }
    }
}

private struct ListSection: Identifiable {
    let title: String
    let pullRequests: [PullRequest]
    var copyable = false

    init(title: String, pullRequests: [PullRequest], copyable: Bool = false) {
        self.title = title
        self.pullRequests = groupByRepo(pullRequests).flatMap(\.pullRequests)
        self.copyable = copyable
    }

    var id: String { title }
}

private struct Header: View {
    @ObservedObject var store: BoardStore
    let open: (URL) -> Void
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 2) {
            Text("Ready Board")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            Spacer()
            if store.canRebuild {
                Button {
                    Task { await store.rebuild() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(store.isRebuilding ? 360 : 0))
                        .animation(store.isRebuilding ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                                   value: store.isRebuilding)
                }
                .buttonStyle(IconButtonStyle())
                .disabled(store.isRebuilding)
                .keyboardShortcut("r")
                .help("Refresh (⌘R)")
            }
            Menu {
                if let pageURL = store.pageURL {
                    Button("Open Board Page…") { open(pageURL) }
                }
                Toggle("Launch at Login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                Divider()
                Button("Quit Ready Board") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(IconButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .foregroundStyle(.secondary)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct Placeholder: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: title).font(.body.weight(.semibold))
            Text(verbatim: detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 24)
    }
}

private struct PullRequestList: View {
    let sections: [ListSection]
    let hidden: [PullRequest]
    let tab: BoardTab
    let open: (URL) -> Void
    @State private var showHidden = false

    var body: some View {
        let visible = sections.filter { !$0.pullRequests.isEmpty }
        let titled = visible.count > 1 || visible.contains(where: \.copyable)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { section in
                    if titled {
                        SectionHeader(title: section.title.isEmpty ? "Ready to share" : section.title,
                                      copyText: section.copyable ? markdownList(groupByRepo(section.pullRequests)) : nil)
                    }
                    InsetGroup(pullRequests: section.pullRequests, tab: tab, open: open)
                }
                if !hidden.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { showHidden.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(showHidden ? 90 : 0))
                            Text("Hidden")
                            Text(verbatim: "\(hidden.count)").fontWeight(.regular).monospacedDigit()
                            Spacer()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 12)
                        .padding(.bottom, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showHidden {
                        InsetGroup(pullRequests: hidden.sorted { ($0.repoShort, $0.number) < ($1.repoShort, $1.number) },
                                   tab: tab, open: open)
                            .opacity(0.6)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        // A list that fits doesn't rubber-band.
        .scrollBounceBehavior(.basedOnSize)
        .modifier(EdgeFade())
        .frame(maxHeight: 500)
        .fixedSize(horizontal: false, vertical: true)
        // Each tab starts at the top with fresh fade state.
        .id(tab)
    }
}

/// Fades an edge only while there is more to scroll past it, and with a mask, so the popover
/// shows through. The strip under the overlay scroller stays unmasked so the thumb never fades.
private struct EdgeFade: ViewModifier {
    @State private var hidden = Hidden()
    private let band: CGFloat = 40
    private let travel: CGFloat = 24
    private let scrollerWidth: CGFloat = 10

    private struct Hidden: Equatable {
        var above: CGFloat = 0
        var below: CGFloat = 0
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollGeometryChange(for: Hidden.self) { geometry in
                    Hidden(above: geometry.visibleRect.minY,
                           below: geometry.contentSize.height - geometry.visibleRect.maxY)
                } action: { _, value in
                    hidden = value
                }
                .mask { mask }
        } else {
            content
        }
    }

    private var mask: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(1 - strength(hidden.above)), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: band)
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(1 - strength(hidden.below))], startPoint: .top, endPoint: .bottom)
                    .frame(height: band)
            }
            Rectangle().frame(width: scrollerWidth)
        }
    }

    /// 0 at the end of the scroll, full once `travel` points are hidden past the edge.
    private func strength(_ hiddenPoints: CGFloat) -> Double {
        min(max(hiddenPoints, 0) / travel, 1)
    }
}

private struct SectionHeader: View {
    let title: String
    let copyText: String?
    @State private var copied = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let copyText {
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 5)
    }
}

/// Rows in one rounded group, with hairline separators inset to the text.
private struct InsetGroup: View {
    let pullRequests: [PullRequest]
    let tab: BoardTab
    let open: (URL) -> Void

    /// The hovered row; the separators on either side of it fade out, as in macOS lists.
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(pullRequests.enumerated()), id: \.element.id) { index, pullRequest in
                if index > 0 {
                    let touchesHover = hovered == pullRequest.id || hovered == pullRequests[index - 1].id
                    Divider()
                        .padding(.leading, 10)
                        .padding(.trailing, 6)
                        .opacity(touchesHover ? 0 : 1)
                }
                PullRequestRow(pullRequest: pullRequest, tab: tab, open: open, hovered: $hovered)
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }
}

private struct PullRequestRow: View {
    let pullRequest: PullRequest
    let tab: BoardTab
    let open: (URL) -> Void
    @Binding var hovered: String?
    @EnvironmentObject private var store: BoardStore
    @EnvironmentObject private var slackReviews: SlackReviewRequests

    private var hovering: Bool { hovered == pullRequest.id }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                (Text(verbatim: "#\(pullRequest.number) ").foregroundStyle(.secondary)
                    + Text(verbatim: pullRequest.title))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    subtitle
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if pullRequest.devinSessionUrl != nil || pullRequest.slackTriggerUrl != nil || pullRequest.slackReviewUrl != nil {
                        HStack(spacing: 0) {
                            if let devin = pullRequest.devinSessionUrl {
                                Button { open(devin) } label: { LogoImage(logo: .devin, size: 11) }
                                    .buttonStyle(LinkIconStyle())
                                    .help("Open the Devin session")
                            }
                            if let slack = pullRequest.slackTriggerUrl {
                                Button { open(slack) } label: { LogoImage(logo: .slack, size: 11) }
                                    .buttonStyle(LinkIconStyle())
                                    .help("Open the Slack request")
                            }
                            if let review = pullRequest.slackReviewUrl {
                                Button { open(review) } label: {
                                    Image(systemName: slackReviewSymbol).resizable().scaledToFit().frame(width: 11, height: 11)
                                }
                                .buttonStyle(LinkIconStyle())
                                .help("Open the Slack review thread")
                            }
                        }
                        .padding(.vertical, -3)
                        .fixedSize()
                    }
                }
            }
            if let count = pullRequest.unresolvedThreads, count > 0 {
                Group {
                    if store.resolving.contains(pullRequest.id) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(verbatim: "\(count)").monospacedDigit()
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minWidth: 22, minHeight: 17)
                .background(Color.primary.opacity(0.1), in: Capsule())
                .help("\(count) open review threads")
            }
            Menu {
                RowActions(pullRequest: pullRequest, tab: tab, open: open)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(IconButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .help("Actions for #\(pullRequest.number)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = pullRequest.id } else if hovered == pullRequest.id { hovered = nil }
        }
        .onTapGesture { open(pullRequest.githubUrl) }
        .contextMenu { RowActions(pullRequest: pullRequest, tab: tab, open: open) }
        .help(pullRequest.title)
    }

    private var statusColor: Color {
        if tab == .ready { return .green }
        if pullRequest.isDevin == true {
            return pullRequest.selfApproved == true && !pullRequest.needsRecheck ? .green : .orange
        }
        return .blue
    }

    private var subtitle: Text {
        // Most important first, so truncation only ever eats the labels.
        var lead = [pullRequest.repoShort]
        var rest: [String] = []
        if tab == .ready {
            lead.append(pullRequest.thirdPartyApprovers.isEmpty
                ? "Approved"
                : "Approved by " + pullRequest.thirdPartyApprovers.joined(separator: ", "))
        } else {
            lead.append(pullRequest.isDevin == true ? "Devin" : "You")
            if tab == .share, case .labeled? = slackReviews.state(for: pullRequest) { lead.append("Asked") }
            let labels = pullRequest.labels.filter { $0 != "preview" && $0 != slackReviewLabel }
            if !labels.isEmpty { rest.append(labels.joined(separator: ", ")) }
        }
        var text = Text(verbatim: lead.joined(separator: " · "))
        if let fail = pullRequest.checks?.fail, fail > 0 {
            text = text + Text(verbatim: " · ") + Text(verbatim: "\(fail) failing").foregroundStyle(.red)
        }
        if !rest.isEmpty { text = text + Text(verbatim: " · " + rest.joined(separator: " · ")) }
        return text
    }
}

/// The ⋯ menu and right-click menu for one PR.
private struct RowActions: View {
    let pullRequest: PullRequest
    let tab: BoardTab
    let open: (URL) -> Void
    @EnvironmentObject private var store: BoardStore
    @EnvironmentObject private var slackReviews: SlackReviewRequests

    var body: some View {
        Button { open(pullRequest.githubUrl) } label: { Label { Text("Open in GitHub") } icon: { Image(nsImage: Logo.github.nsImage) } }
        if let devin = pullRequest.devinSessionUrl {
            Button { open(devin) } label: { Label { Text("Open Devin Session") } icon: { Image(nsImage: Logo.devin.nsImage) } }
        }
        if let slack = pullRequest.slackTriggerUrl {
            Button { open(slack) } label: { Label { Text("Open Slack Request") } icon: { Image(nsImage: Logo.slack.nsImage) } }
        }
        if let review = pullRequest.slackReviewUrl {
            Button { open(review) } label: { Label("Open Slack Review Thread", systemImage: slackReviewSymbol) }
        }
        let threads = pullRequest.unresolvedThreads ?? 0
        let canAsk = tab == .share
        if store.canRebuild && threads > 0 || canAsk {
            Divider()
        }
        if store.canRebuild, threads > 0 {
            Button {
                Task { await store.resolveThreads(pullRequest) }
            } label: {
                Label(threads == 1 ? "Resolve 1 Thread" : "Resolve \(threads) Threads", systemImage: "checkmark.circle")
            }
            .disabled(store.resolving.contains(pullRequest.id))
        }
        if canAsk {
            switch slackReviews.state(for: pullRequest) {
            case .labeled:
                Label("Asked for Review in Slack", systemImage: "checkmark").disabled(true)
            case .working:
                Label { Text("Asking in Slack…") } icon: { Image(nsImage: Logo.slack.nsImage) }.disabled(true)
            case .failed:
                Button { slackReviews.request(pullRequest) } label: {
                    Label("Retry Asking in Slack", systemImage: "exclamationmark.bubble")
                }
            case nil:
                Button { slackReviews.request(pullRequest) } label: {
                    Label { Text("Ask for Review in Slack") } icon: { Image(nsImage: Logo.slack.nsImage) }
                }
            }
        }
        if store.canRebuild {
            Divider()
            let isHidden = pullRequest.hidden == true
            Button {
                Task { await store.setHidden(pullRequest, !isHidden) }
            } label: {
                Label(isHidden ? "Unhide" : "Hide", systemImage: isHidden ? "eye" : "eye.slash")
            }
            .disabled(store.hiding.contains(pullRequest.id))
        }
    }
}

/// The review thread gets a speech-bubble pair, so it reads apart from the Slack logo,
/// which marks the Slack request a PR came from.
private let slackReviewSymbol = "bubble.left.and.bubble.right.fill"

/// The small Devin and Slack marks on a row's subtitle line: quiet until hovered.
private struct LinkIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LinkIcon(configuration: configuration)
    }

    private struct LinkIcon: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(width: 20, height: 18)
                .background(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.09 : 0),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// A text link in the popover's greys: secondary at rest, primary on hover.
private struct QuietLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietLink(configuration: configuration)
    }

    private struct QuietLink: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButton(configuration: configuration)
    }

    private struct IconButton: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(width: 24, height: 22)
                .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

private struct Footer: View {
    @ObservedObject var store: BoardStore
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if store.latestReadFailed {
                Text("Couldn't read the latest board; showing the last good one.")
                    .foregroundStyle(.orange)
            }
            HStack {
                if let board = store.board {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(updatedText(board, now: context.date))
                            .help(board.generatedAtLabel)
                    }
                    .foregroundStyle(.tertiary)
                }
                Spacer()
                if let pageURL = store.pageURL {
                    Button("Open Board Page") { open(pageURL) }
                        .buttonStyle(QuietLinkStyle())
                }
            }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func updatedText(_ board: Board, now: Date) -> String {
        guard let date = board.generatedDate else { return "Updated \(board.generatedAtLabel)" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "Updated " + formatter.localizedString(for: date, relativeTo: now)
    }
}
