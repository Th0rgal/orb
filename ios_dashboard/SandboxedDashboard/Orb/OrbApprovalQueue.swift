import SwiftUI

// MARK: - Approval queue

/// Every request a mission raises for the user's approval, of any kind
/// (`secret`, `privilege`, `mission_access`), as Core lists it
/// (`GET /api/approvals/queue`, src/api/approval_queue.rs). Approving signs
/// `{kind, id, digest}` for each item with one Face ID / Touch ID; Core admits
/// the batch only when every item is still pending, unchanged and, if critical,
/// confirmed (the Lean `orb_verify_approval` gate). Same names as desktop
/// `approvalQueue.ts` and Android `OrbApprovalQueue.kt`, checked against
/// `shared/orb-spec/fixtures/approvals.json`.
@MainActor
@Observable
final class OrbApprovalQueue {
    static let shared = OrbApprovalQueue()
    private(set) var items: [OrbJSON] = []
    /// Set when an approval notification is tapped; the home view opens the sheet.
    var openRequested = false
    private var endpoint = ""

    private static let secretVerb = ["read": "Read", "write": "Store", "delete": "Delete", "move": "Move"]
    private static let riskOrder = ["critical", "elevated", "routine"]

    /// What approving does, in a few words ("Root on its own node", "Store DEPLOY_TOKEN").
    static func title(_ i: OrbJSON) -> String {
        let r = i["request"]
        switch i["kind"].text {
        case "desktop_control": return "Control live desktop"
        case "privilege": return OrbPrivilegeAccessMonitor.title(r)
        case "mission_access":
            let verb = (i["tier"].text == "control_mission" || r["scope"].text == "control") ? "Control" : "Read"
            return "\(verb) \(OrbMissionAccessMonitor.mission(r["target_title"].text, r["target_mission_id"].text))"
        default:
            let verb = secretVerb[i["tier"].text] ?? "Read"
            if !r["key"].text.isEmpty { return "\(verb) \(r["key"].text)" }
            return r["all_projects"].flag ? "\(verb) every secret project" : "\(verb) a whole secret project"
        }
    }

    static func requester(_ i: OrbJSON) -> String {
        OrbMissionAccessMonitor.requester(i)
    }

    /// The fine print: what it unlocks and for how long, and for secrets the
    /// project a write lands in, a delete removes from, or a move goes between.
    static func detail(_ i: OrbJSON, projectName: (String) -> String = { String($0.prefix(8)) }) -> String {
        let r = i["request"]
        func project(_ key: String) -> String { r[key].text.isEmpty ? "" : projectName(r[key].text) }
        switch i["kind"].text {
        case "secret":
            let from = project("project_id")
            switch i["tier"].text {
            case "move":
                let to = project("target_project_id")
                return "From \(from.isEmpty ? "unknown project" : from) to \(to.isEmpty ? "unknown project" : to)"
            case "delete": return "From \(from.isEmpty ? "unknown project" : from)"
            case "write": return from.isEmpty ? "" : "Into \(from)"
            default: return ""
            }
        case "desktop_control":
            return "Allows screenshots and input · \(Int(r["ttl_minutes"].doubleValue ?? 0)) min maximum"
        case "privilege": return "Allows \(OrbPrivilegeAccessMonitor.unlocks(r)) · \(OrbPrivilegeAccessMonitor.lifetime(r))"
        case "mission_access":
            let hrs = Int(r["ttl_hours"].doubleValue ?? 0)
            return (i["tier"].text == "control_mission" || r["scope"].text == "control")
                ? "Allows messages, answers, cancel and resume · \(hrs) h"
                : "Read only · \(hrs) h · no messages, cancel or resume"
        default: return ""
        }
    }

    static func isCritical(_ i: OrbJSON) -> Bool { i["risk"].text == "critical" }

    /// The "Approve all" line: risks most severe first, then who asks.
    struct Summary: Equatable { let risks: String; let missions: String; let critical: Int }
    static func summary(_ items: [OrbJSON]) -> Summary {
        let risks = riskOrder.compactMap { k -> String? in
            let n = items.filter { $0["risk"].text == k }.count
            return n > 0 ? "\(n) \(k)" : nil
        }
        return Summary(
            risks: risks.joined(separator: " · "),
            missions: Set(items.map(requester)).sorted().joined(separator: ", "),
            critical: items.filter(isCritical).count
        )
    }

    /// What "Approve all" covers: critical items only when ticked.
    /// Core's per-signature limit (`MAX_BATCH` in src/api/approval_queue.rs).
    static let maxBatch = 20

    /// What "Approve N" under the normal rows covers: the non-critical items
    /// only, at most `maxBatch`; the rest stay for the next signature.
    static func normalBatch(_ items: [OrbJSON]) -> [OrbJSON] {
        Array(items.filter { !isCritical($0) }.prefix(maxBatch))
    }

