import AppKit
import Observation
import TubeCore
import WebKit

/// Google's own sign-in page in a window of the app's: a private web view that forgets everything once it's closed. The app reads
/// nothing typed on it. It looks at the address, to know which step it's at, and at the end takes YouTube's cookies.
///
/// The page is told plainly what it's in: the web view's own user agent, not a browser's. Google may turn down a page inside an app,
/// and then that's said (`Place.refused`).
@MainActor @Observable
final class GooglePage: NSObject {
    /// Where on the way it is. The names go in Copy Details, so they're only ever these.
    enum Place: String {
        case opening, email, password, passkey, twoStep = "second step", refused = "refused by Google"
        /// It wanted to go to a site this window doesn't open, as a work or school account's own sign-in is.
        case elsewhere = "another site"
        case youTube = "back at YouTube", other = "another page"
    }
    enum End { case signedIn(Data), notSignedIn, failed(any Error) }

    private(set) var place = Place.opening
    private(set) var places: [Place] = [.opening]
    private(set) var host = "accounts.google.com"
    private(set) var isLoading = true
    @ObservationIgnored var ended: (@MainActor (End) -> Void)?
    @ObservationIgnored private(set) lazy var view = makeView()
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    private var isDone = false
    @ObservationIgnored private let loads: Bool

    /// `loads: false`, in tests: there's no page.
    init(loads: Bool = true) { self.loads = loads }

    /// Google's page for YouTube. It ends at a file of plain text, so the session is new and YouTube's own page never starts using it.
    static let address: URL = {
        var back = URLComponents(string: "https://www.youtube.com/signin")!
        back.queryItems = [.init(name: "action_handle_signin", value: "true"), .init(name: "app", value: "desktop"), .init(name: "next", value: "/robots.txt")]
        var page = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
        page.queryItems = [.init(name: "service", value: "youtube"), .init(name: "continue", value: back.string)]
        return page.url!
    }()

    /// accounts.google.com, or a country's, where Google signs people in to its local site too (accounts.google.de, .co.uk, .com.au).
    static func isGoogleSignIn(_ host: String) -> Bool { host.lowercased().wholeMatch(of: /accounts\.google\.(com|((co|com)\.)?[a-z]{2})/) != nil }

    /// Where the window goes: Google's and YouTube's own hosts, over HTTPS.
    static func opens(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.port == nil, let host = url.host?.lowercased() else { return false }
        return host.wholeMatch(of: /([a-z0-9-]+\.)*(google|youtube)\.com/) != nil || isGoogleSignIn(host)
    }

    static func place(of url: URL) -> Place {
        guard let host = url.host?.lowercased() else { return .other }
        if ["www.youtube.com", "m.youtube.com"].contains(host) { return .youTube }
        guard isGoogleSignIn(host) else { return .other }
        let steps = url.path.lowercased().split(separator: "/")
        if steps.contains(where: { $0.hasSuffix("rejected") }) { return .refused }
        if steps.contains("servicelogin") { return .opening }
        if steps.last == "identifier" { return .email }
        guard let challenge = steps.firstIndex(of: "challenge") else { return .other }
        return switch steps.dropFirst(challenge + 1).first { case "pwd": .password; case "pk", "sk", "webauthn": .passkey; default: .twoStep }
    }

    /// YouTube's cookies as the session file, or nil while they don't speak for anyone. Google's own never leave the web view.
    static func session(in cookies: [HTTPCookie]) -> Data? {
        let jar = CookieJar.file(cookies.map { cookie in
            Cookie(host: cookie.domain, path: cookie.path, name: cookie.name, value: cookie.value,
                          expires: cookie.expiresDate.map { Int($0.timeIntervalSince1970) } ?? 0, secure: cookie.isSecure, httpOnly: cookie.isHTTPOnly)
        })
        guard let session = try? CookieJar.session(in: jar), SignInReport.Cookies(session).canSign else { return nil }
        return session
    }

    func open() { if loads { view.load(URLRequest(url: Self.address)) } }

    func close() {
        isDone = true; ended = nil; watching = []
        guard loads else { return }
        view.stopLoading(); view.navigationDelegate = nil; view.uiDelegate = nil
        // It's only in memory and goes with the view, but not before now.
        view.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    private func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self; view.uiDelegate = self
        view.allowsLinkPreview = false; view.isInspectable = false
        // Google goes from step to step without loading a page, which only the address tells.
        watching = [view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.moved(to: view.url) } },
                    view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } }]
        return view
    }

    private func moved(to url: URL?) {
        guard !isDone, let url, let host = url.host, Self.opens(url) else { return }
        self.host = host
        go(Self.place(of: url))
    }
    private func go(_ next: Place) {
        guard next != place else { return }
        place = next; places.append(next)
    }

    private func end(_ how: End) {
        guard !isDone, let ended else { return }
        close()
        ended(how)
    }
}

extension GooglePage: WKNavigationDelegate, WKUIDelegate {
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true else { return .allow }
        if action.request.url.map(Self.opens) == true { return .allow }
        go(.elsewhere)
        return .cancel
    }
    func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let answer = response.response as? HTTPURLResponse, answer.statusCode == 403, answer.url?.host.map(Self.isGoogleSignIn) == true { go(.refused) }
        return response.canShowMIMEType ? .allow : .cancel
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view.url.map(Self.place) == .youTube else { return }
        Task {
            let cookies = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
            end(Self.session(in: cookies).map(End.signedIn) ?? .notSignedIn)
        }
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { stopped(error) }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { stopped(error) }
    private func stopped(_ error: any Error) {
        // A page that gave way to the next one, or that was turned away above, is no failure.
        let error = error as NSError
        guard error.domain == NSURLErrorDomain, error.code != NSURLErrorCancelled else { return }
        end(.failed(error))
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { view.reload() }

    /// Help and terms open in the browser.
    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https" { NSWorkspace.shared.open(url) }
        return nil
    }
}
