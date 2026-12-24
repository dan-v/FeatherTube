import SwiftUI
import TubeCore

/// Signing in again, or as someone else: the steps as a small sheet, as large as Google's page needs while that shows.
struct SignInSheet: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let google = app.session.signIn.google { GooglePanel(page: google).frame(width: 480, height: 560) }
            else { SignInSteps(leaves: true).padding(Space.s24).frame(width: 420) }
        }.background(TubeStyle.canvas)
    }
}

/// The whole window while no one is signed in. There's nothing behind it to go on to.
struct SignInWindow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            if let google = app.session.signIn.google {
                GooglePanel(page: google)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(.separator) }
                    .frame(maxWidth: 520, maxHeight: 760).padding(Space.s24)
            } else {
                VStack(spacing: Space.s24) {
                    VStack(spacing: Space.s8) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
                        Text(AppFolders.name).tubeHeading(.display)
                        Text("Your YouTube subscriptions, Home and Watch Later in a Mac app.").tubeFont(.body).foregroundStyle(.secondary)
                    }
                    // As tall as a list of browsers, so the name above stays where it is from step to step.
                    SignInSteps(leaves: false).frame(width: 372).frame(minHeight: 380, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TubeStyle.canvas)
        // It starts by itself.
        .onChange(of: app.session.signIn.step, initial: true) { _, step in if step == .idle, app.library.signedOut { app.session.signIn.begin() } }
    }
}

/// Google's page under a bar with where it really is, and what to do when it can't go on here.
private struct GooglePanel: View {
    let page: GooglePage
    @Environment(AppModel.self) private var app
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s8) {
                Button("Back", action: app.session.signIn.back).pageButtons().keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Label(page.host, systemImage: "lock.fill").font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel("Secure page at \(page.host)")
                Spacer(minLength: 0)
                ProgressView().controlSize(.small).opacity(page.isLoading ? 1 : 0).accessibilityHidden(!page.isLoading)
            }.padding(Space.s12)
            Divider()
            if let note = SignInText.google(page.place) {
                VStack(spacing: Space.s8) {
                    Text(note).tubeFont(.body).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    if page.place == .refused {
                        HStack(spacing: Space.s8) {
                            Button(copied ? "Copied" : "Copy Details") { copied = true; app.session.signIn.reportOnGoogle()?.copy() }.pageButtons()
                                .help("Copies how far it got as text, without your account, password or cookies")
                            Button("Use a Browser Instead", action: app.session.signIn.useBrowser).primaryButton()
                        }
                    }
                }.padding(Space.s12).frame(maxWidth: .infinity)
                Divider()
            }
            WebPage(view: page.view)
        }.background(TubeStyle.canvas)
    }
}

