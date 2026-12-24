import SwiftUI
import Testing
@testable import Comilla

@MainActor
@Suite(.serialized) struct MenuBarTests {
    private func menu(_ state: Dictation) -> NSMenu {
        _ = NSApplication.shared
        let menu = NSHostingMenu(rootView: ComillaOptions(state: state, inMenuBar: true))
        menu.update()
        return menu
    }

    @Test func firstLaunchCanReopenTheInstallerWithoutStartingTheCamera() throws {
        let state = Dictation(languages: [])
        var opened = false
        state.openWindow = { opened = true }
        let menu = menu(state)
        #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) ==
                ["Open Comilla", "About Comilla", "Quit Comilla"])
        let item = try #require(menu.item(withTitle: "Open Comilla"))
        menu.performActionForItem(at: menu.index(of: item))
        #expect(opened && state.phase == .idle)
    }

    @Test func menuUsesTheSamePermissionStepsAsTheWindow() {
        let state = Dictation(languages: [.english])
        state.updateAccess(camera: .denied, typing: false)
        #expect(menu(state).items.first?.title == "Set up camera")
        state.updateAccess(camera: .authorized, typing: false)
        #expect(menu(state).items.first?.title == "Enable direct typing")
        state.updateAccess(camera: .authorized, typing: true)
        #expect(menu(state).items.first?.title == "Start dictation")
        state.setup = .practice
        #expect(menu(state).items.first?.title == "Open Comilla")
    }

    @Test(arguments: [Dictation.Sheet.phrases, .vocabulary, .settings])
    func menuAndShortcutsRespectAnOpenEditor(sheet: Dictation.Sheet) throws {
        let state = Dictation(languages: [.english])
        state.updateAccess(camera: .authorized, typing: true)
        let menu = menu(state)
        let title = sheet == .phrases ? "Saved phrases…" : sheet == .vocabulary ? "Vocabulary…" : "Settings…"
        let item = try #require(menu.item(withTitle: title))
        menu.performActionForItem(at: menu.index(of: item))
        #expect(state.sheet == sheet)
        #expect(!state.canConfigure)
        state.toggle()
        #expect(state.phase == .idle)
        state.cancel()
    }

    @Test func waitingForAFieldDoesNotOpenTheDashboard() {
        let state = Dictation(languages: [.english])
        state.updateAccess(camera: .authorized, typing: true)
        var waiting = false
        state.chooseField = { waiting = true }
        state.openWindow = { Issue.record("Unexpected activation") }
        state.primaryAction().perform()
        #expect(state.phase == .waiting && waiting)
        state.toggle()
        #expect(state.primaryAction(fromMenuBar: true).title == "Cancel")
        state.primaryAction(fromMenuBar: true).perform()
        #expect(state.phase == .idle)
    }
}