    /// What "Approve all" covers: every item, critical ones first so the
    /// device prompt names them before anything else; at most `maxBatch`.
    static func allBatch(_ items: [OrbJSON]) -> [OrbJSON] {
        let rank = { (i: OrbJSON) in riskOrder.firstIndex(of: i["risk"].text) ?? riskOrder.count }
        let sorted = items.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return Array(sorted.prefix(maxBatch))
    }

    /// The bottom button: plain "Approve all", or red with the critical count.
    static func approveAllLabel(_ items: [OrbJSON]) -> String {
        let all = allBatch(items), critical = all.filter(isCritical).count
        return critical == 0 ? "Approve all" : "Approve all (\(all.count), incl. \(critical) critical)"
    }

    /// The signed body: each item by Core's digest. A single item is its own confirmation.
    static func batchBody(_ items: [OrbJSON]) -> OrbJSON {
        .object([
            "items": .array(items.map { .object(["kind": $0["kind"], "id": $0["id"], "digest": $0["digest"]]) }),
            "confirm_critical": .bool(items.contains(where: isCritical)),
        ])
    }

    /// What the device prompt says: every item, critical first.
    static func signingReason(_ items: [OrbJSON]) -> String {
        if items.count == 1 { return "\(title(items[0])) for \(requester(items[0]))" }
        let rank = { (i: OrbJSON) in riskOrder.firstIndex(of: i["risk"].text) ?? riskOrder.count }
        let sorted = items.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return "Approve \(items.count) requests (\(summary(items).risks)): " + sorted.map(title).joined(separator: "; ")
    }

    /// The kind's own approve route and body, for a Core without the queue.
    static func legacyApprove(_ i: OrbJSON) -> (String, OrbJSON) {
        let id = OrbCore.escape(i["id"].text), r = i["request"]
        switch i["kind"].text {
        case "desktop_control":
            return ("/api/mac-tether/requests/\(id)/approve",
                    .object(["effective_scope": .string("desktop_control"), "ttl_minutes": r["ttl_minutes"]]))
        case "privilege":
            return ("/api/privilege-access/\(id)/approve", .object(["ttl_minutes": r["ttl_minutes"], "session_scoped": .bool(r["session_scoped"].flag)]))
        case "mission_access":
            return ("/api/mission-access/\(id)/approve", .object(["ttl_hours": r["ttl_hours"]]))
        default:
            return ("/api/bitwarden/requests/\(id)/approve", .object([:]))
        }
    }

    static func denyPath(_ i: OrbJSON) -> String {
        let id = OrbCore.escape(i["id"].text)
        switch i["kind"].text {
        case "desktop_control": return "/api/mac-tether/requests/\(id)/deny"
        case "privilege": return "/api/privilege-access/\(id)/deny"
        case "mission_access": return "/api/mission-access/\(id)/deny"
        default: return "/api/bitwarden/requests/\(id)/reject"
        }
    }

    /// Risk of a kind's tier, as Core assigns it (approvals.json `risk`).
    static func riskOf(kind: String, tier: String, request: OrbJSON = .null) -> String {
        switch kind {
        case "privilege": return tier == "root_exec" ? "critical" : tier == "service_deploy" ? "elevated" : "routine"
        case "mission_access": return "elevated"
        default:
            if tier == "delete" || tier == "move" { return "critical" }
            return tier == "write" || request["all_projects"].flag ? "elevated" : "routine"
        }
    }

    /// A per-kind request as a queue item, for a Core without the queue. No
    /// digest: approved through the kind's own signed route.
    static func legacyItem(kind: String, _ r: OrbJSON) -> OrbJSON {
        let tier = kind == "privilege" ? r["scope"].text : kind == "secret" ? r["kind"].text : (r["scope"].text == "control" ? "control_mission" : "read_mission")
        let target = kind == "privilege" ? r["target_host"].text
            : kind == "mission_access" ? r["target_mission_id"].text
            : [r["key"].text, r["project_id"].text, "*"].first { !$0.isEmpty } ?? "*"
        let mission = r["requester_mission_id"].text.isEmpty ? r["mission_id"].text : r["requester_mission_id"].text
        let title = r["requester_title"].text.isEmpty ? r["mission_title"] : r["requester_title"]
        let subject = r["requester_subject"] != .null ? r["requester_subject"] : r["requester"]
        return .object([
            "kind": .string(kind), "id": r["id"],
            "requester_mission_id": mission.isEmpty ? .null : .string(mission),
            "requester_title": title,
            "requester_subject": subject,
            "requester_label": r["requester_label"],
            "tier": .string(tier), "target": .string(target), "risk": .string(riskOf(kind: kind, tier: tier, request: r)),
            "reason": r["reason"], "created_at": r["created_at"], "digest": .string(""), "request": r, "legacy": .bool(true),
        ])
    }

