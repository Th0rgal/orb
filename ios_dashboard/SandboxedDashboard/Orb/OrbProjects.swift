import Synchronization
import SwiftUI
import UIKit

enum OrbStyle {
    static let background = Color(white: 0.073)
    static let surface = Color(white: 25 / 255)
    static let card = Color(white: 0.125)
    static let elevated = Color(white: 0.155)
    static let icon = Color(red: 138 / 255, green: 138 / 255, blue: 138 / 255)
    static let textSecondary = Color(red: 155 / 255, green: 155 / 255, blue: 155 / 255)
    static let textMuted = Color(red: 108 / 255, green: 108 / 255, blue: 108 / 255)
    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color(white: 51 / 255)
    static let controlRadius: CGFloat = 6
    static let panelRadius: CGFloat = 12
    static let success = Color(red: 115 / 255, green: 201 / 255, blue: 145 / 255)
    static let warning = Color(red: 214 / 255, green: 161 / 255, blue: 106 / 255)
    static let error = Color(red: 235 / 255, green: 111 / 255, blue: 111 / 255)

    static func serviceName(_ value: String) -> String {
        [
            "claudecode": "Claude Code",
            "codex": "Codex",
            "pi": "Pi",
            "opencode": "OpenCode",
            "gemini": "Gemini",
            "antigravity": "Antigravity",
            "amp": "Amp",
            "cloud_cursor": "Cursor Cloud",
            "cloud_cursor_cloud": "Cursor Cloud",
            "cloud_grok_bot": "Grok Bot",
            "cloud_hermes": "Hermes",
        ][value] ?? value
    }

    static func statusLabel(_ state: String) -> String { MissionState.label(state) }


    static func parseDate(_ raw: String) -> Date? { OrbDateCache.parse(raw) }

    static func relativeTime(_ raw: String, now: Date = Date()) -> String {
        guard let date = parseDate(raw) else { return "" }
        let delta = max(0, Int(now.timeIntervalSince(date)))
        return OrbKernel.relativeTimeString(elapsedSecs: delta)
    }

    static func goalObjective(_ text: String) -> String? {
        let rest = text.drop(while: { $0.isWhitespace })
        guard rest.hasPrefix("/goal") else { return nil }
        let after = rest.dropFirst(5)
        if !after.isEmpty && !(after.first?.isWhitespace ?? false) { return nil }
        let objective = after.trimmingCharacters(in: .whitespacesAndNewlines)
        return objective.isEmpty ? nil : objective
    }

    static func planObjective(_ text: String) -> String? {
        let rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rest.hasPrefix("/plan") else { return nil }
        let after = rest.dropFirst(5)
        if !after.isEmpty && !(after.first?.isWhitespace ?? false) { return nil }
        return after.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func displayTitle(_ title: String) -> String {
        guard !title.isEmpty else { return title }
        if let g = goalObjective(title), !g.isEmpty { return OrbSkillSlash.skillPreview(g) }
        if let p = planObjective(title), !p.isEmpty { return OrbSkillSlash.skillPreview(p) }
        return OrbSkillSlash.skillPreview(title)
    }

    static func missionTitle(_ text: String) -> String {
        let base = OrbSkillSlash.skillPreview(goalObjective(text) ?? planObjective(text).flatMap({ $0.isEmpty ? nil : $0 }) ?? text)
        let line = base.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
        if line.count > 42 {
            return String(line.prefix(41)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return line.isEmpty ? String(OrbSkillSlash.skillPreview(text).prefix(42)) : line
    }
}

@MainActor

/// Tactile press scale effect for interactive rows and buttons.
struct OrbPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.985
    var onPressDown: (@MainActor () -> Void)? = nil
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { onPressDown?() }
            }
    }
}

/// Cursor-style 3×3 animated dot matrix for running agents and tool folds.
/// Animated by Core Animation on the render server: a list of running agents
/// no longer re-evaluates SwiftUI bodies on every frame (it used to drive a
/// display-link TimelineView that competed with navigation pushes).
struct OrbRunningDots: View {
    var size: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        OrbRunningDotsLayer(size: size, animated: !reduceMotion)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct OrbRunningDotsLayer: UIViewRepresentable {
    let size: CGFloat
    let animated: Bool
    private static let delays: [Double] = [0.0, 0.15, 0.30, 0.20, 0.35, 0.50, 0.40, 0.55, 0.70]

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        view.isUserInteractionEnabled = false
        configure(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        if (view.layer.sublayers?.count ?? 0) != 9 || view.layer.value(forKey: "orbSize") as? CGFloat != size
            || view.layer.value(forKey: "orbAnimated") as? Bool != animated { configure(view) }
    }

    private func configure(_ view: UIView) {
        view.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        view.layer.setValue(size, forKey: "orbSize")
        view.layer.setValue(animated, forKey: "orbAnimated")
        let dot = max(1.8, size / 5.2)
        let step = (size - dot) / 2
        let now = CACurrentMediaTime()
        for index in 0..<9 {
            let layer = CALayer()
            layer.frame = CGRect(x: CGFloat(index % 3) * step, y: CGFloat(index / 3) * step, width: dot, height: dot)
            layer.cornerRadius = dot / 2
            layer.backgroundColor = UIColor.white.cgColor
            layer.opacity = 0.5
            if animated {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.18
                pulse.toValue = 0.9
                pulse.duration = 0.6
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pulse.beginTime = now - Self.delays[index] * 1.2
                pulse.isRemovedOnCompletion = false
                layer.add(pulse, forKey: "pulse")
            }
            view.layer.addSublayer(layer)
        }
    }
}

/// Subtle metallic sweep matching Cursor's `.ui-collapsible-shimmer` and Orb desktop `.work-shimmer`.
/// The sweep is a Core Animation gradient, masked by the content.
struct OrbShimmerModifier: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content.overlay {
                OrbShimmerLayer()
                    .mask(content)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}

private struct OrbShimmerLayer: UIViewRepresentable {
    final class Sweep: UIView {
        private let gradient = CAGradientLayer()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            clipsToBounds = true
            gradient.colors = [UIColor.clear.cgColor, UIColor.white.withAlphaComponent(0.26).cgColor, UIColor.clear.cgColor]
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            layer.addSublayer(gradient)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            let width = max(1, bounds.width)
            CATransaction.begin(); CATransaction.setDisableActions(true)
            gradient.frame = CGRect(x: 0, y: 0, width: width * 0.65, height: bounds.height)
            CATransaction.commit()
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -0.5 * width + width * 0.325
            sweep.toValue = 1.15 * width + width * 0.325
            sweep.duration = 1.9
            sweep.repeatCount = .infinity
            sweep.isRemovedOnCompletion = false
            gradient.add(sweep, forKey: "sweep")
        }
    }
    func makeUIView(context: Context) -> Sweep { Sweep() }
    func updateUIView(_ view: Sweep, context: Context) {}
}

extension View {
    func orbShimmer(active: Bool) -> some View {
        modifier(OrbShimmerModifier(active: active))
    }
}

/// Structured error card with copy affordance and collapsible `log tail:` (parity with desktop `ErrorNotice`).
struct OrbNotice: View {
    let message: String
    @State private var copied = false
    @State private var showTail = false
    private var parts: (head: String, tail: String?) {
        let components = message.components(separatedBy: "\n\nlog tail:\n")
        if components.count > 1 {
            return (components[0], components.dropFirst().joined(separator: "\n\nlog tail:\n"))
        }
        return (message, nil)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OrbStyle.warning)
                    .padding(.top, 2)
                Text(parts.head)
                    .font(.footnote)
                    .foregroundStyle(OrbStyle.warning)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UIPasteboard.general.string = message
                    OrbHaptics.light()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copied ? OrbStyle.success : OrbStyle.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied error" : "Copy error")
            }
            if let tail = parts.tail, !tail.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showTail.toggle() }
                    OrbHaptics.selection()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(showTail ? 90 : 0))
                        Text("Log tail")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(OrbStyle.textSecondary)
                }
                .buttonStyle(.plain)
                if showTail {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(tail)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(OrbStyle.textSecondary)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .padding(8)
                    .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(OrbStyle.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(OrbStyle.warning.opacity(0.24), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orb.error")
    }
}

struct OrbCircle: View {
    let symbol: String
    var body: some View { Image(systemName: symbol).font(.system(size: 17, weight: .regular)).frame(width: 26, height: 26) }
}

/// Match desktop's neutral leading glyph; only a project's own color tints its folders.
struct OrbListIcon: View {
    let symbol: String
    var color: Color?
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(color ?? OrbStyle.icon)
            .frame(width: 20, height: 22)
            .accessibilityHidden(true)
    }
}

struct OrbArchiveProjectGroup: Identifiable, Equatable {
    let slug: String
    let label: String
    let roots: [OrbNestedMission]
    let totalCount: Int
    var id: String { "archive-project:\(slug)" }

