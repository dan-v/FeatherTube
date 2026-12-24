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
                    // As tall as the tallest step, so the name above stays where it is.
                    SignInSteps(leaves: false).frame(width: 372).frame(minHeight: 200, alignment: .top)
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
                        Button(copied ? "Copied" : "Copy Details") { copied = true; app.session.signIn.copyProgress() }.pageButtons().help(SignInText.copies)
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
    /// With the keys from the start, so the address can be typed at once.
    func makeNSView(context: Context) -> NSView {
        Task { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// The way in, and what went wrong with the way on (`SignInFlow`).
private struct SignInSteps: View {
    /// Whether it can be put away without signing in.
    let leaves: Bool
    @Environment(AppModel.self) private var app
    @State private var copied = false
    /// A message glyph's box: its own height and a little air, so the title sits a step under it rather than a gap away.
    private static let glyphHeight: CGFloat = 36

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
            HStack(spacing: Space.s8) {
                if leaves { Button("Not Now", action: flow.dismiss).pageButtons().keyboardShortcut(.cancelAction) }
                Button("Sign In with Google", action: flow.signInWithGoogle).primaryButton().keyboardShortcut(.defaultAction)
            }
            Text(SignInText.promise).tubeFont(.meta).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        case .checking:
            ProgressView().controlSize(.regular).frame(height: Self.glyphHeight)
            message("Signing in…", nil)
        case .failed(let failure):
            let text = SignInText.failure(failure)
            Image(systemName: "exclamationmark.triangle").font(Icon.message).foregroundStyle(.secondary).frame(height: Self.glyphHeight).accessibilityHidden(true)
            message(text.title, text.detail)
            HStack(spacing: Space.s8) {
                Button("Back", action: flow.back).pageButtons().keyboardShortcut(.cancelAction)
                Button("Try Again", action: flow.signInWithGoogle).primaryButton().keyboardShortcut(.defaultAction)
            }
            if let report = flow.report {
                Button(copied ? "Copied" : "Copy Details") { copied = true; report.copy() }
                    .buttonStyle(.link).font(TubeStyle.meta).keyboardShortcut("c").help(SignInText.copies + " (⌘C)")
                    .onAppear { copied = false }
            }
        }
    }

    private func message(_ title: String, _ detail: String?) -> some View {
        VStack(spacing: Space.s4) {
            Text(title).tubeHeading(.sectionTitle).multilineTextAlignment(.center)
            if let detail { Text(detail).tubeFont(.body).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// What's said at each step.
enum SignInText {
    static let promise = "You sign in on Google’s own page. \(AppFolders.name) doesn’t read or keep your password. It keeps YouTube’s sign-in, in your Mac’s Keychain."
    static let copies = "Copies how far it got as text, without your account, password or cookies"

    /// Over Google's page, when it has come to something that can't be done there.
    static func google(_ place: GooglePage.Place) -> String? {
        switch place {
        case .passkey: "Passkeys and security keys don’t work in this window. Choose “Try another way” below."
        case .elsewhere: "This window only opens Google and YouTube, so it stopped there. Accounts that sign in on a company’s or school’s own page don’t work here."
        case .refused: "Google didn’t accept signing in from inside this app. Nothing is wrong with your account."
        default: nil
        }
    }

    static func failure(_ failure: SignInFlow.Failure) -> (title: String, detail: String) {
        switch failure {
        case .offline: ("Couldn’t connect", "Check your connection, then try again.")
        case .signedOut: ("That didn’t sign you in to YouTube", "Google’s page finished without a YouTube session. Try again.")
        case .unanswered: ("YouTube didn’t answer as expected", "It couldn’t confirm your account. Try again in a few minutes.")
        case .notSaved(let reason): ("Couldn’t save your sign-in", reason)
        }
    }
}
