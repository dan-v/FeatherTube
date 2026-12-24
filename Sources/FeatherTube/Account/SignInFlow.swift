import Foundation
import Observation
import OSLog
import TubeCore

/// Signing in, one step at a time, on Google's page in the app's own window (`GooglePage`). A session is kept only when YouTube has
/// said whose it is.
@MainActor @Observable
final class SignInFlow {
    enum Step: Equatable {
        case idle, start
        /// Google's page is showing (`google`).
        case onGoogle
        /// It's done there: YouTube is asked whose session it is.
        case checking
        case failed(Failure)
    }
    enum Failure: Equatable {
        case offline
        /// Google's page ended without a session, or with one that YouTube turned down.
        case signedOut
        /// YouTube answered, with an error or something unknown.
        case unanswered
        case notSaved(String)
    }

    private(set) var step = Step.idle
    /// Signing in over a session there is, or was: straight to Google's page, and leaving it changes nothing.
    private(set) var again = false
    /// Google's page, only while it shows.
    private(set) var google: GooglePage?
    /// How the last one went, for Copy Details. Kept until the app quits.
    private(set) var report: SignInReport?
    @ObservationIgnored private let page: @MainActor () -> GooglePage
    @ObservationIgnored private let identity: @MainActor (Data) async throws -> AccountIdentity
    @ObservationIgnored private let save: @MainActor (Data, AccountIdentity) throws -> Void
    @ObservationIgnored private var check: Task<Void, Never>?
    private static let log = Logger(subsystem: "personal.FeatherTube", category: "SignIn")

    init(page: @escaping @MainActor () -> GooglePage = { GooglePage() }, identity: @escaping @MainActor (Data) async throws -> AccountIdentity,
         save: @escaping @MainActor (Data, AccountIdentity) throws -> Void) {
        self.page = page; self.identity = identity; self.save = save
    }

    var isBusy: Bool { step == .onGoogle || step == .checking }

    func begin() {
        guard !isBusy else { return }
        again = false
        back()
    }
    func beginAgain() {
        guard !isBusy else { return }
        again = true
        signInWithGoogle()
    }

    /// To the first step from any other, or out of signing in again, which has none.
    func back() { if again { dismiss() } else { stop(); step = .start } }
    func dismiss() { stop(); step = .idle; again = false }
    private func stop() {
        check?.cancel(); check = nil
        google?.close(); google = nil
    }

    func signInWithGoogle() {
        stop()
        report = nil
        let page = page()
        page.ended = { [weak self] in self?.ended($0, page.places) }
        google = page
        step = .onGoogle
        page.open()
    }

    private func ended(_ end: GooglePage.End, _ places: [GooglePage.Place]) {
        stop()
        let report = SignInReport(places)
        self.report = report
        func failed(_ error: any Error, _ failure: Failure) {
            report.failed(error)
            Self.log.error("\(SignInReport.describe(error), privacy: .public)")
            step = .failed(failure)
        }
        switch end {
        case .failed(let error): failed(error, Self.failure(error))
        case .notSignedIn: failed(SessionRejected(), .signedOut)
        case .signedIn(let cookies):
            step = .checking
            report.read(cookies)
            check = Task {
                let account: AccountIdentity
                do { account = try await report.timed(.check) { try await identity(cookies) } } catch {
                    if !Task.isCancelled { failed(error, Self.failure(error)) }
                    return
                }
                guard !Task.isCancelled else { return }
                do { try await report.timed(.save) { try save(cookies, account) } } catch { failed(error, .notSaved(error.localizedDescription)); return }
                step = .idle; again = false
            }
        }
    }

    /// How far it got, while Google's page is still showing.
    func copyProgress() { if let google { SignInReport(google.places).copy() } }

    static func failure(_ error: any Error) -> Failure {
        if FailureMessage.isConnectionFailure(error) { return .offline }
        return error is SessionRejected || [401, 403].contains((error as? HTTPFailure)?.status) ? .signedOut : .unanswered
    }
}