    /// Pending items built from the per-kind lists the earlier clients used,
    /// each list on its own so one failure never hides the others' requests.
    static func legacyItems(privilege: OrbJSON?, secrets: OrbJSON?, missions: OrbJSON?) -> [OrbJSON] {
        let p = (privilege?["requests"].items ?? []).filter { $0["state"].text == "pending" }.map { legacyItem(kind: "privilege", $0) }
        let s = (secrets?["requests"].items ?? []).filter { $0["status"].text == "pending" }.map { legacyItem(kind: "secret", $0) }
        let m = (missions?["requests"].items ?? []).filter { $0["state"].text == "pending" }.map { legacyItem(kind: "mission_access", $0) }
        return (p + s + m).sorted { $0["created_at"].text > $1["created_at"].text }
    }

    @discardableResult
    func refresh() async -> Bool {
        let current = OrbCore.shared.endpoint
        if current != endpoint { items = []; endpoint = current }
        let next: [OrbJSON]
        do {
            let response = try await OrbCore.shared.call("/api/approvals/queue")
            next = response["items"].items + response["desktop_controls"].items
        } catch let error as OrbHTTPError where error.status == 404 || error.status == 405 {
            // Core predates /api/approvals: read the per-kind lists instead.
            async let privilege = Log.attempt(.network, "privilege access", { try await OrbCore.shared.call("/api/privilege-access") })
            async let secrets = Log.attempt(.network, "secret requests", { try await OrbCore.shared.call("/api/bitwarden/broker") })
            async let missions = Log.attempt(.network, "mission access", { try await OrbCore.shared.call("/api/mission-access") })
            let (p, s, m) = await (privilege, secrets, missions)
            if p == nil && s == nil && m == nil { return false }
            next = Self.legacyItems(privilege: p, secrets: s, missions: m)
        } catch {
            // Keep what is on screen: a failed read never erases requests.
            Log.error(.network, "approval queue", error)
            return false
        }
        guard current == OrbCore.shared.endpoint else { return true }
        items = next
        return true
    }

    func poll() async {
        await Poller.run(every: .seconds(10)) { await refresh() }
    }

