import SwiftUI
import TubeCore

/// Signing in again, or as someone else: the steps as a small sheet.
struct SignInSheet: View {
    var body: some View { SignInSteps(leaves: true).padding(Space.s24).frame(width: 420).background(TubeStyle.canvas) }
}

/// The whole window while no one is signed in. There's nothing behind it to go on to.
struct SignInWindow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: Space.s24) {
            VStack(spacing: Space.s8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
                Text(AppFolders.name).tubeHeading(.display)
                Text("Your YouTube subscriptions, Home and Watch Later in a Mac app.").tubeFont(.body).foregroundStyle(.secondary)
            }
            // As tall as the usual list, so the name above stays where it is from step to step.
            SignInSteps(leaves: false).frame(width: 372).frame(minHeight: 380, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TubeStyle.canvas)
        // It starts by itself, and again after a Cancel.
        .onChange(of: app.session.signIn.step, initial: true) { _, step in if step == .idle, app.library.signedOut { app.session.signIn.begin() } }
    }
}

/// The browsers signed in to YouTube to pick from, reading the one picked, or what went wrong and the way on (`SignInFlow`).
private struct SignInSteps: View {
    /// Whether it can be put away without signing in.
    let leaves: Bool
    @Environment(AppModel.self) private var app
    @FocusState private var listFocused: Bool
    @State private var copied = false
    /// A message glyph's box: its own height and a little air, so the title sits a step under it rather than a gap away.
    private static let glyphHeight: CGFloat = 36
    /// More profiles than this scroll. The window's least height has room for fewer.
    private var rowsShown: Int { leaves ? 6 : 4 }
    private static let rowHeight: CGFloat = 48

    var body: some View {
        VStack(spacing: Space.s16) { step }
    }

    private var flow: SignInFlow { app.session.signIn }

