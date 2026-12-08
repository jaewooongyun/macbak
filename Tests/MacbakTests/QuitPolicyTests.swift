import AppKit
import Testing
@testable import Macbak

/// Only a quit with no Apple event (the app menu's, ⌘Q) or the Dock's stays in the menu bar; every other source quits.
@Test func quitSourcesAreTheMeasuredOnes() {
    #expect(QuitPolicy.source(of: nil) == .noEvent)
    #expect(QuitPolicy.source(quit: true, reason: false, sender: "com.apple.dock") == .dock)
    // Logout's quit carries a reason, whoever sends it.
    #expect(QuitPolicy.source(quit: true, reason: true, sender: "com.apple.dock") == .other)
    // A script (measured: no bundle), Sparkle's installer helper and anything else. The helper quits the app with
    // `NSRunningApplication.terminate`; measured 2026-12-08, that quit from another process ends a dev copy that ⌘Q leaves running.
    #expect(QuitPolicy.source(quit: true, reason: false, sender: nil) == .other)
    let sparkle = QuitPolicy.source(quit: true, reason: false, sender: "org.sparkle-project.Sparkle.Updater")
    #expect(sparkle == .other)
    #expect(!QuitPolicy.intercepts(confirmed: false, menuBarShown: true, source: sparkle))
    #expect(QuitPolicy.source(quit: false, reason: false, sender: "com.apple.dock") == .other)

    let quit = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                                      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                      transactionID: AETransactionID(kAnyTransactionID))
    #expect(QuitPolicy.source(of: quit) == .other)
    let open = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication),
                                      targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                      transactionID: AETransactionID(kAnyTransactionID))
    #expect(QuitPolicy.source(of: open) == .other)
}

@Test func onlyAnUnconfirmedDockOrMenuQuitWithTheItemShownStays() {
    for confirmed in [false, true] {
        for shown in [false, true] {
            for source in [QuitPolicy.Source.noEvent, .dock, .other] {
                let stays = !confirmed && shown && source != .other
                #expect(QuitPolicy.intercepts(confirmed: confirmed, menuBarShown: shown, source: source) == stays,
                        "confirmed \(confirmed), shown \(shown), \(source)")
            }
        }
    }
}

@Test func dockIconShowsWithAWindowOrWithoutTheMenuBarItem() {
    #expect(QuitPolicy.showsInDock(menuBarShown: true, hasWindow: true))
    #expect(!QuitPolicy.showsInDock(menuBarShown: true, hasWindow: false))
    #expect(QuitPolicy.showsInDock(menuBarShown: false, hasWindow: false))
    #expect(QuitPolicy.showsInDock(menuBarShown: false, hasWindow: true))
}
