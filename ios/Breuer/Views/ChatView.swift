import PhotosUI
import SwiftUI
import UIKit

/// One conversation: messages with photos and replies, oldest at the top,
/// and the composer at the bottom. Used for chats and for joint events' chats.
struct ChatView: View {
    @State private var model: ChatModel
    @State private var replyTo: ChatMessage?
    @State private var isShowingMembers = false
    @Environment(\.dismiss) private var dismiss
    /// Inside an event's screen (which has its own title).
    var embedded = false

    init(model: ChatModel, embedded: Bool = false) {
        _model = State(initialValue: model)
        self.embedded = embedded
    }

    var body: some View {
        @Bindable var model = model

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    if model.groupState == .waitingForWelcome {
                        NoticeCard(systemImage: "hourglass", title: "chat.waiting.title", message: "chat.waiting.message")
                    } else if model.groupState == .unauthorizedMember {
                        NoticeCard(systemImage: "exclamationmark.shield", title: "feed.unauthorized.title",
                                   message: "chat.unauthorized.message", isWarning: true)
                    }
                    if model.hasMore {
                        Button("chat.loadEarlier") { Task { await model.loadEarlier() } }
                            .buttonStyle(.bordered)
                    }
                    if model.messages.isEmpty && model.hasLoadedOnce {
                        Text("chat.empty")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                    ForEach(model.messages) { message in
                        MessageBubble(message: message, model: model, onReply: { replyTo = message })
                            .id(message.messageId)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.last?.messageId) { _, last in
                if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            if model.canCompose {
                ChatComposer(model: model, replyTo: $replyTo)
            } else if case .eventChat(_, false) = model.kind {
                Label("events.archived.readOnly", systemImage: "archivebox")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .navigationTitle(embedded ? "" : model.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.chat != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingMembers = true
                    } label: {
                        Label("chat.details", systemImage: "info.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $isShowingMembers) {
            NavigationStack {
                ChatDetailsView(model: model, onLeft: {
                    isShowingMembers = false
                    dismiss()
                })
            }
        }
        .task { await model.refresh() }
        .onChange(of: model.revision) { _, _ in
            Task { await model.reloadFromStore() }
        }
        .errorAlert($model.errorMessage)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage
    let model: ChatModel
    let onReply: () -> Void
    @State private var quoted: ChatMessage?

    var body: some View {
        let mine = model.isMine(message)
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            if !mine && (model.isGroupChat || model.chat == nil) {
                Text(model.name(of: message.senderUser))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                if message.payload?.replyTo != nil {
                    ReplyQuote(sender: quoted.map { model.name(of: $0.senderUser) },
                               text: quoted?.payload.map { ChatRules.preview(of: $0, photoText: String(localized: "chats.photo")) })
                }
                if let payload = message.payload, let full = payload.fullImage {
                    ChatPhoto(full: full, thumbnail: payload.thumbnail, model: model)
                }
                if let body = message.payload?.body, !body.isEmpty {
                    Text(body)
                        .font(.body)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(message.sentAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(mine ? Color.accentColor.opacity(0.18) : Theme.card,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu {
                Button("chat.reply", systemImage: "arrowshape.turn.up.left", action: onReply)
                if let body = message.payload?.body, !body.isEmpty {
                    Button("chat.copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = body }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 48)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("chat.reply"), onReply)
        .task(id: message.messageId) {
            if message.payload?.replyTo != nil { quoted = await model.quoted(message) }
        }
    }
}

private struct ReplyQuote: View {
    let sender: String?
    let text: String?

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.accentColor)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                if let sender {
                    Text(sender).font(.footnote.weight(.semibold))
                }
                if let text {
                    Text(text).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text("chat.reply.unavailable").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ChatPhoto: View {
    let full: PostPayload.Attachment
    let thumbnail: PostPayload.Attachment?
    let model: ChatModel

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                ZStack {
                    Rectangle().fill(Color.secondary.opacity(0.12))
                    if failed {
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .aspectRatio(full.width > 0 && full.height > 0 ? CGFloat(full.width) / CGFloat(full.height) : 4 / 3,
                             contentMode: .fit)
            }
        }
        .frame(maxWidth: 280, maxHeight: 360)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(Text("feed.post.photo"))
        .task(id: full.path) {
            if let thumbnail, let small = await model.image(for: thumbnail) { image = small }
            if let large = await model.image(for: full) {
                image = large
            } else if image == nil {
                failed = true
            }
        }
    }
}

private struct ChatComposer: View {
    let model: ChatModel
    @Binding var replyTo: ChatMessage?

    @State private var text = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var preview: Image?
    @FocusState private var isEditing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let replyTo {
                HStack {
                    ReplyQuote(sender: model.name(of: replyTo.senderUser),
                               text: replyTo.payload.map { ChatRules.preview(of: $0, photoText: String(localized: "chats.photo")) })
                    Spacer()
                    Button {
                        self.replyTo = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("chat.reply.cancel"))
                }
            }
            if let preview {
                HStack {
                    preview
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button {
                        clearPhoto()
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(Text("feed.composer.removePhoto"))
                    Spacer()
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    Image(systemName: "photo")
                        .font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(Text("feed.composer.addPhoto"))
                TextField("chat.composer.placeholder", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.body)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .focused($isEditing)
                Button {
                    Task { await send() }
                } label: {
                    Group {
                        if model.isSending {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!canSend)
                .accessibilityLabel(Text("chat.send"))
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        .onChange(of: pickerItem) { _, item in
            Task { await load(item) }
        }
    }

    private var canSend: Bool {
        !model.isSending && (!InputRules.trimmed(text).isEmpty || photoData != nil)
    }

    private func load(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        if let data = try? await item.loadTransferable(type: Data.self), let ui = UIImage(data: data) {
            photoData = data
            preview = Image(uiImage: ui)
        } else {
            model.errorMessage = String(localized: "error.photoLoad")
        }
    }

    private func clearPhoto() {
        pickerItem = nil
        photoData = nil
        preview = nil
    }

    private func send() async {
        if await model.send(body: text, photoData: photoData, replyTo: replyTo) {
            text = ""
            replyTo = nil
            clearPhoto()
        }
    }
}

/// Members, adding someone, the group name, leaving.
private struct ChatDetailsView: View {
    let model: ChatModel
    let onLeft: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app

    @State private var newTitle = ""
    @State private var addable: [String] = []
    @State private var addableNames: [String: String] = [:]
    @State private var isConfirmingLeave = false

    var body: some View {
        Form {
            if model.isGroupChat {
                Section {
                    TextField("chat.details.name.placeholder", text: $newTitle)
                    Button("chat.details.name.save") {
                        Task { if await model.rename(to: newTitle) { newTitle = "" } }
                    }
                    .disabled(ChatRules.cleanTitle(newTitle).isEmpty)
                } header: {
                    Text("chat.details.name")
                } footer: {
                    Text("chat.details.name.footer")
                }
            }

            Section("chat.details.members") {
                ForEach(model.chat?.memberIds ?? [], id: \.self) { member in
                    HStack(spacing: 12) {
                        InitialsAvatar(name: model.name(of: member))
                        Text(model.name(of: member)).font(.headline)
                        if member == model.me {
                            Text("family.you").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if model.isGroupChat && !addable.isEmpty {
                Section("chat.details.add") {
                    ForEach(addable, id: \.self) { person in
                        Button {
                            Task {
                                if await model.addMember(person) { addable.removeAll { $0 == person } }
                            }
                        } label: {
                            Label(addableNames[person].flatMap { $0.isEmpty ? nil : $0 }
                                      ?? String(localized: "feed.author.unknown"),
                                  systemImage: "person.badge.plus")
                        }
                    }
                }
            }

            if model.isGroupChat {
                Section {
                    Button("chat.details.leave", role: .destructive) { isConfirmingLeave = true }
                }
            }
        }
        .navigationTitle("chat.details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("approve.done") { dismiss() }
            }
        }
        .task { await loadAddable() }
        .confirmationDialog("chat.details.leave.title", isPresented: $isConfirmingLeave, titleVisibility: .visible) {
            Button("chat.details.leave", role: .destructive) {
                Task { if await model.leave() { onLeft() } }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("chat.details.leave.message")
        }
    }

    private func loadAddable() async {
        guard let chat = model.chat, !chat.isDirect, let userId = app.userId else { return }
        let people = ChatsModel(repository: app.repository, events: SupabaseSecureServer(client: app.client),
                                secure: model.secure, me: userId, familyIds: app.memberships.map(\.family.id))
        await people.loadPeople()
        let eligible = ChatRules.addable(to: chat, eligible: Set(people.people))
        addable = people.people.filter { eligible.contains($0) }
        addableNames = Dictionary(uniqueKeysWithValues: addable.map { ($0, people.name(of: $0)) })
    }
}
