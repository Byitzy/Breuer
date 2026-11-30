import PhotosUI
import SwiftUI
import UIKit

/// The encrypted family feed. Until this phone is set up (approved by another
/// device or restored with the recovery code) it shows the setup choices.
struct FeedView: View {
    @State private var model: FeedModel
    @State private var postPendingDeletion: FeedPost?

    init(model: FeedModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        switch model.secure.phase {
        case .ready:
            feed
        case .needsLink:
            DeviceSetupView(secure: model.secure)
        case .starting, .needsRecoveryCode:
            ProgressView("common.loading")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.ignoresSafeArea())
        case .failed(let message):
            SecureFailedView(message: message) {
                Task { await model.secure.start() }
            }
        }
    }

    private var feed: some View {
        @Bindable var model = model

        return ScrollView {
            LazyVStack(spacing: Theme.spacing) {
                switch model.groupState {
                case .waitingForWelcome?:
                    NoticeCard(systemImage: "hourglass", title: "feed.waiting.title", message: "feed.waiting.message")
                case .unauthorizedMember?:
                    NoticeCard(systemImage: "exclamationmark.shield", title: "feed.unauthorized.title",
                               message: "feed.unauthorized.message", isWarning: true)
                default:
                    EmptyView()
                }

                if model.secure.identityWarning {
                    NoticeCard(systemImage: "person.badge.shield.checkmark", title: "feed.identityWarning.title",
                               message: "feed.identityWarning.message", isWarning: true)
                }

                if model.canCompose {
                    ComposerView(model: model)
                }

                if model.posts.isEmpty && model.hasLoadedOnce && !model.isLoading {
                    ContentUnavailableView(
                        "feed.empty.title",
                        systemImage: "text.bubble",
                        description: Text("feed.empty.message")
                    )
                    .padding(.top, 24)
                }

                ForEach(model.posts) { post in
                    PostCard(
                        post: post,
                        model: model,
                        onDelete: { postPendingDeletion = post }
                    )
                    .task { await model.loadMoreIfNeeded(after: post) }
                }

                if model.isLoadingMore || (model.isLoading && model.posts.isEmpty) {
                    ProgressView()
                        .padding()
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background.ignoresSafeArea())
        .refreshable { await model.refresh() }
        .task {
            await model.refresh()
            await model.listen()
        }
        .onChange(of: model.revision) { _, _ in
            Task { await model.reloadFromStore() }
        }
        .confirmationDialog(
            "feed.delete.title",
            isPresented: Binding(
                get: { postPendingDeletion != nil },
                set: { if !$0 { postPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: postPendingDeletion
        ) { post in
            Button("feed.delete.confirm", role: .destructive) {
                Task { await model.delete(post) }
            }
            Button("common.cancel", role: .cancel) {}
        } message: { _ in
            Text("feed.delete.message")
        }
        .errorAlert($model.errorMessage)
    }
}

// MARK: - Notices

struct NoticeCard: View {
    let systemImage: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var isWarning = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(isWarning ? Color.orange : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

struct SecureFailedView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("secure.failed.title", systemImage: "lock.trianglebadge.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("common.tryAgain", action: retry)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .background(Theme.background.ignoresSafeArea())
    }
}

// MARK: - Composer

private struct ComposerView: View {
    let model: FeedModel

    @State private var text = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var photoData: Data?
    @State private var previewImage: Image?
    @State private var isLoadingPhoto = false
    @FocusState private var isEditing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("feed.composer.placeholder", text: $text, axis: .vertical)
                .lineLimit(1...8)
                .font(.body)
                .focused($isEditing)

            if let previewImage {
                ZStack(alignment: .topTrailing) {
                    previewImage
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Button {
                        clearPhoto()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6))
                    }
                    .padding(6)
                    .accessibilityLabel(Text("feed.composer.removePhoto"))
                }
            } else if isLoadingPhoto {
                ProgressView("feed.composer.loadingPhoto")
            }

            HStack {
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    Label(photoButtonTitle, systemImage: "photo")
                        .font(.headline)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Spacer()

                Button {
                    Task { await publish() }
                } label: {
                    HStack(spacing: 6) {
                        if model.isPosting { ProgressView().tint(.white) }
                        Text("feed.composer.post").font(.headline)
                    }
                    .padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canPublish)
            }

            Label("feed.composer.encrypted", systemImage: "lock.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .card()
        .onChange(of: pickerItem) { _, newItem in
            Task { await loadPhoto(newItem) }
        }
    }

    private var photoButtonTitle: LocalizedStringKey {
        photoData == nil ? "feed.composer.addPhoto" : "feed.composer.changePhoto"
    }

    private var canPublish: Bool {
        !model.isPosting && !isLoadingPhoto
            && (!InputRules.trimmed(text).isEmpty || photoData != nil)
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        isLoadingPhoto = true
        defer { isLoadingPhoto = false }
        do {
            if let data = try await item.loadTransferable(type: Data.self),
               let uiImage = UIImage(data: data) {
                photoData = data
                previewImage = Image(uiImage: uiImage)
            } else {
                model.errorMessage = String(localized: "error.photoLoad")
            }
        } catch {
            model.errorMessage = ErrorText.message(for: error)
        }
    }

    private func clearPhoto() {
        pickerItem = nil
        photoData = nil
        previewImage = nil
    }

    private func publish() async {
        isEditing = false
        if await model.publish(body: text, photoData: photoData) {
            text = ""
            clearPhoto()
        }
    }
}

// MARK: - Post card

private struct PostCard: View {
    let post: FeedPost
    let model: FeedModel
    let onDelete: () -> Void

    var body: some View {
        let authorName = model.authorName(for: post)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                InitialsAvatar(name: authorName)
                VStack(alignment: .leading, spacing: 2) {
                    Text(authorName)
                        .font(.headline)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(RelativeTime.string(for: post.sentAt, now: context.date))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if model.canDelete(post) {
                    Menu {
                        Button("feed.delete.confirm", systemImage: "trash", role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(Text("feed.post.options"))
                }
            }

            if !post.payload.body.isEmpty {
                Text(post.payload.body)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let full = post.payload.fullImage {
                EncryptedPhoto(post: post, full: full, thumbnail: post.payload.thumbnail, model: model)
            }
        }
        .card()
        .accessibilityElement(children: .contain)
    }
}

/// Shows the decrypted thumbnail first, then the full photo.
private struct EncryptedPhoto: View {
    let post: FeedPost
    let full: PostPayload.Attachment
    let thumbnail: PostPayload.Attachment?
    let model: FeedModel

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
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(maxHeight: 400)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(Text("feed.post.photo"))
        .task(id: full.path) {
            if let thumbnail, let small = await model.image(for: thumbnail, in: post) {
                image = small
            }
            if let large = await model.image(for: full, in: post) {
                image = large
            } else if image == nil {
                failed = true
            }
        }
    }

    private var aspectRatio: CGFloat {
        guard full.width > 0, full.height > 0 else { return 4 / 3 }
        return CGFloat(full.width) / CGFloat(full.height)
    }
}