    static func build(archivedMissions: [OrbRow], projects: [OrbRow], searchQuery: String = "") -> [OrbArchiveProjectGroup] {
        let projectTitles = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = archivedMissions
            .filter { $0.mobile && $0.state == "acknowledged" }
            .sorted { $0.updatedAt > $1.updatedAt }
        var byProject: [String: [OrbRow]] = [:]
        for row in sorted {
            let slug = row.raw["project"].text.trimmingCharacters(in: .whitespacesAndNewlines)
            byProject[slug, default: []].append(row)
        }
        var groups: [OrbArchiveProjectGroup] = []
        for (slug, rows) in byProject {
            let label = projectTitles[slug] ?? (slug.isEmpty ? "No project" : slug)
            let filteredRows: [OrbRow]
            if trimmedSearch.isEmpty || label.localizedCaseInsensitiveContains(trimmedSearch) || slug.localizedCaseInsensitiveContains(trimmedSearch) {
                filteredRows = rows
            } else {
                filteredRows = rows.filter {
                    $0.name.localizedCaseInsensitiveContains(trimmedSearch) ||
                    OrbStyle.displayTitle($0.name).localizedCaseInsensitiveContains(trimmedSearch)
                }
            }
            guard !filteredRows.isEmpty else { continue }
            let roots = trimmedSearch.isEmpty
                ? OrbMissionTree.nest(filteredRows, placeholder: OrbMissionTree.placeholderParent(slug))
                : filteredRows.map { OrbNestedMission(mission: $0) }
            groups.append(OrbArchiveProjectGroup(slug: slug, label: label, roots: roots, totalCount: filteredRows.count))
        }
        return groups.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
}

/// `orb://` links, buffered: a cold-start link arrives before the home screen
/// exists (while the app is still connecting), and was dropped.
@Observable @MainActor
final class OrbDeepLinks {
    static let shared = OrbDeepLinks()
    private(set) var pending: URL?
    func receive(_ url: URL) { pending = url }
    func take() -> URL? {
        defer { pending = nil }
        return pending
    }
}

struct OrbHome: View {
    @State private var projects: [OrbRow] = []
    @State private var loading = true
    @State private var error = ""
    @State private var connectionIssue: OrbConnectionIssue?
    @State private var changingServer = false
    @State private var search = ""
    @State private var settings = false
    @State private var creating = false
    @State private var name = ""
    @State private var linkedMission: String?
    @State private var linkedProject = ""
    @State private var linkedFolder = ""
    @State private var renaming: OrbRow?
    @State private var renamedTitle = ""
    @State private var homeTab = ProcessInfo.processInfo.arguments.contains("-orb_open_inbox") ? "inbox" : "projects"
    @State private var inboxCount = 0
    /// The Inbox's own count once it has reconciled; the cached estimate before that.
    private var tabInboxCount: Int { OrbNotificationCenter.shared.unreadCount ?? inboxCount }
    @State private var workingByProject: [String: Int] = [:]
    @State private var sharedMissions: [OrbRow] = []
    @State private var linkedProjectObj: OrbRow?
    @State private var archivesOpen = false
    @State private var archiveExpanded: Set<String> = []
    @State private var archiveExpandedMissions: Set<String> = []
    @State private var archivedMissions: [OrbRow] = []
    @State private var archivesLoading = false
    @State private var archivesLoaded = false
    @State private var archivesError: String?
    @State private var archivesMore = false
    @State private var archivesOffset = 0
    @State private var deletingArchiveIDs: Set<String> = []
    @State private var deleteTargets: [String] = []
    @State private var deleteConfirmBusy = false
    @State private var secretRequests = OrbSecretRequestMonitor.shared
    @State private var accessRequests = OrbMissionAccessMonitor.shared
    @State private var privilegeRequests = OrbPrivilegeAccessMonitor.shared
    @State private var approvalEnrollment = OrbApprovalEnrollmentMonitor.shared
    @State private var enrollSheet = false
    @State private var privilegeSheet = false
    @State private var approvals = OrbApprovalQueue.shared
    @State private var approvalsSheet = false
    @State private var deepLinks = OrbDeepLinks.shared
    @State private var homeReady = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    private let api = OrbCore.shared
    private let appearance = OrbProjectAppearance.shared
    private static let archiveDaySeconds: TimeInterval = 24 * 60 * 60
    private static let archiveWeekSeconds: TimeInterval = 7 * 24 * 60 * 60
    private static func argValue(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }
    /// Split out of `body` so the Swift type checker finishes in reasonable time.
    private var homeRoot: some View {
        Group {
            if homeTab == "inbox" && OrbInboxSettings.shared.inboxEnabled {
                OrbInboxView(
                    projects: projects,
                    actionableCount: $inboxCount,
                    onOpenMission: { row in
                        OrbUsageTelemetry.shared.trackAction(.inboxOpen, surface: "inbox")
                        linkedProject = row.raw["project"].text
                        linkedFolder = row.folder
                        linkedMission = row.id
                    }
                )
                .orbTrackPage("inbox")
                .onAppear { OrbOnScreen.inboxVisible = true }
                .onDisappear { OrbOnScreen.inboxVisible = false }
            } else {
                projectsScrollView
                    .searchable(text: $search, prompt: "Search projects")
                    .orbTrackPage("projects")
            }
        }
        .background(OrbStyle.background)
        .navigationTitle(homeTab == "inbox" && OrbInboxSettings.shared.inboxEnabled ? "Inbox" : "Projects")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(OrbStyle.background.opacity(0.92), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button { settings = true } label: { OrbCircle(symbol: "person.crop.circle") }.accessibilityLabel("Settings") }
            if OrbInboxSettings.shared.inboxEnabled {
                ToolbarItem(placement: .principal) { homeModePicker }
            }
            ToolbarItem(placement: .topBarTrailing) { Button { creating = true } label: { OrbCircle(symbol: "folder.badge.plus") }.accessibilityLabel("New project") }
        }
        .onChange(of: OrbInboxSettings.shared.inboxEnabled) { _, enabled in
            if !enabled && homeTab == "inbox" { homeTab = "projects" }
        }
        .safeAreaInset(edge: .bottom) { OrbMoveBanner() }
        .safeAreaInset(edge: .top, spacing: 0) { if api.isAdminUser { secretBanner } }
        .sheet(isPresented: $approvalsSheet) { OrbApprovalQueueSheet().orbTrackPage("approval_queue", surface: .sheet) }
        .sheet(isPresented: $privilegeSheet) { OrbPrivilegeAccessSheet().orbTrackPage("privilege_access", surface: .sheet) }
        .sheet(isPresented: $enrollSheet) { OrbApprovalEnrollmentSheet().orbTrackPage("approval_enrollment", surface: .sheet) }
        .onChange(of: approvalEnrollment.sheetRequested) { _, open in
            if open { approvalEnrollment.sheetRequested = false; enrollSheet = true }
        }
        .task(id: scenePhase) { if scenePhase == .active && api.isAdminUser { await approvalEnrollment.refresh() } }
        .onChange(of: privilegeRequests.openRequested, initial: true) { _, open in
            if open { privilegeRequests.openRequested = false; privilegeSheet = true }
        }
        .onChange(of: approvals.openRequested, initial: true) { _, open in
            if open { approvals.openRequested = false; approvalsSheet = true }
        }
        // The queue drives the banner and sheet; the per-kind monitors keep
        // their local notifications and Settings history.
        .task(id: scenePhase) { if scenePhase == .active { await OrbPresentation.monitor() } }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OrbPresentationChanged"))) { _ in
            Task { await load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OrbMissionPlacementChanged"))) { _ in
            Task {
                await load()
                if archivesLoaded {
                    await loadArchives()
                }
            }
        }
        .task(id: scenePhase) { if scenePhase == .active && api.isAdminUser { await approvals.poll() } }
        .task(id: scenePhase) { if scenePhase == .active && api.isAdminUser { await secretRequests.poll() } }
        .task(id: scenePhase) { if scenePhase == .active && api.isAdminUser { await accessRequests.poll() } }
        .task(id: scenePhase) { if scenePhase == .active && api.isAdminUser { await privilegeRequests.poll() } }
        .task(id: scenePhase) { if scenePhase == .active { await api.refreshServerBuild() } }
    }

    private var secretBanner: some View {
        VStack(spacing: 0) {
            OrbBunkerModeCard { privilegeSheet = true }
            OrbApprovalQueueBanner(count: approvals.items.count, critical: approvals.items.filter(OrbApprovalQueue.isCritical).count) { approvalsSheet = true }
            OrbApprovalEnrollmentBanner()
            OrbBuildSkewBanner()
        }
    }

    var body: some View {
        NavigationStack {
            homeRoot
            .task {
                OrbNotificationCenter.shared.start()
                if let m = Self.argValue("-orb_open_mission") {
                    linkedProject = Self.argValue("-orb_open_project") ?? "verity-core"
                    linkedFolder = ""
                    linkedMission = m
                } else if let p = Self.argValue("-orb_open_project") {
                    linkedProjectObj = projects.first(where: { $0.id == p }) ?? OrbRow(.object(["slug": .string(p), "title": .string(p == "verity-core" ? "Verity" : p.capitalized)]), project: true)
                }
                if OrbNotificationCenter.shared.pendingFocus != nil && OrbInboxSettings.shared.inboxEnabled {
                    homeTab = "inbox"
                }
                await load()
                homeReady = true
                consumeDeepLink()
            }
            .onChange(of: OrbNotificationCenter.shared.pendingFocus) { _, newValue in
                if newValue != nil && OrbInboxSettings.shared.inboxEnabled {
                    withAnimation(.snappy(duration: 0.2)) {
                        homeTab = "inbox"
                    }
                }
            }
            .onChange(of: search) { _, newValue in
                if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !archivesLoaded && !archivesLoading {
                    Task { await loadArchives() }
                }
            }
            .sheet(isPresented: $settings) { OrbSettingsHome(onBackendChanged: { settings = false; Task { await load() } }) }
            .sheet(isPresented: $changingServer) {
                SetupSheet(onComplete: { changingServer = false; Task { await load() } }, allowsDismissal: true)
            }
            .alert("New project", isPresented: $creating) {
                TextField("Project name", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Create") { Task { await create() } }; Button("Cancel", role: .cancel) {}
            }
            .alert("Rename project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $renamedTitle).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save") { if let project = renaming { Task { do { _ = try await api.call("/api/projects", method: "PUT", body: .object(["slug": .string(project.id), "title": .string(renamedTitle)])); await load() } catch { self.error = error.localizedDescription } } } }
                Button("Cancel", role: .cancel) {}
            }
            .alert(
                "Delete \(deleteTargets.count) agent\(deleteTargets.count == 1 ? "" : "s")?",
                isPresented: Binding(get: { !deleteTargets.isEmpty }, set: { if !$0 { deleteTargets = [] } })
            ) {
                Button("Delete", role: .destructive) {
                    let targets = deleteTargets
                    Task { await deleteMissions(targets) }
                }
                Button("Cancel", role: .cancel) { deleteTargets = [] }
            } message: {
                Text("This permanently deletes the selected conversations, their child agents and associated workspace files. Agents still running will be kept.")
            }
            .confirmationDialog("Secret approvals affected", isPresented: homeApprovalDialogBinding, titleVisibility: .visible) {
                homeApprovalDialogActions
            } message: {
                if let prompt = OrbMoveClipboard.shared.pendingApprovalPrompt {
                    Text(prompt.confirmation.summaryText)
                }
            }
            .navigationDestination(item: $linkedMission) { OrbConversation(missionID: $0, project: linkedProject, folder: linkedFolder) }
            .navigationDestination(item: $linkedProjectObj) { OrbProjectPage(project: $0) }
            // Links arrive through the buffer (ContentView registers it), so one
            // opened during launch is handled once this view and its data are ready.
            .onChange(of: deepLinks.pending) { _, _ in if homeReady { consumeDeepLink() } }
        }.tint(.primary).toggleStyle(OrbSwitchStyle()).preferredColorScheme(.dark)
    }

    private var homeApprovalDialogBinding: Binding<Bool> {
        Binding(
            get: { OrbMoveClipboard.shared.pendingApprovalPrompt != nil },
            set: { if !$0 { OrbMoveClipboard.shared.cancelPendingApproval() } }
        )
    }

    @ViewBuilder
    private var homeApprovalDialogActions: some View {
        Button("Move & revoke approvals", role: .destructive) {
            Task {
                do { try await OrbMoveClipboard.shared.confirmPendingApproval(policy: "revoke"); await load() }
                catch { self.error = error.localizedDescription }
            }
        }
        Button("Move & keep approvals") {
            Task {
                do { try await OrbMoveClipboard.shared.confirmPendingApproval(policy: "keep"); await load() }
                catch { self.error = error.localizedDescription }
            }
        }
        Button("Cancel", role: .cancel) { OrbMoveClipboard.shared.cancelPendingApproval() }
    }

    private func consumeDeepLink() {
        guard let url = deepLinks.take() else { return }
        if let focus = OrbInboxFocusRequest.parse(url: url) {
            if OrbInboxSettings.shared.inboxEnabled {
                homeTab = "inbox"
                if !focus.missionID.isEmpty {
                    OrbNotificationCenter.shared.focusInbox(
                        missionID: focus.missionID,
                        expandPeek: focus.expandPeek,
                        openReply: focus.openReply
                    )
                }
            }
        } else if ["orb", "sandboxed"].contains(url.scheme ?? ""), url.host == "mission", !url.lastPathComponent.isEmpty, url.lastPathComponent != "/" {
            linkedProject = ""
            linkedFolder = ""
            linkedMission = url.lastPathComponent
        } else if ["orb", "sandboxed"].contains(url.scheme ?? ""), url.host == "inbox" {
            if OrbInboxSettings.shared.inboxEnabled {
                homeTab = "inbox"
            }
        }
    }