private struct WebPage: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// The ways in, the browsers to pick from, reading the one picked, or what went wrong and the way on (`SignInFlow`).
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
        case .idle, .onGoogle:
            EmptyView()
        case .start:
            message(flow.expired ? "Sign in again" : "Sign in to YouTube", flow.expired ? "YouTube ended your last session. Your history and Up Next are still here." : nil)
            Button { flow.signInWithGoogle() } label: { Text("Sign In with Google").frame(minWidth: 200) }.primaryButton().keyboardShortcut(.defaultAction)
            Button("Use a Browser You’re Signed In To", action: flow.useBrowser).buttonStyle(.link).font(TubeStyle.meta)
            footnote(SignInText.promise)
            if leaves { Button("Not Now", action: flow.dismiss).pageButtons().keyboardShortcut(.cancelAction) }
        case .checking:
            working("Signing in…")
        case .looking:
            working("Looking for browsers…")
            back
        case .choose(let choices):
            message("Choose where you’re signed in", "Pick the browser and profile you use YouTube in.")
            list(choices)
            if !flow.blocked.isEmpty {
                VStack(spacing: Space.s4) {
                    footnote("macOS is keeping \(SignInText.names(flow.blocked, .and)) from \(AppFolders.name).")
                    Button("Allow in System Settings…", action: SignInBrowsers.openPrivacySettings).buttonStyle(.link).font(TubeStyle.meta)
                }
            } else if let note = SignInText.keychain(choices.map(\.profile.browser)) { footnote(note) }
            HStack(spacing: Space.s8) { back; Button("Continue", action: flow.pickChosen).primaryButton().keyboardShortcut(.defaultAction) }
        case .waiting(let profile):
            working("Sign in to YouTube in \(profile.label)", "It’s open there now. \(AppFolders.name) carries on by itself, within half a minute of you signing in.")
            back
        case .reading(let profile, let again):
            working(again ? "Trying another way to read \(profile.label)…" : "Signing in from \(profile.label)…",
                    again ? SignInText.keychainAgain(profile.browser) : SignInText.keychain([profile.browser]))
            back
        case .blocked(let browsers):
            glyph("lock")
            message("macOS is keeping \(SignInText.names(browsers, .and)) private", SignInText.unblock(browsers))
            HStack(spacing: Space.s8) {
                Button("Open System Settings", action: SignInBrowsers.openPrivacySettings).pageButtons()
                Button("Sign In with Google", action: flow.signInWithGoogle).primaryButton().keyboardShortcut(.defaultAction)
            }
            back
        case .noBrowser:
            glyph("globe")
            message("No browser to sign in from", "\(AppFolders.name) can use \(SignInText.names(BrowserKind.helperReads, .or)), once you’ve opened it.")
            HStack(spacing: Space.s8) { back; Button("Sign In with Google", action: flow.signInWithGoogle).primaryButton().keyboardShortcut(.defaultAction) }
        case .failed(let failure, let profile):
            let text = SignInText.failure(failure, profile)
            glyph("exclamationmark.triangle")
            message(text.title, text.detail)
            HStack(spacing: Space.s8) {
                if flow.others.isEmpty { back } else { Button("Choose Another", action: flow.chooseAnother).pageButtons() }
                Button("Try Again", action: flow.tryAgain).primaryButton().keyboardShortcut(.defaultAction)
            }
            if let report = flow.report {
                Button(copied ? "Copied" : "Copy Details") { copied = true; report.copy() }
                    .buttonStyle(.link).font(TubeStyle.meta).keyboardShortcut("c")
                    .help("Copies what went wrong as text, without your account, passwords or cookies (⌘C)")
                    .onAppear { copied = false }
            }
        }
    }

    private var back: some View { Button("Back", action: flow.back).pageButtons().keyboardShortcut(.cancelAction) }

    @ViewBuilder private func working(_ title: String, _ detail: String? = nil) -> some View {
        ProgressView().controlSize(.regular).frame(height: Self.glyphHeight)
        message(title, detail)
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

    /// One click signs in with a row; the arrows or Tab go from row to row, and Return takes the one they're on.
    @ViewBuilder private func list(_ choices: [SignInChoice]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(choices.enumerated()), id: \.element) { index, choice in row(choice, isChosen: index == flow.chosen) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(choices.count, rowsShown)) * Self.rowHeight)
            .onChange(of: flow.chosen) { _, chosen in if choices.indices.contains(chosen) { reader.scrollTo(choices[chosen]) } }
        }
        .focusable().focusEffectDisabled().focused($listFocused)
        .onAppear { listFocused = true }
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { flow.move(by: $0.key == .upArrow ? -1 : 1); return .handled }
        // Past the last row it goes on to the buttons. ⇧Tab arrives as a character of its own.
        .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { flow.move(by: $0.modifiers.contains(.shift) ? -1 : 1) ? .handled : .ignored }
    }

    private func row(_ choice: SignInChoice, isChosen: Bool) -> some View {
        let profile = choice.profile, state = choice.signedIn == false ? "Not signed in to YouTube" : nil
        return Button { flow.pick(choice) } label: {
            HStack(spacing: Space.s12) {
                ProfilePicture(profile: profile).frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(profile.label).font(TubeStyle.bodyEmphasis).lineLimit(1)
                    if let line = state ?? profile.address { Text(line).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer(minLength: Space.s8)
            }
            .padding(.horizontal, Space.s12).frame(height: Self.rowHeight)
        }
        .buttonStyle(RowHover(selected: isChosen))
        .id(choice)
        .accessibilityLabel([profile.browser.name, profile.name, profile.address, state].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(choice.signedIn == false ? "Opens YouTube there to sign in" : "Signs in with this account")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The account's own picture with the browser in its corner, or the browser alone.
private struct ProfilePicture: View {
    let profile: BrowserProfile

    var body: some View {
        if let picture = profile.picture.flatMap(NSImage.init(contentsOf:)) {
            Image(nsImage: picture).resizable().scaledToFill().clipShape(Circle())
                .overlay(alignment: .bottomTrailing) { browser.frame(width: 16, height: 16).offset(x: 4, y: 2) }
        } else { browser }
    }
    @ViewBuilder private var browser: some View {
        if let icon = SignInBrowsers.icon(profile.browser) { Image(nsImage: icon).resizable() }
        else { Image(systemName: "globe").font(Icon.play).foregroundStyle(.secondary) }
    }
}

/// What the sheet says at each step.
enum SignInText {
    static let promise = "You sign in on Google’s own page. \(AppFolders.name) doesn’t read or keep your password, only YouTube’s sign-in, in your Mac’s Keychain."

    /// Over Google's page, when it has come to something that can't be done there.
    static func google(_ place: GooglePage.Place) -> String? {
        switch place {
        case .passkey: "Passkeys and security keys don’t work in this window. Choose “Try another way” below."
        case .refused: "Google didn’t accept signing in from inside an app. Nothing is wrong with your account. You can use a browser you’re signed in to instead."
        default: nil
        }
    }

    static func names(_ browsers: [BrowserKind], _ list: ListFormatStyle<StringStyle, [String]>.ListType) -> String { browsers.map(\.name).formatted(.list(type: list)) }

    static func unblock(_ browsers: [BrowserKind]) -> String {
        "To use it, open Privacy & Security ▸ Files & Folders in System Settings, find \(AppFolders.name) and turn on \(names(browsers, .or)). Then come back. Or sign in with Google here, which needs none of that."
    }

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

    static func failure(_ failure: SignInFlow.Failure, _ profile: BrowserProfile?) -> (title: String, detail: String) {
        guard let profile else {
            return switch failure {
            case .offline: ("Couldn’t reach Google", "Check your connection, then try again.")
            case .notSaved(let reason): ("Couldn’t save your sign-in", reason)
            case .signedOut, .rejected: ("That didn’t sign you in to YouTube", "Google’s page finished without a YouTube session. Try again, or go back and use a browser.")
            case .unanswered, .refused, .unreadable: ("YouTube didn’t answer as expected", "You signed in, but YouTube couldn’t confirm the account. Try again in a few minutes.")
            }
        }
        return switch failure {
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
