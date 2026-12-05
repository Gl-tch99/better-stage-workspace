import AppKit
import Carbon.HIToolbox
import Testing
@testable import BetterStage
import WorkspaceCore

@MainActor
@Suite("Deck keyboard registration", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["BETTERSTAGE_DECK_KEYBOARD_E2E"] == "1",
                "Run with the installed Better Stage app quit"))
struct DeckKeyboardTests {
    @Test(arguments: [false, true])
    func fanOwnsOnlyItsDownChordUntilItCloses(heldByKeys: Bool) throws {
        try #require(!NSWorkspace.shared.runningApplications.contains {
            $0.executableURL?.lastPathComponent == "BetterStage"
        }, "Quit the installed Better Stage app before probing global shortcuts")

        _ = NSApplication.shared
        let previousSettings = SettingsStore.demo
        let previousLanguage = L10n.language
        let coordinator = Coordinator(demo: true)
        defer {
            coordinator.cancelFan()
            coordinator.shutdown()
            SettingsStore.demo = previousSettings
            L10n.language = previousLanguage
        }
        let display = try #require(coordinator.state.mainDisplay)
        let deck = try #require(coordinator.state.workspaces(on: display).first { $0.layout == .stack })
        _ = coordinator.state.noteFocusedDisplay(display)
        _ = coordinator.state.switchTo(deck.id, now: .distantPast)
        try #require(coordinator.state.deck(of: deck.id).count == 3)
        coordinator.setUpStage()

        let bare: UInt32 = 0
        let modified = UInt32(controlKey | optionKey)
        for modifiers in [bare, modified] {
            try #require(probeDown(modifiers: modifiers) == noErr,
                         "Down Arrow with modifiers \(modifiers) is already registered")
        }
        if heldByKeys {
            coordinator.openFan(heldByKeys: true)
            coordinator.modifiersChanged(.controlOptionWithOtherModifiers)
        } else {
            coordinator.stage.menuBar.actions.fanDeck()
        }
        try #require(coordinator.stage.fan.isOpen)
        #expect(coordinator.stage.fanHeldByKeys == heldByKeys)
        let available = OSStatus(noErr)
        let occupied = OSStatus(eventHotKeyExistsErr)
        #expect(probeDown(modifiers: bare) == (heldByKeys ? available : occupied))
        #expect(probeDown(modifiers: modified) == (heldByKeys ? occupied : available))
        coordinator.cancelFan()
        #expect(probeDown(modifiers: bare) == noErr)
        #expect(probeDown(modifiers: modified) == noErr)
    }

    private func probeDown(modifiers: UInt32) -> OSStatus {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_DownArrow), modifiers, EventHotKeyID(signature: 0x42535052, id: 1),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
        if let ref { UnregisterEventHotKey(ref) }
        return status
    }
}