    private var homeModePicker: some View {
        HStack(spacing: 2) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { homeTab = "projects" }
                OrbHaptics.selection()
            } label: {
                Text("Projects")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(homeTab == "projects" ? .primary : OrbStyle.textSecondary)
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        homeTab == "projects" ? OrbStyle.elevated : Color.clear,
                        in: RoundedRectangle(cornerRadius: OrbStyle.controlRadius)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.tab.projects")
            .accessibilityAddTraits(homeTab == "projects" ? .isSelected : [])

            Button {
                withAnimation(.snappy(duration: 0.2)) { homeTab = "inbox" }
                OrbHaptics.selection()
            } label: {
                HStack(spacing: 5) {
                    Text("Inbox")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(homeTab == "inbox" ? .primary : OrbStyle.textSecondary)
                        .fixedSize()
                    if tabInboxCount > 0 {
                        Text("\(tabInboxCount)")
                            .font(.system(.caption2, weight: .bold))
                            .foregroundStyle(homeTab == "inbox" ? OrbStyle.background : .primary)
                            .monospacedDigit()
                            .fixedSize()
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                homeTab == "inbox" ? Color.white : OrbStyle.card,
                                in: RoundedRectangle(cornerRadius: OrbStyle.controlRadius)
                            )
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    homeTab == "inbox" ? OrbStyle.elevated : Color.clear,
                    in: RoundedRectangle(cornerRadius: OrbStyle.controlRadius)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.tab.inbox")
            .accessibilityAddTraits(homeTab == "inbox" ? .isSelected : [])
        }
        .padding(3)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var archiveGroups: [OrbArchiveProjectGroup] {
        OrbArchiveProjectGroup.build(
            archivedMissions: archivedMissions.filter { !deletingArchiveIDs.contains($0.id) },
            projects: projects,
            searchQuery: search
        )
    }

    private struct FlattenedArchivedMission: Identifiable {
        let node: OrbNestedMission
        let depth: Int
        let launched: Int
        let launchedLive: Int
        let isExpanded: Bool
        var id: String { node.id }
    }

    private func flattenArchived(_ nodes: [OrbNestedMission], depth: Int = 0) -> [FlattenedArchivedMission] {
        var result: [FlattenedArchivedMission] = []
        for node in nodes {
            let isExpanded = archiveExpandedMissions.contains(node.id)
            let launched = OrbMissionTree.countNested(node)
            let launchedLive = OrbMissionTree.countNested(node, matches: \.active)
            result.append(FlattenedArchivedMission(node: node, depth: depth, launched: launched, launchedLive: launchedLive, isExpanded: isExpanded))
            if isExpanded && !node.children.isEmpty {
                result.append(contentsOf: flattenArchived(node.children, depth: depth + 1))
            }
        }
        return result
    }

    @ViewBuilder
    private func archiveDeleteMenuContent(slug: String? = nil) -> some View {
        Button(role: .destructive) {
            Task { await selectAndDeleteArchives(maxAgeSeconds: nil, slug: slug) }
        } label: {
            Label("Delete all…", systemImage: "trash")
        }
        Button(role: .destructive) {
            Task { await selectAndDeleteArchives(maxAgeSeconds: Self.archiveDaySeconds, slug: slug) }
        } label: {
            Label("Delete older than 1 day…", systemImage: "trash")
        }
        Button(role: .destructive) {
            Task { await selectAndDeleteArchives(maxAgeSeconds: Self.archiveWeekSeconds, slug: slug) }
        } label: {
            Label("Delete older than 1 week…", systemImage: "trash")
        }
    }

    private var archivedSectionView: some View {
        let isSearching = !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let effectiveOpen = archivesOpen || (isSearching && !archiveGroups.isEmpty)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                let next = !archivesOpen
                withAnimation(.snappy(duration: 0.18)) {
                    archivesOpen = next
                }
                OrbHaptics.selection()
                if next {
                    Task { await loadArchives() }
                }
            } label: {
                HStack(spacing: 14) {
                    OrbListIcon(symbol: "archivebox")
                    Text("Archived")
                        .font(.body.weight(.medium))
                        .foregroundStyle(OrbStyle.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if (archivesLoading && effectiveOpen) || !deletingArchiveIDs.isEmpty || deleteConfirmBusy {
                        OrbRunningDots(size: 10)
                    } else if archivesLoaded && !archivedMissions.isEmpty {
                        Text("\(archivedMissions.filter { !deletingArchiveIDs.contains($0.id) }.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(OrbStyle.textMuted)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(effectiveOpen ? 90 : 0))
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 34)
                }
            }
            .buttonStyle(OrbPressButtonStyle())
            .accessibilityIdentifier("home.archived.toggle")
            .contextMenu {
                archiveDeleteMenuContent(slug: nil)
            }

            if effectiveOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(archiveGroups) { group in
                        let subprojectOpen = archiveExpanded.contains(group.slug) || isSearching
                        VStack(alignment: .leading, spacing: 0) {
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    if !archiveExpanded.insert(group.slug).inserted {
                                        archiveExpanded.remove(group.slug)
                                    }
                                }
                                OrbHaptics.selection()
                            } label: {
                                HStack(spacing: 12) {
                                    OrbListIcon(
                                        symbol: subprojectOpen ? "folder.fill" : "folder",
                                        color: group.slug.isEmpty ? nil : appearance.color(group.slug)
                                    )
                                    Text(group.label)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer()
                                    Text("\(group.totalCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(OrbStyle.textMuted)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(OrbStyle.icon)
                                        .rotationEffect(.degrees(subprojectOpen ? 90 : 0))
                                }
                                .padding(.vertical, 10)
                                .padding(.leading, 18)
                                .contentShape(Rectangle())
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 50)
                                }
                            }
                            .buttonStyle(OrbPressButtonStyle())
                            .accessibilityIdentifier("archive.project.\(group.slug.isEmpty ? "none" : group.slug)")
                            .contextMenu {
                                archiveDeleteMenuContent(slug: group.slug)
                            }

                            if subprojectOpen {
                                ForEach(flattenArchived(group.roots)) { item in
                                    archivedMissionRow(item, projectSlug: group.slug)
                                        .padding(.leading, CGFloat(34 + min(36, item.depth * 16)))
                                }
                            }
                        }
                    }

                    if let archivesError, !archivesError.isEmpty {
                        HStack(spacing: 8) {
                            Text("Couldn’t load archives.")
                                .font(.footnote)
                                .foregroundStyle(OrbStyle.warning)
                            Spacer()
                            Button("Retry") {
                                Task { await loadArchives() }
                            }
                            .font(.footnote.weight(.medium))
                        }
                        .padding(.vertical, 10)
                        .padding(.leading, 18)
                    } else if !archivesLoading && archiveGroups.isEmpty {
                        Text("No archived conversations.")
                            .font(.footnote)
                            .foregroundStyle(OrbStyle.textMuted)
                            .padding(.vertical, 12)
                            .padding(.leading, 34)
                            .accessibilityIdentifier("archive.empty")
                    }

                    if archivesMore {
                        Button {
                            Task { await loadArchives(more: true) }
                        } label: {
                            HStack(spacing: 8) {
                                if archivesLoading {
                                    OrbRunningDots(size: 10)
                                }
                                Text("Load older conversations")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(OrbStyle.textSecondary)
                            }
                            .padding(.vertical, 10)
                            .padding(.leading, 34)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(archivesLoading)
                        .accessibilityIdentifier("archive.load-more")
                    }
                }
            }
        }
    }

    private func archivedMissionRow(_ item: FlattenedArchivedMission, projectSlug: String) -> some View {
        let row = item.node.mission
        let isGoal = OrbStyle.goalObjective(row.name) != nil || row.raw["goal_mode"].flag
        let cleanTitle = OrbStyle.displayTitle(row.name)
        let rel = OrbStyle.relativeTime(row.updatedAt)
        return HStack(alignment: .top, spacing: 6) {
            NavigationLink {
                OrbConversation(missionID: row.id, project: projectSlug, folder: row.folder)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    OrbListIcon(symbol: "bubble.left")
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .center, spacing: 6) {
                            if isGoal {
                                HStack(spacing: 3) {
                                    Image(systemName: "target")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("Goal")
                                        .font(.system(.caption2, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(OrbStyle.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.07), in: Capsule())
                            }
                            Text(cleanTitle)
                                .font(.subheadline.weight(.medium))
                                .orbAdaptiveLineLimit()
                                .truncationMode(.tail)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if item.launched == 0, !rel.isEmpty {
                                Text(rel)
                                    .font(.caption2)
                                    .foregroundStyle(OrbStyle.textMuted)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        let folderSuffix = row.folder.isEmpty ? "" : " · \(row.folder)"
                        Text("\(OrbStyle.serviceName(row.backend)) · Archived\(folderSuffix)")
                            .font(.caption)
                            .foregroundStyle(OrbStyle.textMuted)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbPressButtonStyle(onPressDown: { OrbReadCache.prefetchSingle(row.id, row: row) }))
            .accessibilityIdentifier("archive.mission.\(row.id)")

            if item.launched > 0 {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        if !archiveExpandedMissions.insert(item.node.id).inserted {
                            archiveExpandedMissions.remove(item.node.id)
                        }
                    }
                    OrbHaptics.selection()
                } label: {
                    HStack(alignment: .center, spacing: 6) {
                        HStack(spacing: 3) {
                            Text("\(item.launched)")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .rotationEffect(.degrees(item.isExpanded ? 90 : 0))
                        }
                        .foregroundStyle(OrbStyle.textSecondary)
                        .padding(.leading, 6)
                        .padding(.trailing, 5)
                        .padding(.vertical, 2)
                        .background(
                            Color.white.opacity(item.isExpanded ? 0.10 : 0.05),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                item.isExpanded ? OrbStyle.borderStrong : OrbStyle.border,
                                lineWidth: 0.75
                            )
                        )
                        if !rel.isEmpty {
                            Text(rel)
                                .font(.caption2)
                                .foregroundStyle(OrbStyle.textMuted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 32)
        }
        .contextMenu {
            Button {
                Task { await restoreArchivedMission(row) }
            } label: {
                Label("Restore", systemImage: "arrow.uturn.backward")
            }
            Divider()
            Button(role: .destructive) {
                deleteTargets = [row.id]
            } label: {
                Label("Delete agent…", systemImage: "trash")
            }
            Divider()
            archiveDeleteMenuContent(slug: projectSlug)
        }
    }

    private var visibleSharedMissions: [OrbRow] {
        sharedMissions.filter { row in
            search.isEmpty
                || row.name.localizedCaseInsensitiveContains(search)
                || OrbStyle.displayTitle(row.name).localizedCaseInsensitiveContains(search)
                || (row.ownerUsername?.localizedCaseInsensitiveContains(search) == true)
        }
    }

    private var projectsScrollView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let issue = connectionIssue {
                    OrbConnectionIssueCard(issue: issue, onChangeServer: { changingServer = true }, onUseDefault: useDefaultServer)
                        .padding(.vertical, 6)
                } else if !error.isEmpty { OrbNotice(message: error).padding(.vertical, 6) }
                if !visibleSharedMissions.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "person.2")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OrbStyle.textSecondary)
                        Text("Shared with me")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(OrbStyle.textSecondary)
                            .textCase(.uppercase)
                        Spacer()
                        Text("\(visibleSharedMissions.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(OrbStyle.textMuted)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                    ForEach(visibleSharedMissions) { row in
                        NavigationLink {
                            OrbConversation(missionID: row.id, project: "", folder: "")
                        } label: {
                            HStack(spacing: 12) {
                                OrbListIcon(symbol: "person.2", color: OrbStyle.textSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(OrbStyle.displayTitle(row.name))
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        if let owner = row.ownerUsername, !owner.isEmpty {
                                            Text("@\(owner)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(OrbStyle.textSecondary)
                                        }
                                        if row.active {
                                            OrbRunningDots(size: 8)
                                        }
                                        if !row.updatedAt.isEmpty {
                                            Text(OrbStyle.relativeTime(row.updatedAt))
                                                .font(.caption)
                                                .foregroundStyle(OrbStyle.textMuted)
                                                .monospacedDigit()
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 34)
                            }
                        }
                        .buttonStyle(OrbPressButtonStyle(onPressDown: { OrbReadCache.prefetchSingle(row.id, row: row) }))
                        .accessibilityIdentifier("shared.mission.\(row.id)")
                        .contextMenu {
                            Button(role: .destructive) {
                                Task {
                                    do {
                                        try await OrbMissionSharing.leaveSharedMission(missionID: row.id)
                                        await load()
                                    } catch {
                                        self.error = error.localizedDescription
                                    }
                                }
                            } label: {
                                Label("Leave shared mission", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        }
                    }

                    Spacer().frame(height: 10)
                }
                ForEach(projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { project in
                    NavigationLink { OrbProjectPage(project: project) } label: {
                        HStack(spacing: 14) {
                            OrbListIcon(symbol: "folder", color: appearance.color(project.id))
                            // At accessibility text sizes the name gets the full width and the
                            // working count and age move below it, instead of truncating "Orb t…".
                            let stacked = typeSize.isAccessibilitySize
                            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
                            layout {
                                Text(project.name)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(stacked ? 3 : 1)
                                    .truncationMode(.tail)
                                if !stacked { Spacer() }
                                HStack(spacing: 10) {
                                    if let working = workingByProject[project.id], working > 0 {
                                        HStack(spacing: 5) {
                                            OrbRunningDots(size: 10)
                                            Text("\(working) working")
                                                .font(.caption)
                                                .foregroundStyle(OrbStyle.textSecondary)
                                                .monospacedDigit()
                                                .lineLimit(1)
                                                .fixedSize(horizontal: !stacked, vertical: false)
                                        }
                                        .accessibilityIdentifier("project.working.\(project.id)")
                                    }
                                    if !project.updatedAt.isEmpty {
                                        Text(OrbStyle.relativeTime(project.updatedAt))
                                            .font(.caption)
                                            .foregroundStyle(OrbStyle.textMuted)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .fixedSize(horizontal: !stacked, vertical: false)
                                    }
                                }
                            }
                            if stacked { Spacer(minLength: 0) }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 34)
                        }
                    }
                    .buttonStyle(OrbPressButtonStyle())
                    .accessibilityIdentifier("project.\(project.id)")
                    .contextMenu {
                        if OrbMoveClipboard.shared.canDrop(project: project.id, folder: "") {
                            Button {
                                Task {
                                    do {
                                        if try await OrbMoveClipboard.shared.drop(project: project.id, folder: "") {
                                            await load()
                                        }
                                    } catch { self.error = error.localizedDescription }
                                }
                            } label: { Label("Move here", systemImage: "arrow.down.to.line") }
                            Divider()
                        }
                        Button { renamedTitle = project.name; renaming = project } label: { Label("Rename", systemImage: "pencil") }
                        OrbProjectColorMenu(project: project.id)
                        Button {
                            Task {
                                do {
                                    _ = try await api.call("/api/projects/\(OrbCore.escape(project.id))/action", method: "POST", body: .object(["action": .string("archive")]))
                                    await load()
                                } catch { self.error = error.localizedDescription }
                            }
                        } label: { Label("Archive", systemImage: "archivebox") }
                    }
                }
                if loading && projects.isEmpty { projectSkeletons }
                if !loading && projects.isEmpty && error.isEmpty { ContentUnavailableView("Your projects", systemImage: "folder", description: Text("Create a project to start a conversation.")) }
                if !loading || !projects.isEmpty {
                    archivedSectionView
                }
            }.padding(.horizontal, 18)
        }
        .refreshable {
            await load()
            if archivesOpen {
                await loadArchives()
            }
        }
    }
    private var projectSkeletons: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { index in
                HStack(spacing: 14) {
                    OrbListIcon(symbol: "folder")
                    Text(index.isMultiple(of: 2) ? "Project name placeholder" : "Project workspace")
                        .font(.body.weight(.medium))
                        .redacted(reason: .placeholder)
                    Spacer()
                    Text("2h")
                        .font(.caption)
                        .redacted(reason: .placeholder)
                }
                .padding(.vertical, 12)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 34)
                }
            }
        }
        .orbShimmer(active: true)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading projects")
    }
    private static func countWorkingByProject(_ rows: [OrbRow]) -> [String: Int] {
        let activeStates: Set<String> = ["active", "running", "starting", "pending", "queued", "resuming", "waiting_background"]
        var counts: [String: Int] = [:]
        var seen: Set<String> = []
        for row in rows where row.mobile && !seen.contains(row.id) {
            seen.insert(row.id)
            guard activeStates.contains(row.state) else { continue }
            if row.hasTypedSuperseded { continue }
            let rawSlug = row.raw["project"].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let slug = rawSlug.isEmpty ? "default" : rawSlug
            counts[slug, default: 0] += 1
        }
        return counts
    }
    private func loadArchives(more: Bool = false) async {
        guard !archivesLoading else { return }
        archivesLoading = true
        archivesError = nil
        defer { archivesLoading = false }
        let offset = more ? archivesOffset : 0
        do {
            let raw = try await api.call("/api/control/missions?status=acknowledged&limit=100&offset=\(offset)")
            let pageItems = raw.items
            for item in pageItems {
                let mid = item["id"].text
                if !mid.isEmpty {
                    OrbReadCache.seedMemory("mission:\(mid)", value: item)
                }
            }
            let rows = pageItems.map { OrbRow($0) }.filter { $0.mobile && !deletingArchiveIDs.contains($0.id) }
            if more {
                let existingIDs = Set(archivedMissions.map(\.id))
                archivedMissions.append(contentsOf: rows.filter { !existingIDs.contains($0.id) })
            } else {
                archivedMissions = rows
            }
            archivesOffset = offset + pageItems.count
            archivesLoaded = true
            archivesMore = pageItems.count == 100
        } catch {
            archivesError = error.localizedDescription
        }
    }
    private func restoreArchivedMission(_ mission: OrbRow) async {
        let subtree = OrbMissionTree.subtree(archivedMissions, rootIDs: [mission.id])
        let targets = subtree.isEmpty ? [mission] : subtree
        let targetIDs = Set(targets.map(\.id))
        let previous = archivedMissions
        withAnimation(.snappy(duration: 0.18)) {
            archivedMissions.removeAll { targetIDs.contains($0.id) }
        }
        do {
            for target in targets {
                _ = try await api.call(
                    "/api/control/missions/\(OrbCore.escape(target.id))/status",
                    method: "POST",
                    body: .object(["status": .string("paused")])
                )
                OrbReadCache.invalidate("mission:\(target.id)")
            }
            let slug = mission.raw["project"].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !slug.isEmpty {
                OrbReadCache.invalidate("project:\(slug)")
                OrbReadCache.invalidate("project:\(slug):all")
            }
            OrbHaptics.success()
        } catch {
            archivedMissions = previous
            self.error = error.localizedDescription
        }
    }
    private func selectAndDeleteArchives(maxAgeSeconds: TimeInterval?, slug: String?) async {
        withAnimation(.snappy(duration: 0.18)) {
            archivesOpen = true
            if let slug { archiveExpanded.insert(slug) }
        }
        if !archivesLoaded {
            await loadArchives(more: false)
        }
        while archivesMore && archivesError == nil {
            await loadArchives(more: true)
        }
        guard archivesError == nil else { return }
        let candidates = archivedMissions.filter { row in
            !deletingArchiveIDs.contains(row.id) &&
            (slug == nil || row.raw["project"].text.trimmingCharacters(in: .whitespacesAndNewlines) == slug)
        }
        let matching = OrbMissionTree.filterArchivedByAge(candidates, maxAgeSeconds: maxAgeSeconds)
        for row in matching {
            archiveExpanded.insert(row.raw["project"].text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        deleteTargets = matching.map(\.id)
    }
    private func deleteMissions(_ targetIDs: [String]) async {
        guard !deleteConfirmBusy, !targetIDs.isEmpty else { return }
        deleteConfirmBusy = true
        defer { deleteConfirmBusy = false }
        let subtree = OrbMissionTree.subtree(archivedMissions, rootIDs: targetIDs)
        let allIDs = Array(Set(targetIDs + subtree.map(\.id)))
        deletingArchiveIDs.formUnion(allIDs)
        deleteTargets = []
        let knownByID = Dictionary(uniqueKeysWithValues: archivedMissions.map { ($0.id, $0) })
        let pausedUUIDRegex = try? NSRegularExpression(pattern: "[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}", options: [.caseInsensitive])
        var failures: [String] = []
        var affectedProjects: Set<String> = []
        for id in targetIDs {
            do {
                let known = knownByID[id]
                let status = known?.state ?? ""
                if ["active", "waiting_background"].contains(status) {
                    failures.append("\(id.prefix(8)): Stop or finish this agent before deleting it.")
                    continue
                }
                if status == "paused" {
                    _ = try await api.call(
                        "/api/control/missions/\(OrbCore.escape(id))/status",
                        method: "POST",
                        body: .object(["status": .string("acknowledged")])
                    )
                }
                for attempt in 0..<4 {
                    do {
                        _ = try await api.call("/api/control/missions/\(OrbCore.escape(id))?include_descendants=true", method: "DELETE")
                        break
                    } catch let http as OrbHTTPError where http.status == 409 && attempt < 3 && http.detail.localizedCaseInsensitiveContains("cannot delete a paused mission") {
                        let range = NSRange(http.detail.startIndex..<http.detail.endIndex, in: http.detail)
                        let pausedIDs = (pausedUUIDRegex?.matches(in: http.detail, range: range) ?? []).compactMap { match -> String? in
                            Range(match.range, in: http.detail).map { String(http.detail[$0]) }
                        }
                        guard !pausedIDs.isEmpty else { throw http }
                        for pid in Set(pausedIDs) {
                            _ = try await api.call(
                                "/api/control/missions/\(OrbCore.escape(pid))/status",
                                method: "POST",
                                body: .object(["status": .string("acknowledged")])
                            )
                        }
                    }
                }
                let slug = (known?.raw["project"].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !slug.isEmpty { affectedProjects.insert(slug) }
                OrbReadCache.invalidate("mission:\(id)")
            } catch let http as OrbHTTPError where http.status == 404 {
                OrbReadCache.invalidate("mission:\(id)")
            } catch {
                failures.append("\(id.prefix(8)): \(error.localizedDescription)")
            }
        }
        archivedMissions.removeAll { allIDs.contains($0.id) }
        deletingArchiveIDs.subtract(allIDs)
        for slug in affectedProjects {
            OrbReadCache.invalidate("project:\(slug)")
            OrbReadCache.invalidate("project:\(slug):all")
        }
        if !failures.isEmpty {
            self.error = "Couldn’t delete \(failures.count) agent(s). \(failures.joined(separator: "; "))"
            await loadArchives()
        }
    }
    private func load() async {
        let scope = api.endpoint + (api.authToken ?? "")
        if projects.isEmpty { loading = true }
        defer { loading = false }
        let needCachedProjects = projects.isEmpty
        async let cachedProjectsTask: OrbJSON? = needCachedProjects ? OrbDisk.readAsync("projects", as: OrbJSON.self) : nil
        async let cachedMissionsTask = OrbDisk.readAsync("inbox:missions", as: OrbJSON.self)
        let (cachedProjects, cachedMissions) = await (cachedProjectsTask, cachedMissionsTask)
        if projects.isEmpty, let cached = cachedProjects {
            let nextProjects = cached["projects"].items.filter { !["archived", "deleted"].contains($0["status"].text) }.map { OrbRow($0, project: true) }
            if projects != nextProjects { projects = nextProjects }
        }
        if let cachedMissions {
            OrbReadCache.seedFromGlobalMissions(cachedMissions.items)
            let rows = cachedMissions.items.map { OrbRow($0) }.filter(\.mobile)
            let ownRows = rows.filter { !$0.isParticipant }
            let nextShared = rows.filter { $0.isParticipant && $0.state != "acknowledged" && $0.raw["parent_mission_id"].text.isEmpty }
            if sharedMissions != nextShared { sharedMissions = nextShared }
            let nextWorking = Self.countWorkingByProject(ownRows)
            if workingByProject != nextWorking { workingByProject = nextWorking }
            let nextInbox = OrbInboxModel.unreadCount(missions: rows, projects: projects)
            if inboxCount != nextInbox { inboxCount = nextInbox }
        }
        do {
            let requested = Date(), endpoint = api.endpoint, core = api
            async let projectsReq = core.call("/api/projects")
            async let missionsReq = Log.attempt(.network, "home missions", { try await core.call("/api/control/missions?limit=100") })
            let value = try await projectsReq
            guard scope == api.endpoint + (api.authToken ?? ""), !Task.isCancelled else { return }
            // Colors ride on the roster; a color chosen before the server stored any goes up here, once.
            Task { await appearance.apply(roster: value["projects"].items, fetchedAt: requested, endpoint: endpoint) }
            let nextProjects = value["projects"].items.filter { !["archived", "deleted"].contains($0["status"].text) }.map { OrbRow($0, project: true) }
            if projects != nextProjects { projects = nextProjects }
            OrbDisk.saveAsync(value, key: "projects"); loading = false; error = ""; connectionIssue = nil
            let roster = nextProjects
            let rawMissions = await missionsReq
            if let rawMissions, scope == api.endpoint + (api.authToken ?? ""), !Task.isCancelled {
                OrbDisk.saveAsync(rawMissions, key: "inbox:missions")
                OrbReadCache.seedFromGlobalMissions(rawMissions.items)
                let rows = rawMissions.items.map { OrbRow($0) }.filter(\.mobile)
                let ownRows = rows.filter { !$0.isParticipant }
                let nextShared = rows.filter { $0.isParticipant && $0.state != "acknowledged" && $0.raw["parent_mission_id"].text.isEmpty }
                if sharedMissions != nextShared { sharedMissions = nextShared }
                let nextWorking = Self.countWorkingByProject(ownRows)
                if workingByProject != nextWorking { workingByProject = nextWorking }
                let nextInbox = OrbInboxModel.unreadCount(missions: rows, projects: roster)
                if inboxCount != nextInbox { inboxCount = nextInbox }
                Task { await OrbReadCache.prefetch(rows) }
            }
            // Warm the top projects and the agent picker catalog so opening a project or composer feels instant.
            let topProjects = Array(nextProjects.prefix(3))
            Task {
                async let catalogWarm = Log.attempt(.cache, "agent catalog prefetch", { try await OrbReadCache.agentCatalog() })
                let projectTasks = topProjects.map { proj in
                    Task { @MainActor in
                        _ = await Log.attempt(.cache, "project prefetch", path: proj.id) { try await OrbReadCache.project(proj.id) }
                    }
                }
                _ = await catalogWarm
                for t in projectTasks { await t.value }
            }
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            self.error = error.localizedDescription
            await reportConnectionIssue(error)
        }
    }
    /// Turns an unreachable-server failure into the actionable card; probes the default server for LAN URLs.
    private func reportConnectionIssue(_ error: Error) async {
        let base = api.baseURL, detail = error.localizedDescription
        let unreachable = OrbConnection.isUnreachable(error)
        let proxy = OrbConnection.systemProxy()
        connectionIssue = OrbConnection.issue(serverURL: base, error: detail, unreachable: unreachable, defaultReachable: nil, proxy: proxy)
        guard connectionIssue != nil, OrbConnection.shouldProbeDefault(serverURL: base, unreachable: unreachable) else { return }
        let reachable = await OrbConnection.probeDefault()
        if api.baseURL == base, connectionIssue != nil {
            connectionIssue = OrbConnection.issue(serverURL: base, error: detail, unreachable: unreachable, defaultReachable: reachable, proxy: proxy)
        }
    }
    private func useDefaultServer() {
        api.baseURL = OrbConnection.defaultBaseURL
        api.connectionGeneration += 1
        connectionIssue = nil
        error = ""
        Task { await load() }
    }
    private func create() async {
        let slug = name.folding(options: .diacriticInsensitive, locale: .current).lowercased().split(whereSeparator: { !$0.isLetter && !($0.isNumber) }).joined(separator: "-")
        guard !slug.isEmpty else { return }
        do { _ = try await api.call("/api/projects", method: "PUT", body: .object(["slug": .string(slug), "title": .string(name)])); name = ""; await load() }
        catch { self.error = error.localizedDescription }
    }
}

struct OrbProjectPage: View {
    let project: OrbRow
    @State private var missions: [OrbRow] = []
    @State private var boardRefreshID = 0
    @State private var loading = true
    @State private var folders: [String] = []
    @State private var collapsed: Set<String> = []
    @State private var expandedMissions: Set<String> = []
    @State private var search = ""
    @State private var filter = "All"
    @State private var error = ""
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var newFolderParent = ""
    @State private var renamingFolder: String?
    @State private var renameFolderDraft = ""
    @State private var movingFolder: String?
    @State private var moveFolderDraft = ""
    @State private var deletingFolder: String?
    @State private var pendingFolderDeletes: Set<String> = []
    @State private var loadedArchived = false
    @State private var renamingMission: OrbRow?
    @State private var settingsMission: OrbRow?
    @State private var sharingMission: OrbRow?
    @State private var missionTitleDraft = ""
    private let moveClipboard = OrbMoveClipboard.shared
    private let api = OrbCore.shared
    private let appearance = OrbProjectAppearance.shared
    private func matchesFilter(_ row: OrbRow, byID: [String: OrbRow]) -> Bool {
        (search.isEmpty || row.name.localizedCaseInsensitiveContains(search) || OrbStyle.displayTitle(row.name).localizedCaseInsensitiveContains(search)) &&
        (filter == "Archived"
            ? row.state == "acknowledged"
            : (row.state != "acknowledged" && !OrbMissionTree.isSupersededInTree(row, byID: byID))) &&
        (filter != "Working" || row.active) &&
        (filter != "Needs attention" || row.missionState.map { $0.isProblem || $0 == .interrupted } == true)
    }
    private var visible: [OrbRow] {
        var byID: [String: OrbRow] = [:]
        for m in missions where byID[m.id] == nil { byID[m.id] = m }
        if !search.isEmpty {
            return missions.filter { matchesFilter($0, byID: byID) }
        }
        return OrbMissionTree.treeRows(missions) { matchesFilter($0, byID: byID) }
    }
    private var nestedRoots: [OrbNestedMission] {
        if !search.isEmpty {
            return visible.map { OrbNestedMission(mission: $0) }
        }
        return OrbMissionTree.nest(visible, placeholder: OrbMissionTree.placeholderParent(project.id))
    }
    private struct FlattenedMissionRow: Identifiable {
        let node: OrbNestedMission
        let depth: Int
        let launched: Int
        let launchedLive: Int
        let versions: Int
        let isExpanded: Bool
        var id: String { node.id }
    }
    private func flatten(_ nodes: [OrbNestedMission], depth: Int = 0) -> [FlattenedMissionRow] {
        var result: [FlattenedMissionRow] = []
        for node in nodes {
            let isExpanded = expandedMissions.contains(node.id)
            let launched = OrbMissionTree.countNested(node)
            let launchedLive = OrbMissionTree.countNested(node, matches: \.active)
            result.append(FlattenedMissionRow(node: node, depth: depth, launched: launched, launchedLive: launchedLive, versions: OrbMissionTree.countVersions(node), isExpanded: isExpanded))
            if isExpanded && !node.children.isEmpty {
                result.append(contentsOf: flatten(node.children, depth: depth + 1))
            }
        }
        return result
    }
    private var filtering: Bool { !search.isEmpty || filter != "All" }
    private var paths: [String] {
        let isDeleting = { (candidate: String) in
            pendingFolderDeletes.contains { candidate == $0 || candidate.hasPrefix($0 + "/") }
        }
        let activeFolders = folders.filter { !isDeleting($0) }
        let sources = (filtering ? [] : activeFolders) + nestedRoots.map(\.mission.folder)
        var all = Set(sources)
        for path in sources {
            let parts = path.split(separator: "/")
            for depth in 1...max(1, parts.count) where depth <= parts.count { all.insert(parts.prefix(depth).joined(separator: "/")) }
        }
        return all.filter { !$0.isEmpty }.sorted()
    }
    private func shown(_ folder: String) -> Bool { !search.isEmpty || !collapsed.contains(where: { folder.hasPrefix($0 + "/") }) }
    private static func folderParent(_ path: String) -> String {
        guard let idx = path.lastIndex(of: "/") else { return "" }
        return String(path[..<idx])
    }
    private static func folderBaseName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
    private var scrollContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                OrbProjectBoardSection(project: project, missions: missions, refreshID: boardRefreshID)
                OrbMissionBoardsSection(project: project, missions: missions, refreshID: boardRefreshID)
                if filter != "All" {
                    HStack {
                        Text(filter)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(OrbStyle.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        Button("Clear filter") { withAnimation(.snappy(duration: 0.18)) { filter = "All" } }
                            .font(.footnote)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }.frame(minHeight: 38)
                }
                if !error.isEmpty { OrbNotice(message: error).padding(.vertical, 6) }
                if loading && missions.isEmpty { conversationSkeletons }
                ForEach(flatten(nestedRoots.filter { $0.mission.folder.isEmpty })) { item in
                    missionRowView(item)
                }
                folderRows
                if !loading && nestedRoots.isEmpty && (folders.isEmpty || filtering) && error.isEmpty {
                    ContentUnavailableView(
                        filtering ? "No matching conversations" : "No conversations yet",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(filtering ? "Try another search or filter." : "Start an agent with the + button.")
                    )
                }
            }.padding(.horizontal, 18)
        }
    }
    private var projectToolbarMenu: some View {
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(["All", "Working", "Needs attention", "Archived"], id: \.self) { option in
                    Text(option)
                }
            }
            if moveClipboard.canDrop(project: project.id, folder: "") {
                Button { Task { await drop(into: "") } } label: { Label("Move here (project root)", systemImage: "arrow.down.to.line") }
            }
            Button { newFolderParent = ""; folderName = ""; newFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
            OrbProjectColorMenu(project: project.id)
            NavigationLink { OrbProjectConcurrencyView(project: project) } label: { Label("Project concurrency", systemImage: "slider.horizontal.3") }
            NavigationLink { OrbDocuments(project: project.id, path: "") } label: { Label("Project context", systemImage: "doc.text") }
            NavigationLink { OrbProjectSecretAccess(slug: project.id) } label: { Label("Secret access", systemImage: "lock.shield") }
        } label: {
            OrbCircle(symbol: "ellipsis")
        }
        .accessibilityLabel("Project actions")
    }
    var body: some View {
        projectScaffold
            .task { await load() }
            .refreshable { boardRefreshID += 1; await load(force: true) }
            .onChange(of: filter) { _, newValue in
                if newValue == "Archived" && !loadedArchived {
                    Task { await load(force: true) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OrbMissionPlacementChanged"))) { note in
                handlePlacementChanged(note)
            }
            .confirmationDialog("Secret approvals affected", isPresented: projectApprovalDialogBinding, titleVisibility: .visible) {
                projectApprovalDialogActions
            } message: {
                if let prompt = moveClipboard.pendingApprovalPrompt {
                    Text(prompt.confirmation.summaryText)
                }
            }
    }

    @ViewBuilder
    private var projectScaffold: some View {
        scrollContent
            .background(OrbStyle.background)
            .navigationTitle(project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(OrbStyle.background.opacity(0.92), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .searchable(text: $search, prompt: "Search conversations")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { projectToolbarMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { OrbConversation(missionID: nil, project: project.id, folder: "") } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New agent").accessibilityIdentifier("new-agent")
                }
            }
            .alert(newFolderParent.isEmpty ? "New folder" : "New subfolder in \(Self.folderBaseName(newFolderParent))", isPresented: $newFolder) {
                TextField("Folder name", text: $folderName).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Create") { Task { await mkdir() } }
                Button("Cancel", role: .cancel) { newFolderParent = ""; folderName = "" }
            }
            .sheet(item: $settingsMission) { row in
                OrbMissionSettingsSheet(missionId: row.id, title: OrbStyle.displayTitle(row.name), readOnly: row.isParticipant)
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $sharingMission) { row in
                OrbShareMissionSheet(missionID: row.id, title: OrbStyle.displayTitle(row.name))
                    .presentationDetents([.medium, .large])
            }
            .alert("Rename conversation", isPresented: Binding(get: { renamingMission != nil }, set: { if !$0 { renamingMission = nil } })) {
                TextField("Title", text: $missionTitleDraft).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save") { if let row = renamingMission { Task { await renameMission(row, to: missionTitleDraft) } } }
                Button("Cancel", role: .cancel) { renamingMission = nil }
            }
            .safeAreaInset(edge: .bottom) { OrbMoveBanner() }
            .alert("Rename folder", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
                TextField("Folder name", text: $renameFolderDraft).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Rename") {
                    if let folder = renamingFolder {
                        Task { await renameFolder(folder, to: renameFolderDraft) }
                    }
                }
                Button("Cancel", role: .cancel) { renamingFolder = nil }
            }
            .alert("Move folder", isPresented: Binding(get: { movingFolder != nil }, set: { if !$0 { movingFolder = nil } })) {
                TextField("Destination folder (empty for root)", text: $moveFolderDraft).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Move") {
                    if let folder = movingFolder {
                        Task { await moveFolder(folder, into: moveFolderDraft) }
                    }
                }
                Button("Cancel", role: .cancel) { movingFolder = nil }
            } message: {
                Text("Enter destination parent folder path within \(project.name), or leave empty to move to the project root.")
            }
            .alert("Delete folder?", isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } })) {
                Button("Delete", role: .destructive) {
                    if let folder = deletingFolder {
                        Task { await deleteFolder(folder) }
                    }
                }
                Button("Cancel", role: .cancel) { deletingFolder = nil }
            } message: {
                if let folder = deletingFolder {
                    Text("Delete \"\(folder)\" and all context files inside? This cannot be undone.")
                }
            }
    }

    private var projectApprovalDialogBinding: Binding<Bool> {
        Binding(
            get: { moveClipboard.pendingApprovalPrompt != nil },
            set: { if !$0 { moveClipboard.cancelPendingApproval() } }
        )
    }

    @ViewBuilder
    private var projectApprovalDialogActions: some View {
        Button("Move & revoke approvals", role: .destructive) {
            Task {
                do { try await moveClipboard.confirmPendingApproval(policy: "revoke"); await load(force: true) }
                catch { self.error = error.localizedDescription }
            }
        }
        Button("Move & keep approvals") {
            Task {
                do { try await moveClipboard.confirmPendingApproval(policy: "keep"); await load(force: true) }
                catch { self.error = error.localizedDescription }
            }
        }
        Button("Cancel", role: .cancel) { moveClipboard.cancelPendingApproval() }
    }

    private func handlePlacementChanged(_ note: Notification) {
        let committed = (note.userInfo?["moves"] as? [OrbPlacementCommitItem]) ?? []
        guard !committed.isEmpty else { return }
        let passedRows = (note.userInfo?["rows"] as? [OrbRow]) ?? []
        var fallbackByID: [String: OrbRow] = [:]
        for r in passedRows where !r.id.isEmpty && fallbackByID[r.id] == nil { fallbackByID[r.id] = r }
        let result = OrbMissionTree.applyPlacementItems(
            to: missions,
            projectSlug: project.id,
            moves: committed,
            fallbackRows: fallbackByID
        )
        if result.changed {
            missions = result.rows
        }
        if !result.missingIDs.isEmpty {
            Task { await load(force: true) }
        }
    }
    private var conversationSkeletons: some View {
        VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { index in
                HStack(alignment: .top, spacing: 12) {
                    OrbListIcon(symbol: "cpu")
                        .opacity(0.45)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(index.isMultiple(of: 2) ? "Conversation title placeholder" : "Conversation title")
                            .font(.subheadline)
                        Text("Agent · Conversation status").font(.caption).foregroundStyle(.secondary)
                    }.redacted(reason: .placeholder)
                    Spacer(minLength: 0)
                }.padding(.vertical, 10)
                    .overlay(alignment: .bottom) { Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 32) }
            }
        }
        .orbShimmer(active: true)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading conversations")
        .accessibilityIdentifier("conversations-loading")
    }
    private var folderRows: some View {
        ForEach(paths.filter(shown), id: \.self) { folder in
            HStack {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        if !collapsed.insert(folder).inserted { collapsed.remove(folder) }
                    }
                    OrbHaptics.selection()
                } label: {
                    HStack(spacing: 10) {
                        OrbListIcon(symbol: "folder", color: appearance.color(project.id))
                        Text(Self.folderBaseName(folder))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(OrbStyle.icon)
                            .rotationEffect(.degrees(collapsed.contains(folder) ? 0 : 90))
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.accessibilityIdentifier("folder.\(folder)")
                NavigationLink { OrbConversation(missionID: nil, project: project.id, folder: folder) } label: { Image(systemName: "plus").font(.system(size: 14)).frame(width: 44, height: 44) }.accessibilityLabel("New agent in \(folder)")
            }
            .contentShape(Rectangle())
            .contextMenu {
                if moveClipboard.canDrop(project: project.id, folder: folder) {
                    Button { Task { await drop(into: folder) } } label: { Label("Move here", systemImage: "arrow.down.to.line") }
                    Divider()
                }
                NavigationLink {
                    OrbConversation(missionID: nil, project: project.id, folder: folder)
                } label: {
                    Label("New agent in folder", systemImage: "plus.bubble")
                }
                Button {
                    newFolderParent = folder
                    folderName = ""
                    newFolder = true
                } label: {
                    Label("New subfolder", systemImage: "folder.badge.plus")
                }
                NavigationLink {
                    OrbDocuments(project: project.id, path: folder)
                } label: {
                    Label("Folder context files", systemImage: "doc.text")
                }
                Divider()
                Button {
                    renameFolderDraft = Self.folderBaseName(folder)
                    renamingFolder = folder
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button {
                    moveFolderDraft = Self.folderParent(folder)
                    movingFolder = folder
                } label: {
                    Label("Move…", systemImage: "folder")
                }
                Divider()
                Button(role: .destructive) {
                    deletingFolder = folder
                } label: {
                    Label("Delete…", systemImage: "trash")
                }
            }
            .padding(.leading, CGFloat(min(36, max(0, folder.split(separator: "/").count - 1) * 12))).padding(.top, 2)
            if !collapsed.contains(folder) || !search.isEmpty {
                ForEach(flatten(nestedRoots.filter { $0.mission.folder == folder })) { item in
                    missionRowView(item)
                        .padding(.leading, 16)
                }
            }
        }
    }
    private func missionRowView(_ item: FlattenedMissionRow) -> some View {
        missionLink(item.node.mission, launched: item.launched, launchedLive: item.launchedLive, versions: item.versions, isVersion: item.node.version, isExpanded: item.isExpanded) {
            withAnimation(.snappy(duration: 0.18)) {
                if !expandedMissions.insert(item.node.id).inserted {
                    expandedMissions.remove(item.node.id)
                }
            }
            OrbHaptics.selection()
        }
        .padding(.leading, CGFloat(min(48, item.depth * 18)))
    }
    @ViewBuilder
    private func statusGlyph(for row: OrbRow) -> some View {
        let _ = OrbMissionUnreadStore.shared.version
        if row.active {
            OrbRunningDots(size: 13)
                .frame(width: 20, height: 22)
        } else {
            OrbListIcon(symbol: row.backend.hasPrefix("cloud_") ? "cloud" : "cpu")
                .overlay(alignment: .bottomTrailing) {
                    if row.missionState?.isProblem == true {
                        Circle().fill(OrbStyle.warning).frame(width: 6, height: 6)
                    } else if OrbMissionUnreadStore.shared.isUnread(row: row) {
                        Circle().fill(Color.blue).frame(width: 6, height: 6)
                    }
                }
        }
    }
    private func missionLink(_ row: OrbRow, launched: Int = 0, launchedLive: Int = 0, versions: Int = 0, isVersion: Bool = false, isExpanded: Bool = false, onToggleLaunched: (() -> Void)? = nil) -> some View {
        let isGoal = !isVersion && (OrbStyle.goalObjective(row.name) != nil || row.raw["goal_mode"].flag)
        // An earlier version is told apart from the current one by harness and model.
        let model = row.raw["model_override"].text
        let cleanTitle = isVersion
            ? ([OrbStyle.serviceName(row.backend), model].filter { !$0.isEmpty }.joined(separator: " · ") + " · earlier")
            : OrbStyle.displayTitle(row.name)
        let rel = OrbStyle.relativeTime(row.updatedAt)
        return HStack(alignment: .top, spacing: 6) {
            NavigationLink { OrbConversation(missionID: row.id, project: project.id, folder: row.folder) } label: {
                HStack(alignment: .top, spacing: 12) {
                    statusGlyph(for: row)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .center, spacing: 6) {
                            if isGoal {
                                HStack(spacing: 3) {
                                    Image(systemName: "target")
                                        .font(.system(size: 9, weight: .semibold))
                                    Text("Goal")
                                        .font(.system(.caption2, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(OrbStyle.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.07), in: Capsule())
                            }
                            Text(cleanTitle)
                                .font(.subheadline.weight(.medium))
                                .orbAdaptiveLineLimit()
                                .truncationMode(.tail)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            if launched == 0, !rel.isEmpty {
                                Text(rel)
                                    .font(.caption2)
                                    .foregroundStyle(OrbStyle.textMuted)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        let serviceLabel = OrbStyle.serviceName(row.backend)
                        let statusLabel = row.state == "unknown" ? "" : OrbStyle.statusLabel(row.state)
                        let subtitleText: String = {
                            if row.isPlaceholder && serviceLabel.isEmpty && statusLabel.isEmpty {
                                let sourceProj = row.raw["project"].text
                                return (!sourceProj.isEmpty && sourceProj != project.id) ? sourceProj : "Parent conversation"
                            }
                            return [serviceLabel, statusLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                        }()
                        Text(subtitleText)
                            .font(.caption)
                            .foregroundStyle(row.active ? OrbStyle.textSecondary : OrbStyle.textMuted)
                            .orbAdaptiveLineLimit(1, accessibility: 2)
                    }
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbPressButtonStyle(onPressDown: { OrbReadCache.prefetchSingle(row.id, row: row) }))
            .accessibilityIdentifier("mission.\(row.id)")

            if launched > 0 || versions > 0, let onToggleLaunched {
                let badgeColor = launchedLive > 0 ? OrbStyle.success : OrbStyle.textSecondary
                Button(action: onToggleLaunched) {
                    HStack(alignment: .center, spacing: 6) {
                        HStack(spacing: 3) {
                            if launched > 0 {
                                Text(launchedLive > 0 ? "\(launchedLive)/\(launched)" : "\(launched)")
                                    .font(.caption2.weight(.medium).monospacedDigit())
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            } else {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8.5, weight: .bold))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        }
                        .foregroundStyle(badgeColor)
                        .padding(.leading, 6)
                        .padding(.trailing, 5)
                        .padding(.vertical, 2)
                        .background(
                            Color.white.opacity(isExpanded ? 0.10 : 0.05),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                launchedLive > 0
                                    ? OrbStyle.success.opacity(0.35)
                                    : (isExpanded ? OrbStyle.borderStrong : OrbStyle.border),
                                lineWidth: 0.75
                            )
                        )

                        if !rel.isEmpty {
                            Text(rel)
                                .font(.caption2)
                                .foregroundStyle(OrbStyle.textMuted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.top, 9)
                    .padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(launched > 0 ? "\(isExpanded ? "Hide" : "Show") \(launched) subagents for \(cleanTitle)" : "\(isExpanded ? "Hide" : "Show") \(versions) earlier versions of \(cleanTitle)")
                .accessibilityIdentifier("mission.subagents.\(row.id)")
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(OrbStyle.border).frame(height: 0.5).padding(.leading, 32)
        }
        .contextMenu { missionMenu(row) }
    }
    /// Rename and Move work at any time; a running agent is stopped before it is archived.
    @ViewBuilder private func missionMenu(_ row: OrbRow) -> some View {
        if row.isParticipant {
            Button { settingsMission = row } label: { Label("Mission settings…", systemImage: "slider.horizontal.3") }
            Divider()
            Button(role: .destructive) {
                Task {
                    do {
                        try await OrbMissionSharing.leaveSharedMission(missionID: row.id)
                        invalidate(row)
                        await load(force: true)
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            } label: {
                Label("Leave shared mission", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } else {
            Button { missionTitleDraft = OrbStyle.displayTitle(row.name); renamingMission = row } label: { Label("Rename", systemImage: "pencil") }
            Button { moveClipboard.pick(row, from: project.id, within: missions) } label: { Label("Move…", systemImage: "folder") }
            Button { sharingMission = row } label: { Label("Share…", systemImage: "person.2") }
            Button { settingsMission = row } label: { Label("Mission settings…", systemImage: "slider.horizontal.3") }
            Divider()
            if row.missionState?.canReopen == true {
                Button { Task { await setStatus(row, "paused") } } label: {
                    Label(row.state == "acknowledged" ? "Restore" : "Reopen", systemImage: "arrow.uturn.backward")
                }
            }
            if row.state != "acknowledged" {
                if row.active || row.raw["execution"]["state"].text == "running" {
                    Button(role: .destructive) { Task { await stopAndArchive(row) } } label: { Label("Stop & archive", systemImage: "archivebox") }
                } else {
                    Button { Task { await setStatus(row, "acknowledged") } } label: { Label("Archive", systemImage: "archivebox") }
                }
            }
        }
    }
    private func invalidate(_ row: OrbRow) {
        OrbReadCache.invalidate("mission:\(row.id)")
        OrbReadCache.invalidate("project:\(project.id)")
        OrbReadCache.invalidate("project:\(project.id):all")
    }
    private func setStatus(_ row: OrbRow, _ status: String) async {
        do {
            _ = try await api.call("/api/control/missions/\(OrbCore.escape(row.id))/status", method: "POST", body: .object(["status": .string(status)]))
            invalidate(row)
            await load(force: true)
        } catch { self.error = error.localizedDescription }
    }
    private func renameMission(_ row: OrbRow, to raw: String) async {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != row.name else { return }
        do {
            _ = try await api.call("/api/control/missions/\(OrbCore.escape(row.id))/title", method: "POST", body: .object(["title": .string(title)]))
            invalidate(row)
            await load(force: true)
        } catch { self.error = error.localizedDescription }
    }
    /// Archiving only changes status, so a live runner is cancelled and must
    /// settle first; otherwise it would keep working on an archived conversation.
    private func stopAndArchive(_ row: OrbRow) async {
        do {
            _ = try await api.call("/api/control/missions/\(OrbCore.escape(row.id))/\(row.cloud ? "cloud/cancel" : "cancel")", method: "POST")
            for _ in 0..<30 {
                let mission = OrbRow(try await api.call("/api/control/missions/\(OrbCore.escape(row.id))"))
                if !mission.active && mission.raw["execution"]["state"].text != "running" {
                    await setStatus(row, "acknowledged")
                    return
                }
                try await Task.sleep(for: .seconds(1))
            }
            self.error = "The agent is still stopping. Try archiving again in a moment."
            invalidate(row)
            await load(force: true)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch { self.error = error.localizedDescription }
    }
    private func drop(into folder: String) async {
        do {
            if try await moveClipboard.drop(project: project.id, folder: folder) {
                await load(force: true)
            }
        } catch { self.error = error.localizedDescription }
    }
    private func apply(_ value: OrbJSON) {
        let rawRows = value["missions"].items.map { OrbRow($0) }
        let ownIDs = Set(rawRows.map(\.id))
        let scoped = OrbMissionTree.filterToProjectScope(rawRows, projectSlug: project.id, ownIDs: ownIDs).filter(\.mobile)
        let nextMissions = OrbMissionTree.mergePendingStagedRows(scoped, projectSlug: project.id)
        if missions != nextMissions { missions = nextMissions }
        if case .object(let entries) = value["manifest"]["entries"] {
            let nextFolders = entries
                .filter { $0.value["directory"].flag && $0.key != "attachments" && !$0.key.hasPrefix("attachments/") }
                .map(\.key)
                .sorted()
            if folders != nextFolders { folders = nextFolders }
        }
    }
    private func load(force: Bool = false) async {
        let includeArchived = filter == "Archived"
        let cacheKey = includeArchived ? "project:\(project.id):all" : "project:\(project.id)"
        let cached = await OrbReadCache.readAsync(cacheKey)
        let fallback = cached == nil ? await OrbReadCache.readAsync("project:\(project.id)") : nil
        guard !Task.isCancelled else { return }
        if let cached = cached ?? fallback {
            apply(cached)
            loading = false
        }
        defer { loading = false }
        do {
            let value = try await OrbReadCache.project(project.id, includeArchived: includeArchived, force: force)
            guard !Task.isCancelled else { return }
            if includeArchived { loadedArchived = true }
            apply(value); loading = false; error = ""
            await OrbReadCache.prefetch(nestedRoots.map(\.mission))
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch { self.error = error.localizedDescription }
    }
    private func mkdir() async {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return }
        let fullPath = newFolderParent.isEmpty ? trimmed : "\(newFolderParent)/\(trimmed)"
        do {
            _ = try await api.call("/api/projects/\(OrbCore.escape(project.id))/file/mkdir", method: "POST", body: .object(["path": .string(fullPath)]))
            folderName = ""
            newFolderParent = ""
            OrbReadCache.invalidate("project:\(project.id)")
            OrbReadCache.invalidate("project:\(project.id):all")
            await load(force: true)
        } catch { self.error = error.localizedDescription }
    }
    private func migrateVirtualFolderMissions(from folder: String, to destination: String) async {
        let batches = OrbMissionTree.planVirtualFolderMigration(missions: missions, from: folder, to: destination)
        var alreadyMoved: Set<String> = []
        for batch in batches {
            let remaining = batch.ids.filter { !alreadyMoved.contains($0) }
            guard !remaining.isEmpty else { continue }
            if let moved = try? await api.moveMissions(ids: remaining, project: project.id, folder: batch.folder) {
                alreadyMoved.formUnion(moved.map(\.missionID))
            }
        }
    }
    private func renameFolder(_ folder: String, to rawNewName: String) async {
        let input = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty && !input.contains("/") && !input.contains("\\") else {
            self.error = "Enter a folder name without slashes."
            return
        }
        let parent = Self.folderParent(folder)
        let destination = parent.isEmpty ? input : "\(parent)/\(input)"
        guard destination != folder else { return }
        do {
            if folders.contains(where: { $0 == folder || $0.hasPrefix(folder + "/") }) {
                let res = try await api.call(
                    "/api/projects/\(OrbCore.escape(project.id))/file/transfer",
                    method: "POST",
                    body: .object(["path": .string(folder), "destination": .string(destination), "copy": .bool(false)])
                )
                OrbCore.applyTransferMovedMissions(res, fallbackProject: project.id)
            } else {
                _ = try await api.call(
                    "/api/projects/\(OrbCore.escape(project.id))/file/mkdir",
                    method: "POST",
                    body: .object(["path": .string(destination)])
                )
                await migrateVirtualFolderMissions(from: folder, to: destination)
            }
            OrbReadCache.invalidate("project:\(project.id)")
            OrbReadCache.invalidate("project:\(project.id):all")
            await load(force: true)
        } catch { self.error = error.localizedDescription }
    }
    private func moveFolder(_ folder: String, into rawParent: String) async {
        let parent = rawParent.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = Self.folderBaseName(folder)
        let destination = parent.isEmpty ? base : "\(parent)/\(base)"
        guard destination != folder else { return }
        if destination.hasPrefix(folder + "/") {
            self.error = "Cannot move a folder inside itself."
            return
        }
        do {
            if folders.contains(where: { $0 == folder || $0.hasPrefix(folder + "/") }) {
                let res = try await api.call(
                    "/api/projects/\(OrbCore.escape(project.id))/file/transfer",
                    method: "POST",
                    body: .object(["path": .string(folder), "destination": .string(destination), "copy": .bool(false)])
                )
                OrbCore.applyTransferMovedMissions(res, fallbackProject: project.id)
            } else {
                _ = try await api.call(
                    "/api/projects/\(OrbCore.escape(project.id))/file/mkdir",
                    method: "POST",
                    body: .object(["path": .string(destination)])
                )
                await migrateVirtualFolderMissions(from: folder, to: destination)
            }
            OrbReadCache.invalidate("project:\(project.id)")
            OrbReadCache.invalidate("project:\(project.id):all")
            await load(force: true)
        } catch { self.error = error.localizedDescription }
    }
    private func deleteFolder(_ folder: String) async {
        guard !pendingFolderDeletes.contains(folder) else { return }
        if OrbMissionTree.hasBlockingFolderMissions(missions, folder: folder) {
            self.error = "Move or archive the agents in \"\(folder)\" before deleting it."
            return
        }
        pendingFolderDeletes.insert(folder)
        defer { pendingFolderDeletes.remove(folder) }
        do {
            let check = try await api.call("/api/control/missions?project=\(OrbCore.escape(project.id))&folder_prefix=\(OrbCore.escape(folder))&limit=200")
            if OrbMissionTree.hasBlockingFolderMissions(check.items.map { OrbRow($0) }, folder: folder) {
                self.error = "Move or archive the agents in \"\(folder)\" before deleting it."
                return
            }
            _ = try await api.call("/api/projects/\(OrbCore.escape(project.id))/file?path=\(OrbCore.escape(folder))", method: "DELETE")
            folders.removeAll { $0 == folder || $0.hasPrefix(folder + "/") }
            OrbReadCache.invalidate("project:\(project.id)")
            OrbReadCache.invalidate("project:\(project.id):all")
            await load(force: true)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A conversation picked up with "Move", waiting for a destination chosen by
/// long-pressing a folder, the project menu, or another project.
@MainActor @Observable
final class OrbMoveClipboard {
    struct PendingApprovalPrompt: Equatable {
        let mission: OrbRow
        let sourceProject: String
        let destinationProject: String
        let destinationFolder: String
        let rootIDs: [String]
        let descendantIDs: [String]
        let familyRows: [OrbRow]
        let confirmation: OrbApprovalTransferConfirmationError
    }

    static let shared = OrbMoveClipboard()
    private(set) var mission: OrbRow?
    private(set) var sourceProject = ""
    private(set) var rootIDs: [String] = []
    private(set) var descendantIDs: [String] = []
    private(set) var familyRows: [OrbRow] = []
    private(set) var pendingApprovalPrompt: PendingApprovalPrompt?

    func pick(_ mission: OrbRow, from project: String, within rows: [OrbRow] = []) {
        self.mission = mission
        self.sourceProject = project
        let sub = OrbMissionTree.subtree(rows, rootIDs: [mission.id])
        let activeRows = sub.isEmpty ? [mission] : sub
        self.familyRows = activeRows
        OrbHierarchy.retainStagedRows(activeRows)
        let roots = sub.filter { $0.parentMissionID == nil }.map(\.id)
        self.rootIDs = roots.isEmpty ? [mission.id] : roots
        let rootSet = Set(self.rootIDs)
        self.descendantIDs = sub.map(\.id).filter { !rootSet.contains($0) }
        OrbHaptics.selection()
    }

    func clear() {
        mission = nil
        sourceProject = ""
        rootIDs = []
        descendantIDs = []
        familyRows = []
        pendingApprovalPrompt = nil
    }

    func cancelPendingApproval() {
        pendingApprovalPrompt = nil
    }

    func canDrop(project: String, folder: String) -> Bool {
        guard let mission else { return false }
        return project != sourceProject || OrbRow.normalizeFolder(folder) != mission.folder
    }

    /// Moves the picked mission (and its subtree/family) via `POST /api/control/missions/move`.
    /// Returns `true` when committed immediately, or `false` when paused for user confirmation on cross-project secret approvals.
    @discardableResult
    func drop(project: String, folder: String, approvalPolicy: String = "check") async throws -> Bool {
        guard let mission else { return false }
        let normalizedFolder = OrbRow.normalizeFolder(folder)
        let opID = OrbHierarchy.allocateOpID()
        let activeRootIDs = rootIDs.isEmpty ? [mission.id] : rootIDs
        let activeFamilyRows = familyRows.isEmpty ? [mission] : familyRows
        OrbHierarchy.retainStagedRows(activeFamilyRows)
        var familyByID: [String: OrbRow] = [:]
        for r in activeFamilyRows where !r.id.isEmpty && familyByID[r.id] == nil { familyByID[r.id] = r }
        let rootSet = Set(activeRootIDs)
        let allIDs = activeRootIDs + descendantIDs
        let optimistic = OrbHierarchy.stageOptimisticPlacement(
            rootIDs: activeRootIDs,
            descendantIDs: descendantIDs,
            project: project,
            folder: normalizedFolder,
            opID: opID
        )
        if !optimistic.isEmpty {
            let previewItems = allIDs.filter { optimistic.contains($0) }.map { mid in
                let isChild = !rootSet.contains(mid) || OrbHierarchy.parent(of: mid) != nil
                let rev = OrbHierarchy.placement(of: mid)?.revision ?? mission.placementRevision
                return OrbPlacementCommitItem(
                    missionID: mid,
                    project: project,
                    folder: isChild ? "" : normalizedFolder,
                    placementRevision: rev,
                    isPreview: true
                )
            }
            OrbReadCache.applyPlacementCommit(previewItems, fallbackRows: familyByID, persistToDisk: false)
            NotificationCenter.default.post(
                name: Notification.Name("OrbMissionPlacementChanged"),
                object: nil,
                userInfo: ["moves": previewItems, "rows": activeFamilyRows]
            )
        }
        do {
            _ = try await OrbCore.shared.moveMissions(
                ids: [mission.id],
                project: project,
                folder: normalizedFolder,
                approvalPolicy: approvalPolicy,
                clientOpID: opID,
                fallbackRows: activeFamilyRows
            )
            OrbReadCache.invalidate("mission:\(mission.id)")
            OrbUsageTelemetry.shared.trackAction(.sidebarMove, surface: "project")
            OrbHaptics.success()
            clear()
            return true
        } catch let confirmation as OrbApprovalTransferConfirmationError {
            let rolledBack = OrbHierarchy.rollbackOptimisticPlacement(missionIDs: allIDs, opID: opID)
            let rollbackItems = rolledBack.compactMap { mid -> OrbPlacementCommitItem? in
                guard let snap = OrbHierarchy.placement(of: mid) else { return nil }
                return OrbPlacementCommitItem(
                    missionID: mid,
                    project: snap.project,
                    folder: snap.folder,
                    placementRevision: snap.revision
                )
            }
            if !rollbackItems.isEmpty {
                OrbReadCache.applyPlacementCommit(rollbackItems, fallbackRows: familyByID, persistToDisk: false)
                NotificationCenter.default.post(
                    name: Notification.Name("OrbMissionPlacementChanged"),
                    object: nil,
                    userInfo: ["moves": rollbackItems, "rows": activeFamilyRows]
                )
            }
            pendingApprovalPrompt = PendingApprovalPrompt(
                mission: mission,
                sourceProject: sourceProject,
                destinationProject: project,
                destinationFolder: normalizedFolder,
                rootIDs: activeRootIDs,
                descendantIDs: descendantIDs,
                familyRows: activeFamilyRows,
                confirmation: confirmation
            )
            return false
        } catch {
            let rolledBack = OrbHierarchy.rollbackOptimisticPlacement(missionIDs: allIDs, opID: opID)
            let rollbackItems = rolledBack.compactMap { mid -> OrbPlacementCommitItem? in
                guard let snap = OrbHierarchy.placement(of: mid) else { return nil }
                return OrbPlacementCommitItem(
                    missionID: mid,
                    project: snap.project,
                    folder: snap.folder,
                    placementRevision: snap.revision
                )
            }
            if !rollbackItems.isEmpty {
                OrbReadCache.applyPlacementCommit(rollbackItems, fallbackRows: familyByID, persistToDisk: false)
                NotificationCenter.default.post(
                    name: Notification.Name("OrbMissionPlacementChanged"),
                    object: nil,
                    userInfo: ["moves": rollbackItems, "rows": activeFamilyRows]
                )
            }
            throw error
        }
    }

    func confirmPendingApproval(policy: String) async throws {
        guard let prompt = pendingApprovalPrompt else { return }
        pendingApprovalPrompt = nil
        if self.mission == nil {
            self.mission = prompt.mission
            self.sourceProject = prompt.sourceProject
            self.rootIDs = prompt.rootIDs
            self.descendantIDs = prompt.descendantIDs
            self.familyRows = prompt.familyRows
        }
        _ = try await drop(project: prompt.destinationProject, folder: prompt.destinationFolder, approvalPolicy: policy)
    }
}

/// Shown while a conversation is picked up for moving.
struct OrbMoveBanner: View {
    private let clipboard = OrbMoveClipboard.shared
    var body: some View {
        if let mission = clipboard.mission {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").foregroundStyle(OrbStyle.textSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Moving “\(OrbStyle.displayTitle(mission.name))”").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("Long-press a folder or project, then choose Move here.").font(.caption).foregroundStyle(OrbStyle.textSecondary)
                }
                Spacer(minLength: 4)
                Button("Cancel") { clipboard.clear() }.font(.subheadline.weight(.medium)).accessibilityIdentifier("move.cancel")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(OrbStyle.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OrbStyle.border, lineWidth: 0.75))
            .padding(.horizontal, 14).padding(.bottom, 6)
            .accessibilityIdentifier("move.banner")
        }
    }
}

/// The root tint is `.primary` (white in dark mode) for navigation; a switch with that
/// tint is a white track under a white knob, so on and off looked the same.
struct OrbSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(OrbStyle.success)
    }
}

/// Connection failure card: plain-language message, the failing URL, and two ways out.
struct OrbConnectionIssueCard: View {
    let issue: OrbConnectionIssue
    let onChangeServer: () -> Void
    let onUseDefault: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(issue.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            Text(issue.serverURL)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(OrbStyle.textSecondary)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Text(issue.message).font(.footnote).foregroundStyle(OrbStyle.textSecondary)
            HStack(spacing: 8) {
                if issue.offerUseDefault {
                    button("Use default", primary: issue.recommendDefault, action: onUseDefault)
                        .accessibilityIdentifier("orb.connection.useDefault")
                }
                button("Change server", primary: !issue.recommendDefault, action: onChangeServer)
                    .accessibilityIdentifier("orb.connection.changeServer")
            }
            if !issue.technicalDetail.isEmpty {
                OrbNotice(message: "Details\n\nlog tail:\n\(issue.technicalDetail)")
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OrbStyle.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orb.connectionIssue")
    }
    private func button(_ label: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(primary ? Color.black : Color.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(primary ? Color.white : Color.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// ISO 8601 timestamps from Core, parsed once: list rows, turn summaries and the
/// Working clock re-read the same strings on every render.
enum OrbDateCache {
    private struct State {
        var dates: [String: Date] = [:]
        let fractional: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        let plain = ISO8601DateFormatter()
    }
    private static let state = Mutex(State())

    static func parse(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        return state.withLock { s in
            if let hit = s.dates[raw] { return hit }
            guard let date = s.fractional.date(from: raw) ?? s.plain.date(from: raw) else { return nil }
            if s.dates.count > 4096 { s.dates.removeAll(keepingCapacity: true) }
            s.dates[raw] = date
            return date
        }
    }
}
