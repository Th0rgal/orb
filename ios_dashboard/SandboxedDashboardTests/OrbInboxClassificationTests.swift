import XCTest
@testable import sandboxed_sh

/// Mirrors orb/tests/inboxClassification.test.ts against the same shared fixture.
@MainActor
final class OrbInboxClassificationTests: XCTestCase {
    private func categoryName(_ c: OrbInboxCategory) -> String {
        switch c {
        case .needsYou: return "needs_you"
        case .ready: return "ready"
        case .working: return "working"
        case .hidden: return "hidden"
        }
    }

    func testClassificationMatchesSharedSpec() throws {
        let spec = try OrbSpec.json("fixtures/inbox-classification.json")
        for c in try XCTUnwrap(spec["classification"] as? [[String: Any]]) {
            let name = c["name"] as? String ?? "?"
            let row = OrbRow(.object(["id": .string("m"), "status": .string(try XCTUnwrap(c["status"] as? String))]))
            let interaction: OrbInboxInteraction? = (c["interaction"] as? Bool) == true
                ? OrbInboxInteraction(callID: "c", toolName: "AskUserQuestion", kind: "question", prompt: "Pick one", commandPreview: nil, options: [])
                : nil
            let got = OrbInboxModel.classify(row: row, interaction: interaction, summary: try XCTUnwrap(c["summary"] as? String))
            XCTAssertEqual(categoryName(got), c["expected"] as? String, name)
        }
    }

    func testArchiveReadMatchesSharedSpec() throws {
        let spec = try OrbSpec.json("fixtures/inbox-classification.json")
        for c in try XCTUnwrap(spec["archiveRead"] as? [[String: Any]]) {
            let name = c["name"] as? String ?? "?"
            var items: [OrbInboxItem] = []
            for raw in try XCTUnwrap(c["items"] as? [[String: Any]]) {
                let id = try XCTUnwrap(raw["id"] as? String)
                let category = try XCTUnwrap(raw["category"] as? String)
                let status = category == "ready" ? "completed" : category == "working" ? "running" : "failed"
                let row = OrbRow(.object(["id": .string(id), "status": .string(status)]))
                var item = try XCTUnwrap(OrbInboxModel.buildItem(row: row, projectsBySlug: [:]))
                item.unread = (raw["unread"] as? Bool) == true
                items.append(item)
            }
            let ids = OrbInboxModel.archiveReadCandidateIDs(items)
            XCTAssertEqual(ids, c["expected"] as? [String], name)
        }
    }

    func testSparkFlashPresetIsSelectableAndDefaultStaysSmart() {
        XCTAssertTrue(OrbInboxSettings.modelPresets.map(\.id).contains("spark/qwen3.8-flash-next"))
        XCTAssertEqual(OrbInboxSettings.defaultModel, "builtin/smart")
    }
}
