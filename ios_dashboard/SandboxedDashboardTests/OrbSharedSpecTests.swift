import XCTest
@testable import sandboxed_sh

/// Reads shared/orb-spec (also consumed by the Android tests).
enum OrbSpec {
    static func url(_ relative: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SandboxedDashboardTests
            .deletingLastPathComponent()   // ios_dashboard
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("shared/orb-spec")
            .appendingPathComponent(relative)
    }

    static func json(_ relative: String) throws -> [String: Any] {
        let data = try Data(contentsOf: url(relative))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

final class MissionStateTests: XCTestCase {
    func testSwiftTableMatchesSharedSpec() throws {
        let spec = try OrbSpec.json("mission-states.json")
        let states = try XCTUnwrap(spec["states"] as? [String: [String: Any]])
        XCTAssertEqual(Set(states.keys), Set(MissionState.allCases.map(\.rawValue)), "every spec state needs a MissionState case and vice versa")
        for (raw, entry) in states {
            let state = try XCTUnwrap(MissionState(rawValue: raw))
            let flags = try XCTUnwrap(entry["flags"] as? [String: Bool], raw)
            XCTAssertEqual(state.label, entry["label"] as? String, "\(raw) label")
            XCTAssertEqual(state.category.rawValue, entry["category"] as? String, "\(raw) category")
            XCTAssertEqual(state.sortRank, entry["sortRank"] as? Int, "\(raw) sortRank")
            XCTAssertEqual(state.isActive, flags["live"], "\(raw) live")
            XCTAssertEqual(state.isTerminal, flags["terminal"], "\(raw) terminal")
            XCTAssertEqual(state.needsAttention, flags["needsAttention"], "\(raw) needsAttention")
            XCTAssertEqual(state.awaitsReview, flags["unreadResponse"], "\(raw) unreadResponse")
            XCTAssertEqual(state.canRetry, flags["canRetry"], "\(raw) canRetry")
        }
        let categories = try XCTUnwrap(spec["categories"] as? [String])
        XCTAssertTrue(MissionState.allCases.allSatisfy { categories.contains($0.category.rawValue) })
    }

    func testUnknownStatesFollowSpecFallback() throws {
        let unknown = try XCTUnwrap(try OrbSpec.json("mission-states.json")["unknown"] as? [String: Any])
        XCTAssertNil(MissionState(rawValue: "brand_new_state"))
        XCTAssertEqual(MissionState.label("brand_new_state"), "brand new state")
        XCTAssertEqual(MissionState.sortRank("brand_new_state"), unknown["sortRank"] as? Int)
        XCTAssertEqual(OrbStyle.statusLabel("deleted"), "deleted")
        XCTAssertFalse(OrbRow(.object(["id": .string("x"), "status": .string("brand_new_state")])).active)
    }

    func testInboxSectionsKeepIOSBehaviour() {
        let expected: [MissionState: MissionState.InboxSection] = [
            .running: .working, .queued: .working, .waitingBackground: .working,
            .awaitingUser: .needsYou, .blocked: .needsYou, .failed: .needsYou, .notFeasible: .needsYou,
            .completed: .ready, .succeeded: .ready, .paused: .ready, .interrupted: .ready,
            .cancelled: .hidden, .acknowledged: .hidden, .archived: .hidden,
        ]
        for (state, section) in expected { XCTAssertEqual(state.inboxSection, section, state.rawValue) }
        XCTAssertTrue(MissionState.blocked.isProblem)
        XCTAssertFalse(MissionState.awaitingUser.isProblem, "waiting on the user is not a failure")
        XCTAssertTrue(MissionState.interrupted.canReopen)
        XCTAssertTrue(MissionState.acknowledged.canReopen)
        XCTAssertFalse(MissionState.running.canReopen)
        XCTAssertEqual(MissionState.completed.notificationLabel, "Done")
        XCTAssertEqual(MissionState.notFeasible.notificationLabel, "Failed")
        XCTAssertNil(MissionState.paused.notificationLabel)
    }

    func testUrgencyOrderingUsesSortRank() {
        let order: [MissionState] = [.awaitingUser, .blocked, .failed, .running, .queued, .paused, .interrupted, .completed, .archived]
        XCTAssertEqual(order.map(\.sortRank), order.map(\.sortRank).sorted())
        XCTAssertEqual(Set(order.map(\.sortRank)).count, order.count)
    }
}

final class RelativeTimeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_792_411_230)

