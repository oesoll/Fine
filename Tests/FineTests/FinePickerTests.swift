import AppKit
import SwiftUI
import XCTest
@testable import Fine

final class FinePickerTests: XCTestCase {
    func testCatalogHidesRetiredProvidersAndSearchesAllConnectedModels() {
        let list = PickerCatalog([
            .defaultOption(for: .claude),
            QuickModelOption(id: "alibaba-free-test", displayName: "Qwen Free"),
            QuickModelOption(id: "claude-openrouter-demo", displayName: "OpenRouter"),
            QuickModelOption(id: "claude-nvidia-demo", displayName: "NVIDIA"),
            QuickModelOption(id: "alibaba-plan-qwen", displayName: "Qwen"),
            QuickModelOption(id: "claude-codex-fast", displayName: "Spark")
        ])
        XCTAssertEqual(list.providers, [.claude, .codex, .alibabaPlan])
        XCTAssertEqual(list.matches(provider: .claude, query: " ").map(\.id), [""])
        XCTAssertEqual(list.matches(provider: .claude, query: "ALIbaBa qwen").map(\.id), ["alibaba-plan-qwen"])
        XCTAssertEqual(list.matches(provider: .claude, query: "spark").map(\.id), ["claude-codex-fast"])
        XCTAssertTrue(list.matches(provider: .claude, query: "free").isEmpty)
    }

    func testRetiredPreferencesHaveNoEffectOnSavedSession() throws {
        let key = "picker-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let existing = QuickSessionConfiguration(harness: .claude, modelID: "alibaba-free-demo", effort: .low, proxyEnabled: true)
        let stored = try JSONEncoder().encode(existing)
        QuickComposerPreferences.save(existing, to: defaults)
        let fresh = QuickComposerPreferences.load(from: defaults)
        XCTAssertTrue(fresh.isDefaultModel)
        XCTAssertFalse(fresh.proxyEnabled)
        XCTAssertEqual(try JSONDecoder().decode(QuickSessionConfiguration.self, from: stored), existing)
    }

    @MainActor
    func testHomeDraftsSurviveNavigationAndSearchCannotReopenAfterReturning() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = AppState(storage: WindowStateStorage(stateFile: directory.appendingPathComponent("window.json")))
        let other = AppState(storage: WindowStateStorage(stateFile: directory.appendingPathComponent("other.json")))
        state.homeDrafts.message = "메모"
        state.homeDrafts.query = "지난 작업"
        let pending = state.homeDrafts.beginSearch()
        let session = state.addSession(startImmediately: false)
        XCTAssertTrue(state.selectedSession === session)
        state.showHome()
        XCTAssertEqual(state.homeDrafts.message, "메모")
        XCTAssertEqual(state.homeDrafts.query, "지난 작업")
        XCTAssertNil(state.homeDrafts.pendingSearch)
        XCTAssertNotEqual(pending, state.homeDrafts.beginSearch())
        XCTAssertTrue(other.homeDrafts.message.isEmpty && other.homeDrafts.query.isEmpty)
        XCTAssertFalse(String(decoding: try Data(contentsOf: directory.appendingPathComponent("window.json")), as: UTF8.self)
            .contains("메모"))
    }

    @MainActor
    func testWindowCatalogSurvivesHomeNavigationWithoutDuplicateDiscovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = AppState(storage: WindowStateStorage(stateFile: directory.appendingPathComponent("window.json")))
        let catalog = state.homeCatalog
        XCTAssertTrue(catalog.needsRefresh(for: .codex))
        catalog.refresh(harness: .codex)
        XCTAssertFalse(catalog.needsRefresh(for: .codex))
        for _ in 0..<100 where catalog.isLoading { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(catalog.isLoading)
        XCTAssertTrue(state.homeCatalog === catalog)
        XCTAssertFalse(catalog.needsRefresh(for: .codex))
        XCTAssertTrue(catalog.needsRefresh(for: .freehand))
        XCTAssertTrue(catalog.needsRefresh(for: .codex, now: .now + .seconds(181)))
    }

    @MainActor
    func testSidebarFallbackDoesNotInterceptEvents() {
        let rect = NSRect(x: 0, y: 0, width: 248, height: 520)
        let view = MirrorBlurView(frame: rect, systemMaterialOnly: true)
        view.configure(radius: 16, sharpEdge: 0.2, saturation: 1.1, brightness: 0.45, base: 0)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.usesSystemMaterial)
        XCTAssertTrue(view.subviews.first is NSVisualEffectView)
        XCTAssertNil(view.hitTest(NSPoint(x: 3, y: 3)))
        let custom = MirrorBlurView(frame: rect)
        custom.configure(radius: .infinity, sharpEdge: -9, saturation: .nan, brightness: 4, base: -1)
        custom.layoutSubtreeIfNeeded()
        XCTAssertNil(custom.hitTest(.zero))
    }

    @MainActor
    func testStaticModesDoNotNeedAPlayer() {
        for behind in [false, true] {
            for reduce in [false, true] {
                for lowPower in [false, true] {
                    XCTAssertEqual(QuickHomeBackdrop.needsPlayer(behindTerminal: behind, reduceMotion: reduce, lowPower: lowPower),
                                   !behind && !reduce && !lowPower)
                }
            }
        }
        for scene in ASCIIScene.allCases {
            XCTAssertNotNil(HomeScenePreviews.shared.image(scene), scene.rawValue)
        }
    }
}

extension FinePickerTests {
    @MainActor
    func testKeyboardBrowsingDoesNotCommitBeforeReturn() async throws {
        var choice = "first"
        var presented = true
        let root = QuickModelPickerView(
            models: [.defaultOption(for: .codex),
                     QuickModelOption(id: "first", displayName: "First", supportedEfforts: [], harness: .codex),
                     QuickModelOption(id: "second", displayName: "Second", supportedEfforts: [], harness: .codex)],
            selectedModelID: Binding(get: { choice }, set: { choice = $0 }),
            isPresented: Binding(get: { presented }, set: { presented = $0 })
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 268, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: root)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        func press(_ code: UInt16, _ text: String) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            XCTAssertTrue(event.window === window)
            window.sendEvent(event)
        }
        try press(125, "\u{f701}")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(choice, "first")
        XCTAssertTrue(presented)
        try press(36, "\r")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(choice, "second")
        XCTAssertFalse(presented)
    }
}
