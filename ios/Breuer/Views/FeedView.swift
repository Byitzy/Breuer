import PhotosUI
import SwiftUI
import UIKit

struct FeedView: View {
    @State private var model: FeedModel
    @State private var postPendingDeletion: Post?

    init(model: FeedModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model

        ScrollView {
            LazyVStack(spacing: Theme.spacing) {
                if Permissions.canPost(role: model.role) {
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
                        authorName: model.authorName(for: post),
                        imageURL: model.imageURL(for: post),
                        canDelete: model.canDelete(post),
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
        .task { await model.refresh() }
        .task { await model.listenForNewPosts() }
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
    let post: Post
    let authorName: String
    let imageURL: URL?
    let canDelete: Bool
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                InitialsAvatar(name: authorName)
                VStack(alignment: .leading, spacing: 2) {
                    Text(authorName)
                        .font(.headline)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(RelativeTime.string(for: post.createdAt, now: context.date))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if canDelete {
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

            if !post.body.isEmpty {
                Text(post.body)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if post.imagePath != nil {
                PostImage(url: imageURL)
            }
        }
        .card()
        .accessibilityElement(children: .contain)
    }
}

private struct PostImage: View {
    let url: URL?

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeInOut)) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                    case .failure:
                        placeholder(systemImage: "photo.badge.exclamationmark")
                    default:
                        placeholder(systemImage: nil)
                    }
                }
            } else {
                placeholder(systemImage: nil)
            }
        }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityLabel(Text("feed.post.photo"))
    }

    private func placeholder(systemImage: String?) -> some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(0.12))
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(height: 220)
    }
}