    private func label(secondsAgo: Int) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return OrbStyle.relativeTime(formatter.string(from: now.addingTimeInterval(-Double(secondsAgo))), now: now)
    }

    func testSharedFixture() throws {
        let cases = try XCTUnwrap(try OrbSpec.json("fixtures/relative-time.json")["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let seconds = try XCTUnwrap(item["secondsAgo"] as? Int)
            XCTAssertEqual(label(secondsAgo: seconds), item["expected"] as? String, "\(seconds) s")
        }
    }

    func testFortyFiveToFiftyNineSecondsNeverShowZeroMinutes() {
        for seconds in 45...59 { XCTAssertEqual(label(secondsAgo: seconds), "1m", "\(seconds) s") }
        XCTAssertEqual(label(secondsAgo: 44), "now")
    }

    func testEdgesAndBadInput() {
        XCTAssertEqual(label(secondsAgo: -3600), "now", "future timestamps count as now")
        XCTAssertEqual(OrbStyle.relativeTime("", now: now), "")
        XCTAssertEqual(OrbStyle.relativeTime("not a date", now: now), "")
        XCTAssertEqual(OrbStyle.relativeTime("2026-10-19T11:59:30Z", now: now), "1m", "timestamps without fractional seconds parse")
    }
}

@MainActor
final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// Which device runs a client-placed mission, like desktop and Android, via
/// shared/orb-spec/fixtures/client-placement-device.json.
final class ClientPlacementDeviceTests: XCTestCase {
    func testMatchesSharedFixture() throws {
        let spec = try OrbSpec.json("fixtures/client-placement-device.json")
        let cases = try XCTUnwrap(spec["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        let thisLabel = try XCTUnwrap(spec["this_device_label"] as? String)
        XCTAssertEqual(OrbRow.anotherDeviceLabel, spec["another_device_label"] as? String)
        for c in cases {
            let name = try XCTUnwrap(c["name"] as? String)
            let mission = try JSONDecoder().decode(OrbJSON.self, from: JSONSerialization.data(withJSONObject: try XCTUnwrap(c["mission"])))
            let myId = c["this_device_id"] as? String
            let bound = try XCTUnwrap(c["has_local_binding"] as? Bool)
            let device = OrbRow.clientPlacementDevice(mission)
            XCTAssertEqual(device?.id, c["device_id"] as? String, name)
            XCTAssertEqual(device?.label, c["device_label"] as? String, name)
            XCTAssertEqual(OrbRow.isOnThisDevice(mission, thisDeviceId: myId, hasLocalBinding: bound), c["on_this_device"] as? Bool, name)
            XCTAssertEqual(OrbRow.clientMachineLabel(mission, thisDeviceId: myId, hasLocalBinding: bound, thisDeviceLabel: thisLabel), c["machine_label"] as? String, name)
        }
    }
}

@MainActor
final class OrbReadCacheEventsTests: XCTestCase {
    private var savedFetcher: (@MainActor (String, Int) async throws -> [StoredEvent])!
    private var savedBaseURL = ""
    private var calls: [String] = []

    override func setUp() async throws {
        savedFetcher = OrbReadCache.eventsFetcher
        savedBaseURL = UserDefaults.standard.string(forKey: "api_base_url") ?? ""
        calls = []
        OrbReadCache.eventsFetcher = { [unowned self] id, _ in
            self.calls.append(OrbCore.shared.endpoint + "|" + id)
            try await Task.sleep(for: .milliseconds(20))
            return [StoredEvent(id: Int64(self.calls.count), missionId: id, sequence: Int64(self.calls.count), eventType: "assistant_message",
                                timestamp: "t", eventId: nil, toolCallId: nil, toolName: nil, content: OrbCore.shared.endpoint, metadata: [:])]
        }
    }

    override func tearDown() async throws {
        OrbReadCache.eventsFetcher = savedFetcher
        OrbCore.shared.baseURL = savedBaseURL
    }

    func testConcurrentCallersShareOneRequestAndTTLIsHonoured() async throws {
        OrbCore.shared.baseURL = "http://127.0.0.1:1"
        let id = "ttl-" + UUID().uuidString
        let clock = TestClock(Date(timeIntervalSince1970: 1_000))
        async let first = OrbReadCache.events(id, now: { clock.now })
        async let second = OrbReadCache.events(id, now: { clock.now })
        let results = try await [first, second]
        XCTAssertEqual(calls.count, 1, "in-flight fetch is shared")
        XCTAssertEqual(results[0].map(\.sequence), results[1].map(\.sequence))

        clock.now = clock.now.addingTimeInterval(29)
        _ = try await OrbReadCache.events(id, ttl: 30, now: { clock.now })
        XCTAssertEqual(calls.count, 1, "fresh within TTL")

        clock.now = clock.now.addingTimeInterval(2)
        _ = try await OrbReadCache.events(id, ttl: 30, now: { clock.now })
        XCTAssertEqual(calls.count, 2, "expired after TTL")

        _ = try await OrbReadCache.events(id, ttl: 30, force: true, now: { clock.now })
        XCTAssertEqual(calls.count, 3, "force bypasses TTL")
        XCTAssertEqual(OrbReadCache.readEvents(id).count, 1, "result also lands in the events cache")
    }

    func testEventsAreScopedPerAccount() async throws {
        let id = "scope-" + UUID().uuidString
        let now = Date(timeIntervalSince1970: 2_000)
        OrbCore.shared.baseURL = "http://127.0.0.1:1"
        let a = try await OrbReadCache.events(id, now: { now })
        OrbCore.shared.baseURL = "http://127.0.0.1:2"
        let b = try await OrbReadCache.events(id, now: { now })
        XCTAssertEqual(calls.count, 2, "another account never reads the first account's events")
        XCTAssertEqual(a.first?.content, "http://127.0.0.1:1")
        XCTAssertEqual(b.first?.content, "http://127.0.0.1:2")
        OrbCore.shared.baseURL = "http://127.0.0.1:1"
        let again = try await OrbReadCache.events(id, now: { now })
        XCTAssertEqual(calls.count, 2, "switching back reuses that account's fresh cache")
        XCTAssertEqual(again.first?.content, "http://127.0.0.1:1")
    }
}

final class FleetLiveActivityTextTests: XCTestCase {
    typealias State = OrbFleetActivityAttributes.ContentState

    func testSummaryListsOnlyNonZeroCountsInOrder() {
        let state = State(done: 9, running: 2, waiting: 1, failed: 3, updatedAt: .now)
        XCTAssertEqual(state.summaryText, "2 en cours · 1 t’attend · 3 en échec · 9 terminées")
        XCTAssertEqual(state.summaryParts.map(\.part), [.running, .waiting, .failed, .done])
        XCTAssertEqual(State(done: 0, running: 1, waiting: 0, failed: 0, updatedAt: .now).summaryText, "1 en cours")
    }

    func testPluralsAndHeadline() {
        let busy = State(done: 1, running: 0, waiting: 2, failed: 0, updatedAt: .now)
        XCTAssertEqual(busy.summaryText, "2 t’attendent · 1 terminée")
        XCTAssertEqual(busy.headline, "Flotte Orb")
        XCTAssertEqual(busy.idleText, "Rien ne t’attend · les agents travaillent.")
        let done = State(done: 4, running: 0, waiting: 0, failed: 0, updatedAt: .now)
        XCTAssertTrue(done.allDone)
        XCTAssertEqual(done.headline, "Tout est terminé")
        XCTAssertEqual(done.idleText, "Rien ne t’attend.")
        XCTAssertEqual(State(done: 0, running: 0, waiting: 0, failed: 0, updatedAt: .now).summaryText, "")
    }

    func testNextDetail() {
        var state = State(done: 0, running: 0, waiting: 1, failed: 0, nextTitle: "Verity", nextProject: "Verity", nextReason: "Approuver", updatedAt: .now)
        XCTAssertEqual(state.nextDetail, "Verity · Approuver")
        state.nextProject = ""
        XCTAssertEqual(state.nextDetail, "Approuver")
        state.nextTitle = nil
        XCTAssertNil(state.nextDetail)
    }
}

final class PollerTests: XCTestCase {
    func testBackoffDoublesAndCaps() {
        XCTAssertEqual(Poller.delay(base: .seconds(10), failures: 0, maxBackoff: .seconds(120)), .seconds(10))
        XCTAssertEqual(Poller.delay(base: .seconds(10), failures: 1, maxBackoff: .seconds(120)), .seconds(20))
        XCTAssertEqual(Poller.delay(base: .seconds(10), failures: 3, maxBackoff: .seconds(120)), .seconds(80))
        XCTAssertEqual(Poller.delay(base: .seconds(10), failures: 9, maxBackoff: .seconds(120)), .seconds(120))
        XCTAssertEqual(Poller.delay(base: .seconds(300), failures: 2, maxBackoff: .seconds(120)), .seconds(300), "never faster than the base interval")
    }
}

@MainActor
final class ErrorRingTests: XCTestCase {
    func testKeepsLastFiftyAndRedactsQueries() {
        let ring = ErrorRing()
        for i in 0..<60 { ring.record(category: .network, path: "GET /p\(i)", status: 500, message: "boom") }
        XCTAssertEqual(ring.entries.count, ErrorRing.capacity)
        XCTAssertEqual(ring.entries.first?.path, "GET /p10")
        XCTAssertEqual(ErrorRing.redact("GET /api/x?token=secret"), "GET /api/x")
        XCTAssertEqual(ErrorRing.status(of: OrbHTTPError(status: 503, detail: "")), 503)
        XCTAssertEqual(ErrorRing.status(of: OrbHTTPError.unauthorized), 401)
    }
}

/// shared/orb-spec/fixtures/persistable-missions.json: client-made rows never reach disk
/// (docs/specs/client-persistence.md), same cases as desktop and Android.
final class OrbPersistableTests: XCTestCase {
    private func fixture() throws -> [String: Any] { try OrbSpec.json("fixtures/persistable-missions.json") }

    private func rows(_ raw: Any?) throws -> [OrbJSON] {
        let data = try JSONSerialization.data(withJSONObject: raw ?? [])
        return try JSONDecoder().decode([OrbJSON].self, from: data)
    }

    func testOptimisticPrefixMatchesSharedSpec() throws {
        XCTAssertEqual(OrbPersistable.optimisticMissionPrefix, try fixture()["optimistic_prefix"] as? String)
    }

    func testPersistableMissionRowsMatchesSharedSpec() throws {
        let cases = try XCTUnwrap(try fixture()["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = item["name"] as? String ?? "?"
            let kept = OrbPersistable.persistableMissionRows(try rows(item["rows"])).map { $0["id"].text }
            XCTAssertEqual(kept, item["persisted"] as? [String], name)
        }
    }

    /// The disk choke point filters both shapes a mission list is saved in.
    func testDiskPayloadDropsClientRows() throws {
        let list = try rows([["id": "pending:launch-1", "status": "pending"], ["id": "m-1", "status": "active"]])
        let filtered = OrbPersistable.persistablePayload(OrbJSON.array(list))
        XCTAssertEqual(filtered.items.map { $0["id"].text }, ["m-1"])
        let answer = OrbJSON.object(["missions": .array(list), "next_cursor": .string("c")])
        let filteredAnswer = OrbPersistable.persistablePayload(answer)
        XCTAssertEqual(filteredAnswer["missions"].items.map { $0["id"].text }, ["m-1"])
        XCTAssertEqual(filteredAnswer["next_cursor"].text, "c")
        // Values that are not mission lists pass through untouched.
        XCTAssertEqual(OrbPersistable.persistablePayload("draft text"), "draft text")
        XCTAssertEqual(OrbPersistable.persistablePayload(OrbJSON.string("x")), .string("x"))
    }
}

/// shared/orb-spec/fixtures/version-skew.json: when the app shows the version-skew notice
/// (docs/specs/version-skew.md), same cases as desktop and Android.
final class OrbBuildSkewTests: XCTestCase {
    private func stamp(_ raw: Any?) -> OrbBuildStamp {
        let dict = raw as? [String: Any] ?? [:]
        return OrbBuildStamp(sha: dict["sha"] as? String, time: (dict["time"] as? NSNumber)?.intValue, commits: (dict["commits"] as? NSNumber)?.intValue)
    }

    func testThresholdsMatchSharedSpec() throws {
        let spec = try OrbSpec.json("fixtures/version-skew.json")
        XCTAssertEqual(OrbBuildSkew.commitsThreshold, spec["commits_threshold"] as? Int)
        XCTAssertEqual(OrbBuildSkew.ageThresholdSeconds, spec["age_threshold_seconds"] as? Int)
    }

    func testBuildSkewMatchesSharedSpec() throws {
        let cases = try XCTUnwrap(try OrbSpec.json("fixtures/version-skew.json")["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for item in cases {
            let name = item["name"] as? String ?? "?"
            let skew = OrbBuildSkew.buildSkew(client: stamp(item["client"]), core: stamp(item["core"]))
            guard let expected = item["skew"] as? [String: Any] else {
                XCTAssertNil(skew, name)
                continue
            }
            let got = try XCTUnwrap(skew, name)
            XCTAssertEqual(got.reason.rawValue, expected["reason"] as? String, name)
            XCTAssertEqual(got.commitsBehind, (expected["commits_behind"] as? NSNumber)?.intValue, name)
            XCTAssertEqual(got.hoursBehind, (expected["hours_behind"] as? NSNumber)?.intValue, name)
            XCTAssertEqual(OrbBuildSkew.buildSkewMessage(got), item["message"] as? String, name)
        }
    }

    func testStampNumbersFromPlistAndHealth() {
        XCTAssertEqual(OrbBuildSkew.stampNumber("1764500000"), 1764500000)
        XCTAssertEqual(OrbBuildSkew.stampNumber(2359), 2359)
        XCTAssertEqual(OrbBuildSkew.stampNumber(2359.0), 2359)
        for unknown: Any? in ["", " ", "0", "abc", nil, -3, 1.5] { XCTAssertNil(OrbBuildSkew.stampNumber(unknown)) }
    }
}
