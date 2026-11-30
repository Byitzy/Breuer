import SwiftUI

/// The person's devices (docs/CLIENT-PROTOCOL.md, section 1.5): list,
/// remove a lost one, approve a new one by scanning its QR code.
struct DevicesView: View {
    let secure: SecureModel

    init(secure: SecureModel) {
        self.secure = secure
    }

    @State private var devices: [OwnDevice] = []
    @State private var isLoading = false
    @State private var pendingRemoval: OwnDevice?
    @State private var isApproving = false

    var body: some View {
        @Bindable var secure = secure

        List {
            Section {
                if devices.isEmpty && isLoading {
                    ProgressView()
                }
                ForEach(devices) { device in
                    DeviceRow(device: device)
                        .swipeActions(edge: .trailing) {
                            if !device.isThisDevice {
                                Button("devices.remove", role: .destructive) { pendingRemoval = device }
                            }
                        }
                        .contextMenu {
                            if !device.isThisDevice {
                                Button("devices.remove", systemImage: "trash", role: .destructive) {
                                    pendingRemoval = device
                                }
                            }
                        }
                }
            } footer: {
                Text("devices.footer")
            }

            if secure.phase == .ready {
                Section {
                    Button {
                        isApproving = true
                    } label: {
                        Label("devices.approve", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text("devices.approve.footer")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("devices.title")
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $isApproving, onDismiss: { Task { await load() } }) {
            ApproveDeviceView(secure: secure)
        }
        .confirmationDialog(
            "devices.remove.title",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { device in
            Button("devices.remove", role: .destructive) {
                Task {
                    if await secure.removeDevice(id: device.id) { await load() }
                }
            }
            Button("common.cancel", role: .cancel) {}
        } message: { _ in
            Text("devices.remove.message")
        }
        .errorAlert($secure.errorMessage)
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        if let loaded = await secure.ownDevices() {
            devices = loaded
        }
    }
}

private struct DeviceRow: View {
    let device: OwnDevice

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .frame(width: 36)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text("devices.added \(device.record.createdAt.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if device.isThisDevice {
                    Text("devices.thisDevice")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else if !device.isTrusted {
                    Text("devices.notApproved")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        if let label = device.record.label, !label.isEmpty { return label }
        switch device.record.platform {
        case "ios": return String(localized: "devices.platform.ios")
        case "android": return String(localized: "devices.platform.android")
        default: return String(localized: "devices.platform.web")
        }
    }

    private var icon: String {
        switch device.record.platform {
        case "web": "globe"
        case "android": "candybarphone"
        default: device.record.label == "iPad" ? "ipad" : "iphone"
        }
    }
}

// MARK: - Path A, existing device: scan the new device's QR code

struct ApproveDeviceView: View {
    let secure: SecureModel

    init(secure: SecureModel) {
        self.secure = secure
    }
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var scanned = false
    @State private var attempt = 0

    var body: some View {
        @Bindable var secure = secure

        NavigationStack {
            Group {
                if let code {
                    ScrollView {
                        VStack(spacing: 20) {
                            Text("approve.code.title")
                                .font(.title2.bold())
                                .multilineTextAlignment(.center)
                            ComparisonCode(code: code)
                            Text("approve.code.message")
                                .font(.body)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button {
                                dismiss()
                            } label: {
                                Text("approve.done").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        }
                        .padding()
                        .frame(maxWidth: 500)
                        .frame(maxWidth: .infinity)
                    }
                } else if scanned {
                    ProgressView("common.loading")
                } else {
                    VStack(spacing: 0) {
                        QRScannerView { text in
                            scanned = true
                            Task {
                                code = await secure.approve(qrText: text)
                                if code == nil {
                                    attempt += 1   // a fresh scanner for the next try
                                    scanned = false
                                }
                            }
                        }
                        .id(attempt)
                        Text("approve.scan.instructions")
                            .font(.body)
                            .multilineTextAlignment(.center)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Theme.background)
                    }
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("devices.approve")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { dismiss() }
                }
            }
            .errorAlert($secure.errorMessage)
        }
    }
}
