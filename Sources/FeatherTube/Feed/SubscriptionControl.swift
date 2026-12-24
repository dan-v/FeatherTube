import SwiftUI
import TubeCore

/// Subscribe, or Subscribed with an explicit Unsubscribe inside it. Browsing never subscribes by itself.
struct SubscriptionControl: View {
    let channel: Channel
    /// The accent button when it's the page's one primary action; a neutral one in a list of results.
    var prominent = true
    @Environment(AppModel.self) private var app
    var body: some View {
        let changing = app.library.changingChannels.contains(channel.id)
        if app.library.isFollowing(channel.id) {
            Menu {
                Button("Unsubscribe from \(channel.title)") { app.changeSubscription(channel, subscribed: false) }
            } label: {
                HStack(spacing: Space.s6) {
                    if changing { ProgressView().controlSize(.mini) }
                    Text("Subscribed")
                }
            }.pageButtons().fixedSize().disabled(changing)
                .help("Manage subscription to \(channel.title)")
        } else {
            let subscribe = Button { app.changeSubscription(channel, subscribed: true) } label: {
                HStack(spacing: Space.s6) {
                    if changing { ProgressView().controlSize(.mini) }
                    Text("Subscribe")
                }
            }.disabled(changing).fixedSize().help("Subscribe to \(channel.title)")
            if prominent { subscribe.primaryButton() } else { subscribe.pageButtons() }
        }
    }
}