    @ViewBuilder private var step: some View {
        switch flow.step {
        case .idle:
            EmptyView()
        case .looking:
            ProgressView().controlSize(.regular).frame(height: Self.glyphHeight)
            message("Looking for YouTube in your browsers…")
            buttons { EmptyView() }
        case .choose(let profiles):
            message(flow.expired ? "Sign in again" : "Sign in with your browser",
                    flow.expired ? "YouTube ended your last session. Choose where you’re signed in to carry on."
                                 : "These are signed in to YouTube on this Mac. Choose one to use its account here.")
            list(profiles)
            if let note = SignInText.keychain(profiles.map(\.browser)) { footnote(note) }
            buttons { Button("Sign In", action: flow.pickChosen).primaryButton().keyboardShortcut(.defaultAction) }
        case .reading(let profile, let again):
            ProgressView().controlSize(.regular).frame(height: Self.glyphHeight)
            message(again ? "Trying another way to read \(profile.label)…" : "Signing in from \(profile.label)…",
                    again ? SignInText.keychainAgain(profile.browser) : SignInText.keychain([profile.browser]))
            buttons { EmptyView() }
        case .noneFound(let browser):
            glyph("person.crop.circle.badge.questionmark")
            message(SignInText.noneFound, SignInText.whereToSignIn(browser))
            if flow.lookingAgain { InlineProgress(text: "Looking again…") }
            buttons {
                if browser != nil { Button("Open YouTube to Sign In", action: flow.openYouTube).primaryButton().keyboardShortcut(.defaultAction) }
            }
        case .failed(let failure, let profile):
            let text = SignInText.failure(failure, profile)
            glyph("exclamationmark.triangle")
            message(text.title, text.detail)
            buttons {
                if !flow.others.isEmpty { Button("Choose Another", action: flow.chooseAnother).pageButtons() }
                Button("Try Again") { flow.pick(profile) }.primaryButton().keyboardShortcut(.defaultAction)
            }
            if let report = flow.report {
                Button(copied ? "Copied" : "Copy Details") { copied = true; report.copy() }
                    .buttonStyle(.link).font(TubeStyle.meta).keyboardShortcut("c")
                    .help("Copies what went wrong as text, without your account, passwords or cookies (⌘C)")
                    .onAppear { copied = false }
            }
        }
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol).font(Icon.message).foregroundStyle(.secondary).frame(height: Self.glyphHeight).accessibilityHidden(true)
    }

    private func message(_ title: String, _ detail: String? = nil) -> some View {
        VStack(spacing: Space.s4) {
            Text(title).tubeHeading(.sectionTitle).multilineTextAlignment(.center)
            if let detail { Text(detail).tubeFont(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).tubeFont(.meta).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func buttons(@ViewBuilder _ more: () -> some View) -> some View {
        HStack(spacing: Space.s8) {
            if leaves || flow.isReading { Button(flow.isBusy ? "Cancel" : "Not Now", action: flow.dismiss).pageButtons().keyboardShortcut(.cancelAction) }
            more()
        }
    }

    /// One click signs in with a row; the arrows or Tab go from row to row, and Return takes the one they're on.
    @ViewBuilder private func list(_ profiles: [BrowserProfile]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(profiles.enumerated()), id: \.element) { index, profile in row(profile, isChosen: index == flow.chosen, isFirst: index == 0) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(profiles.count, rowsShown)) * Self.rowHeight)
            .onChange(of: flow.chosen) { _, chosen in if profiles.indices.contains(chosen) { reader.scrollTo(profiles[chosen]) } }
        }
        .focusable().focusEffectDisabled().focused($listFocused)
        .onAppear { listFocused = true }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { flow.move(by: $0.key == .upArrow ? -1 : 1); return .handled }
        // Past the last row it goes on to the buttons. ⇧Tab arrives as a character of its own.
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { flow.move(by: $0.modifiers.contains(.shift) ? -1 : 1) ? .handled : .ignored }
    }

    private func row(_ profile: BrowserProfile, isChosen: Bool, isFirst: Bool) -> some View {
        Button { flow.pick(profile) } label: {
            HStack(spacing: Space.s12) {
                Group {
                    if let icon = SignInBrowsers.icon(profile.browser) { Image(nsImage: icon).resizable() }
                    else { Image(systemName: "globe").font(Icon.play).foregroundStyle(.secondary) }
                }.frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(profile.label).font(TubeStyle.bodyEmphasis).lineLimit(1)
                    if let address = profile.address { Text(address).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: Space.s8)
            }
            .padding(.horizontal, Space.s12).frame(height: Self.rowHeight)
        }
        .buttonStyle(RowHover(selected: isChosen))
        .id(profile)
        .accessibilityLabel([profile.browser.name, profile.name, profile.address].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Signs in with this account")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// What the sheet says at each step.
enum SignInText {
    static let noneFound = "No browser here is signed in to YouTube"

    /// What macOS is about to ask, for the browsers whose cookies it guards; nil when it'll ask nothing. With plain Allow it asks
    /// again at each refresh of the session, a few minutes apart; `adHoc`, Always Allow is for this build alone.
    static func keychain(_ browsers: [BrowserKind], adHoc: Bool = SignInReport.signedAdHoc) -> String? {
        let names = BrowserKind.allCases.filter { $0.isChromium && browsers.contains($0) }.map(\.name)
        guard !names.isEmpty else { return nil }
        return "macOS will ask for your Mac’s password before \(AppFolders.name) can read the sign-in from \(names.formatted(.list(type: .or))). Click Always Allow, or it will keep asking."
            + (adHoc ? " It asks once more after each update of \(AppFolders.name)." : "")
    }
    /// The helper asks through macOS's own `security` tool, which is the name in the question.
    static func keychainAgain(_ browser: BrowserKind) -> String? {
        browser.isChromium ? "The first way didn’t work. macOS may ask for your password a second time, now for “security”, which is part of macOS. Click Always Allow again." : nil
    }

    static func whereToSignIn(_ browser: BrowserKind?) -> String {
        if let browser { return "Sign in to YouTube in \(browser.name), then come back. \(AppFolders.name) notices by itself, within half a minute." }
        return "\(AppFolders.name) uses the account a browser is signed in to. It works with \(BrowserKind.helperReads.map(\.name).formatted(.list(type: .or))). Install one and sign in to YouTube there, then come back."
    }

    static func failure(_ failure: SignInFlow.Failure, _ profile: BrowserProfile) -> (title: String, detail: String) {
        switch failure {
        case .refused: ("macOS didn’t share \(profile.browser.name)’s sign-in", "Nothing was changed. Try again, type your Mac’s password when macOS asks, and click Always Allow.")
        case .signedOut: ("\(profile.label) isn’t signed in to YouTube any more", "Sign in to YouTube there, then try again.")
        case .rejected: ("YouTube didn’t accept the sign-in from \(profile.label)", "Open YouTube there and check that you’re still signed in, then try again.")
        case .unanswered: ("YouTube didn’t answer as expected", "\(profile.label) was read, but YouTube couldn’t confirm the account. Try again in a few minutes.")
        case .offline: ("Couldn’t reach YouTube", "Check your connection, then try again.")
        case .unreadable: ("Couldn’t read the sign-in from \(profile.label)", "Quit \(profile.browser.name) and try again, or choose another browser that’s signed in to YouTube.")
        case .notSaved(let reason): ("Couldn’t save your sign-in", reason)
        }
    }
}
