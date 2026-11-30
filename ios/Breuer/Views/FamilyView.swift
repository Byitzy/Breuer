import SwiftUI
import UIKit

/// Family name, members, invites (admins), my name, app language, sign out, leave.
struct FamilyView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var model: FamilyModel
    let onAddFamily: () -> Void

    @State private var inviteRole: MemberRole = .adult
    @State private var nameDraft = ""
    @State private var didPrefillName = false
    @State private var isSavingName = false
    @State private var nameSaved = false
    @State private var didCopy = false
    @State private var isConfirmingLeave = false
    @State private var isLeaving = false
    @State private var errorMessage: String?

    init(model: FamilyModel, onAddFamily: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.onAddFamily = onAddFamily
    }

    var body: some View {
        @Bindable var model = model

        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.currentFamily?.name ?? "")
                        .font(.title.bold())
                    Text("family.memberCount \(model.members.count)")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section("family.members") {
                if model.members.isEmpty && model.isLoading {
                    ProgressView()
                }
                ForEach(model.members) { member in
                    MemberRow(member: member, isMe: member.userId == app.userId)
                }
            }

            if model.canInvite {
                inviteSection(model: model)
            }

            Section("family.name.section") {
                TextField("onboarding.name.placeholder", text: $nameDraft)
                    .textContentType(.name)
                    .font(.title3)
                    .onChange(of: nameDraft) { _, _ in nameSaved = false }
                Button {
                    Task { await saveName() }
                } label: {
                    HStack {
                        if nameSaved {
                            Label("family.name.saved", systemImage: "checkmark")
                        } else {
                            Text("family.name.save")
                        }
                        Spacer()
                        if isSavingName { ProgressView() }
                    }
                }
                .disabled(!canSaveName)
            }

            if let secure = app.secure, secure.phase == .ready, let enabled = model.trackerEnabled,
               enabled || model.canChangeTracker {
                Section {
                    if model.canChangeTracker {
                        Toggle(isOn: Binding(
                            get: { enabled },
                            set: { on in Task { await model.setTracker(on, secure: secure) } }
                        )) {
                            Label("terms.switch", systemImage: "heart.text.square")
                        }
                        .disabled(model.isChangingTracker)
                    }
                    if enabled, let userId = app.userId {
                        NavigationLink {
                            TermsView(model: TermsModel(repository: app.repository, secure: secure,
                                                        familyId: model.familyId, me: userId, role: model.role))
                        } label: {
                            Label("terms.title", systemImage: "heart.circle")
                        }
                    }
                } header: {
                    Text("terms.section")
                } footer: {
                    Text(model.canChangeTracker ? LocalizedStringKey("terms.switch.footer") : LocalizedStringKey("terms.section.footer"))
                }
            }

            if let secure = app.secure {
                Section {
                    NavigationLink {
                        DevicesView(secure: secure)
                    } label: {
                        Label("devices.title", systemImage: "lock.iphone")
                    }
                } footer: {
                    Text("devices.row.footer")
                }
            }

            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    HStack {
                        Label("family.language", systemImage: "globe")
                        Spacer()
                        Image(systemName: "arrow.up.forward.app")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                Button(action: onAddFamily) {
                    Label("family.addFamily", systemImage: "plus.circle")
                }
            } footer: {
                Text("family.language.footer")
            }

            Section {
                Button("common.signOut") {
                    Task { await app.signOut() }
                }
                Button(role: .destructive) {
                    isConfirmingLeave = true
                } label: {
                    HStack {
                        Text("family.leave")
                        Spacer()
                        if isLeaving { ProgressView() }
                    }
                }
                .disabled(isLeaving)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .refreshable {
            await model.refresh()
            await model.loadTracker(secure: app.secure)
        }
        .task {
            await model.refresh()
            await model.loadTracker(secure: app.secure)
        }
        .onAppear {
            guard !didPrefillName else { return }
            didPrefillName = true
            nameDraft = app.displayName
        }
        .confirmationDialog(
            "family.leave.title",
            isPresented: $isConfirmingLeave,
            titleVisibility: .visible
        ) {
            Button("family.leave", role: .destructive) {
                Task { await leave() }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("family.leave.message")
        }
        .errorAlert($model.errorMessage)
        .errorAlert($errorMessage)
    }

    // MARK: Invite

    @ViewBuilder
    private func inviteSection(model: FamilyModel) -> some View {
        Section {
            Picker("family.invite.role", selection: $inviteRole) {
                Text("role.adult").tag(MemberRole.adult)
                Text("role.child").tag(MemberRole.child)
            }
            .pickerStyle(.segmented)

            Button {
                didCopy = false
                Task { await model.createInvite(role: inviteRole) }
            } label: {
                HStack {
                    Label("family.invite.create", systemImage: "envelope.open")
                    Spacer()
                    if model.isCreatingInvite { ProgressView() }
                }
            }
            .disabled(model.isCreatingInvite)

            if let invite = model.invite {
                InviteCodeView(invite: invite, didCopy: $didCopy)
            }
        } header: {
            Text("family.invite.section")
        } footer: {
            Text("family.invite.footer")
        }
    }

    // MARK: Actions

    private var canSaveName: Bool {
        let trimmed = InputRules.trimmed(nameDraft)
        return !isSavingName && !trimmed.isEmpty && trimmed != app.displayName
    }

    private func saveName() async {
        isSavingName = true
        defer { isSavingName = false }
        do {
            try await app.updateDisplayName(nameDraft)
            nameSaved = true
            await model.refresh()
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }

    private func leave() async {
        isLeaving = true
        defer { isLeaving = false }
        do {
            try await app.leaveCurrentFamily()
        } catch {
            errorMessage = ErrorText.message(for: error)
        }
    }
}

private struct MemberRow: View {
    let member: FamilyMember
    let isMe: Bool

    var body: some View {
        HStack(spacing: 12) {
            InitialsAvatar(name: member.displayName)
            VStack(alignment: .leading, spacing: 2) {
                if member.displayName.isEmpty {
                    Text("family.unnamed")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(member.displayName)
                        .font(.headline)
                }
                if isMe {
                    Text("family.you")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            RoleBadge(role: member.role)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct InviteCodeView: View {
    let invite: Invite
    @Binding var didCopy: Bool

    var body: some View {
        VStack(alignment: .center, spacing: 12) {
            Text("family.invite.code")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(verbatim: invite.code)
                .font(.system(.largeTitle, design: .monospaced).weight(.bold))
                .kerning(4)
                .textSelection(.enabled)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityLabel(Text(verbatim: invite.code.map(String.init).joined(separator: " ")))
            Text("family.invite.expires \(invite.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(invite.role.label)
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = invite.code
                    didCopy = true
                } label: {
                    Label(copyTitle, systemImage: didCopy ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)

                ShareLink(item: String(localized: "family.invite.shareMessage \(invite.code)")) {
                    Label("family.invite.share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var copyTitle: LocalizedStringKey {
        didCopy ? "family.invite.copied" : "family.invite.copy"
    }
}
