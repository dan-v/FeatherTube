import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The menus and ⌘K draw from `AppCommand`; these hold it, and the `?` sheet, together.
@MainActor @Suite struct AppCommandTests {
    /// Every key cap the sheet has, wherever in it.
    private let caps = Set(ShortcutCatalog.groups.flatMap(\.entries).flatMap { KeyCaps.parts($0.keys) }.filter(\.isKey).map(\.text))

    @Test func theSheetHasEveryCommandsKeys() {
        for command in AppCommand.allCases {
            for keys in [command.shortcut?.caps, command.surfaceKey].compactMap({ $0 }) { #expect(caps.contains(keys), "\(command.name): \(keys)") }
        }
    }

    @Test func noTwoCommandsShareAKey() {
        let menu = AppCommand.allCases.compactMap { $0.shortcut?.caps } + Route.goPages.map { "⌘\($0.key)" }
        let surface = AppCommand.allCases.compactMap(\.surfaceKey)
        #expect(Set(menu).count == menu.count && Set(surface).count == surface.count)
    }

    /// ⌘K shows what applies: with nothing playing, nothing about a video.
    @Test func withNothingPlayingNoPlayerCommandApplies() {
        let app = AppModel.quiet()
        let offered = Set(AppCommand.allCases.filter { $0.applies(app) })
        #expect(offered.isDisjoint(with: [.playPause, .closeVideo, .captions, .copyFrame, .fullScreen, .loop, .nextInQueue, .clearQueue, .previousChapter, .highlight]))
        #expect(offered.isSuperset(of: [.shortcuts, .sidebar, .upNext, .search, .openLink]))
    }

    /// Signed out the window is the sign-in: nothing that would act behind it.
    @Test func signedOutOnlyTheShortcutsApply() {
        let account = FakeAccount()
        #expect(AppCommand.subscriptions.applies(.quiet(account: account)))
        account.signedIn = false
        let app = AppModel.quiet(account: account)
        app.edits.enqueue([.sample(1)])
        #expect(AppCommand.allCases.filter { $0.applies(app) } == [.shortcuts])
        #expect(!DockMenu.entries(app).contains { if case .button(let title, _, _, _, _) = $0 { title == "Next Video" } else { false } })
        // The Keychain not answering isn't signed out.
        account.signedIn = nil
        #expect(AppCommand.search.applies(.quiet(account: account)))
    }

    @Test func aFlippedTitleSaysWhatItWouldDo() {
        let app = AppModel.quiet()
        #expect(AppCommand.dismissed.title(app) == "Show Dismissed Videos")
        AppCommand.dismissed.perform(app)
        #expect(app.showDismissed && AppCommand.dismissed.title(app) == "Hide Dismissed Videos")
        AppCommand.stopAfter.perform(app)
        #expect(AppCommand.stopAfter.isOn(app) == true)
    }

    /// The menus' keys work under ⌘K and the shortcuts, so what they open mustn't be behind them.
    @Test func goingSomewhereClosesWhatCoversIt() {
        let app = AppModel.quiet()
        for go in [{ app.navigator.selectPage(.history) }, app.goBack, app.goForward, app.focusSearch] {
            app.showingPalette = true; app.showingShortcuts = true
            go()
            #expect(!app.showingPalette && !app.showingShortcuts)
        }
    }

    /// Recently used commands are saved under these.
    @Test func savedNamesStay() {
        #expect(AppCommand.refresh.rawValue == "Refresh" && AppCommand.back.rawValue == "Back" && AppCommand.playPause.rawValue == "playPause" && AppCommand.upNext.rawValue == "upNext")
    }

    /// Up Next has the one name, wherever it's spoken of: the menus, ⌘K, the sheet, a card's menu and ⌘Z.
    @Test func upNextHasOneName() {
        let undo = UndoManager(), app = AppModel.quiet(undo: undo), video = FeedVideo.sample(1)
        var said = AppCommand.allCases.flatMap { [$0.name, $0.title(app)] } + ShortcutCatalog.groups.flatMap(\.entries).map(\.title)
        for _ in 0..<2 {
            for case let .button(title, _, _, _, _) in VideoActions.entries(for: video, app: app) { said.append(title) }
            app.triage(video, .queue)
            said.append(undo.undoActionName)
        }
        app.triage(video, .queue); app.edits.clearQueue()
        said.append(undo.undoActionName)
        #expect(!said.contains { $0.lowercased().contains("queue") }, "\(said)")
        #expect(Set(said).isSuperset(of: ["Add to Up Next", "Remove from Up Next", "Clear Up Next"]))
    }
}
