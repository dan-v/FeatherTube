import SwiftUI
import TubeCore

struct SubscriptionManager: View {
    let library: Library
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var adding = false
    @State private var lookup = ChannelLookup()
    private enum Field { case filter, lookup }
    @FocusState private var focused: Field?
    private var filteredChannels: [Channel] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return library.channels.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("Subscriptions").tubeHeading(.pageTitle)
                }
                Spacer()
                if library.syncingSubscriptions { ProgressView().controlSize(.small) }
                // The other sheets' pills: the page's action, then Done (Escape; Return stays with the fields).
                Button("Sync from YouTube", action: library.syncSubscriptions).pageButtons()
                    .disabled(library.syncingSubscriptions || !library.changingChannels.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).pageButtons()
            }.padding(.horizontal, Space.s24).padding(.vertical, Space.s24)
            if let error = library.error {
                InlineBanner(text: FailureMessage.pageSummary(error), dismiss: { library.error = nil }) { EmptyView() }
                    .padding(.horizontal, Space.s24).padding(.bottom, Space.s12)
            }
            HStack {
                SearchField(prompt: "Find a subscription", text: $filter).focused($focused, equals: .filter)
                Button { adding.toggle() } label: { Label(adding ? "Cancel" : "Add Channel", systemImage: adding ? "xmark" : "plus") }
                    .pageButtons()
            }.padding(.horizontal, Space.s24).padding(.top, Space.s16).padding(.bottom, Space.s16)
            if adding {
                VStack(alignment: .leading, spacing: Space.s12) {
                    HStack {
                        TextField("Channel @handle or link", text: $lookup.query).textFieldStyle(.plain).font(TubeStyle.body)
                            .padding(.horizontal, Space.s12).frame(height: TubeStyle.controlHeight).background(Fill.hover, in: Capsule())
                            .focused($focused, equals: .lookup).onSubmit(lookup.find)
                        if lookup.finding { ProgressView().controlSize(.small) }
                        Button("Find", action: lookup.find).pageButtons().disabled(lookup.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || lookup.finding)
                    }
                    if let channel = lookup.result {
                        HStack(spacing: Space.s12) {
                            ChannelAvatar(size: 36, url: channel.avatarURL)   // search results' channel rows
                            Text(channel.title).font(TubeStyle.bodyEmphasis).lineLimit(2)
                            Spacer()
                            let subscribed = library.channels.contains { $0.id == channel.id }
                            if subscribed {
                                Label("Subscribed", systemImage: "checkmark").font(TubeStyle.meta).foregroundStyle(.secondary)
                            } else {
                                if library.changingChannels.contains(channel.id) { ProgressView().controlSize(.small) }
                                Button("Subscribe") { library.changeSubscription(channel, subscribed: true) }
                                    .primaryButton().disabled(library.changingChannels.contains(channel.id))
                            }
                        }
                    }
                    if let error = lookup.error {
                        Label(error, systemImage: "exclamationmark.circle").font(TubeStyle.meta).foregroundStyle(.primary).lineLimit(3).help(error)
                    }
                }.padding(Space.s16).background(Surface.raised, in: Radius.shape(Radius.card))
                    .padding(.horizontal, Space.s24).padding(.bottom, Space.s16)
            }
            Divider()
            if filteredChannels.isEmpty {
                PageMessage(symbol: "person.crop.rectangle.stack", title: library.channels.isEmpty ? "No subscriptions yet" : "No matching channels",
                            detail: library.channels.isEmpty ? "Add a channel, or sync from YouTube." : "Try another channel name.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredChannels) { channel in
                    HStack(spacing: Space.s12) {
                        ChannelAvatar(size: 36, url: channel.avatarURL)
                        Text(channel.title).font(TubeStyle.cardTitle)
                        Spacer()
                        if library.changingChannels.contains(channel.id) { ProgressView().controlSize(.small) }
                        Button("Unsubscribe") { library.changeSubscription(channel, subscribed: false) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).frame(minHeight: 30)
                            .accessibilityLabel("Unsubscribe from \(channel.title)").disabled(library.changingChannels.contains(channel.id))
                    }.padding(.vertical, Space.s6).listRowBackground(TubeStyle.canvas)
                        .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 0, trailing: 15))   // on the header's edges
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
            Divider()
            HStack {
                Text(filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(library.channels.count) channels" : "\(filteredChannels.count) of \(library.channels.count) channels").font(TubeStyle.meta).foregroundStyle(.secondary)
                Spacer()
                Text("Changes update your YouTube account.").font(TubeStyle.meta).foregroundStyle(.secondary)
            }.padding(.horizontal, Space.s24).padding(.vertical, Space.s12)
        }.background(TubeStyle.canvas).frame(width: 720, height: 600)
            .onAppear { focused = .filter }
            .onChange(of: adding) { _, open in
                lookup.cancel()
                DispatchQueue.main.async {
                    if adding == open { focused = open ? .lookup : .filter }
                }
            }
            .onDisappear { lookup.cancel() }
    }
}