    func approve(_ items: [OrbJSON]) async throws {
        let reason = Self.signingReason(items)
        let enrolled = OrbApprovalKey.deviceId != nil && OrbApprovalKey.publicKey != nil
        let hasDesktop = items.contains { $0["kind"].text == "desktop_control" }
        if hasDesktop && !enrolled {
            throw NSError(domain: "orb.approvals", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Enroll this biometric device to approve desktop control"])
        }
        if !enrolled, let message = await OrbBiometric.authenticate(reason: reason) {
            throw NSError(domain: "orb.approvals", code: 1, userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Cancelled" : message])
        }
        let individual = items.filter { $0["legacy"].flag || $0["kind"].text == "desktop_control" }
        let batch = items.filter { !$0["legacy"].flag && $0["kind"].text != "desktop_control" }
        for i in individual {
            let (path, body) = Self.legacyApprove(i)
            _ = try await OrbApprovalKey.signedCall(path, method: "POST", body: body, summary: Self.signingReason([i]))
        }
        if !batch.isEmpty {
            _ = try await OrbApprovalKey.signedCall("/api/approvals/approve-all", method: "POST",
                                                   body: Self.batchBody(batch), summary: Self.signingReason(batch))
        }
        await refresh()
    }

    func deny(_ item: OrbJSON) async throws {
        _ = try await OrbApprovalKey.signedCall(Self.denyPath(item), method: "POST", summary: "Decline: \(Self.title(item))")
        await refresh()
    }
}

/// Home banner for every pending approval; one tap opens the queue.
struct OrbApprovalQueueBanner: View {
    let count: Int
    let critical: Int
    let open: () -> Void
    var body: some View {
        if count > 0 {
            Button(action: open) {
                HStack(spacing: 10) {
                    Image(systemName: critical > 0 ? "lock.trianglebadge.exclamationmark" : "checkmark.shield")
                        .foregroundStyle(critical > 0 ? OrbStyle.error : OrbStyle.warning)
                    Text(count == 1 ? "A request is waiting for your approval" : "\(count) requests are waiting for your approval")
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    Text("\(count)")
                        .font(.system(.caption, weight: .bold)).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(OrbStyle.warning.opacity(0.25), in: Capsule())
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(OrbStyle.textSecondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(OrbStyle.elevated, in: RoundedRectangle(cornerRadius: OrbStyle.panelRadius))
                .overlay(RoundedRectangle(cornerRadius: OrbStyle.panelRadius).stroke(OrbStyle.borderStrong))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .accessibilityIdentifier("home.approvals")
        }
    }
}

/// Every pending approval: Allow / Deny per row, and "Approve all" with one
/// Face ID / Touch ID. Critical rows stand out and stay out of "Approve all"
/// unless ticked. Scope and lifetime choices stay in each kind's own sheet.
struct OrbApprovalQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var queue = OrbApprovalQueue.shared
    /// Bitwarden project names for secret rows.
    @State private var secrets = OrbSecretRequestMonitor.shared
    @State private var acting = false
    @State private var error = ""
    @State private var secretSheet = false
    @State private var privilegeSheet = false
    @State private var accessSheet = false

    var body: some View {
        NavigationStack {
            List {
                OrbSettingsError(message: error)
                if queue.items.isEmpty {
                    Section { Text("Nothing is waiting for your approval.").foregroundStyle(.secondary) }
                } else {
                    // One list: normal rows, "Approve N" for them, then the
                    // critical ones in red, then "Approve all".
                    let normal = queue.items.filter { !OrbApprovalQueue.isCritical($0) }
                    let critical = queue.items.filter(OrbApprovalQueue.isCritical)
                    Section {
                        ForEach(normal, id: \.selfID) { row($0) }
                        if !normal.isEmpty && !critical.isEmpty {
                            approveButton(OrbApprovalQueue.normalBatch(queue.items), label: "Approve \(OrbApprovalQueue.normalBatch(queue.items).count)", critical: false)
                                .accessibilityIdentifier("approvals.approve-normal")
                        }
                        ForEach(critical, id: \.selfID) { row($0) }
                        if queue.items.count > 1 {
                            approveButton(OrbApprovalQueue.allBatch(queue.items), label: OrbApprovalQueue.approveAllLabel(queue.items), critical: !critical.isEmpty)
                                .accessibilityIdentifier("approvals.approve-all")
                        }
                    }
                }
                Section {
                    Button("Secret requests: scope and lifetime") { secretSheet = true }
                    Button("Privileged access: grants and activity") { privilegeSheet = true }
                    Button("Mission access: grants and activity") { accessSheet = true }
                } footer: {
                    Text("Allow here uses each request's default scope and lifetime.")
                }
            }
            .scrollContentBackground(.hidden).background(OrbStyle.background)
            .navigationTitle("Approvals").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .refreshable { await queue.refresh() }
            .task { await queue.refresh() }
            .sheet(isPresented: $secretSheet) { OrbSecretRequestsSheet() }
            .sheet(isPresented: $privilegeSheet) { OrbPrivilegeAccessSheet() }
            .sheet(isPresented: $accessSheet) { OrbMissionAccessSheet() }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    /// One signed batch for exactly these items. Red when it includes
    /// critical requests; the device prompt names them first.
    private func approveButton(_ items: [OrbJSON], label: String, critical: Bool) -> some View {
        HStack {
            Spacer()
            Button {
                run { try await queue.approve(items) }
            } label: {
                Label(label, systemImage: OrbBiometric.name == "Touch ID" ? "touchid" : "faceid")
                    .foregroundStyle(critical ? Color.white : Color.black)
            }
            .buttonStyle(.borderedProminent).tint(critical ? OrbStyle.error : OrbStyle.success).controlSize(.small)
            .disabled(acting || items.isEmpty)
        }
    }

    private func row(_ i: OrbJSON) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(OrbApprovalQueue.title(i)).font(.subheadline.weight(.medium))
                .foregroundStyle(OrbApprovalQueue.isCritical(i) ? OrbStyle.error : Color.primary)
            Text("asked by \(OrbApprovalQueue.requester(i)) · \(OrbStyle.relativeTime(i["created_at"].text))").font(.caption).foregroundStyle(.secondary)
            if !i["reason"].text.isEmpty { Text("“\(i["reason"].text)”").font(.caption).italic() }
            let detail = OrbApprovalQueue.detail(i, projectName: secrets.projectName)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button {
                    run { try await queue.approve([i]) }
                } label: {
                    Label("Allow", systemImage: OrbBiometric.name == "Touch ID" ? "touchid" : "faceid").foregroundStyle(.black)
                }
                .buttonStyle(.borderedProminent).tint(OrbStyle.success)
                .accessibilityIdentifier("approvals.approve.\(i["kind"].text).\(i["id"].text)")
                Spacer()
                Button("Deny", role: .destructive) { run { try await queue.deny(i) } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("approvals.deny.\(i["kind"].text).\(i["id"].text)")
            }
            .controlSize(.small)
            .disabled(acting)
        }
        .padding(.vertical, 4)
    }

    private func run(_ job: @escaping () async throws -> Void) {
        Task {
            acting = true
            defer { acting = false }
            do {
                try await job()
                error = ""
                OrbHaptics.success()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
