import AppKit
import Observation
import SwiftUI
import ZaberCore

/// Sharing on the local network. A server runs only while there is a valid link.
@Observable
final class Sharing {
    enum Lifetime: Double, CaseIterable, Identifiable {
        case hour = 3600, day = 86_400, week = 604_800
        var id: Self { self }
        var title: String {
            switch self {
            case .hour: L("1 hour")
            case .day: L("1 day")
            case .week: L("7 days")
            }
        }
    }

    /// Open and encrypted shares each have their own server and port.
    enum Channel: CaseIterable { case plain, encrypted }

    private(set) var shares: [Share] = []
    private(set) var ports: [Channel: UInt16] = [:]
    /// Fingerprint of the certificate, for the recipient to compare.
    private(set) var fingerprint: String?
    private(set) var isPreparing = false
    /// Why links aren't working right now.
    private(set) var problem: String?

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let store: ShareStore
    @ObservationIgnored private let loopbackOnly: Bool
    @ObservationIgnored private var servers: [Channel: ShareServer] = [:]
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    init(root: URL, loopbackOnly: Bool = false) {
        store = ShareStore(root: root); self.loopbackOnly = loopbackOnly
    }

    func share(for item: UUID) -> Share? { shares.first { $0.itemID == item } }

    /// After launch, restores links the user created earlier that are still valid.
    func resume() async { await refresh() }

    func create(item: UUID, title: String, kind: Share.Kind, lifetime: Lifetime, allowsComments: Bool, isEncrypted: Bool, file: () async throws -> URL) async throws {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        let url = try await file()
        do {
            _ = try await store.create(itemID: item, title: title, kind: kind, file: url, lifetime: lifetime.rawValue, allowsComments: allowsComments, isEncrypted: isEncrypted)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        await refresh()
    }

    func revoke(_ share: Share) async throws {
        do { try await store.revoke(share.token) } catch { await refresh(); throw error }
        await refresh()
    }

    /// Refreshes run one at a time, otherwise two servers could start.
    private func refresh() async {
        let previous = refreshing
        let task = Task { await previous?.value; await self.update() }
        refreshing = task
        await task.value
    }

    private func update() async {
        await store.removeExpired()
        shares = await store.active()
        onChange()
        expiry?.cancel()
        problem = nil
        for channel in Channel.allCases {
            if !shares.contains(where: { $0.isEncrypted == (channel == .encrypted) }) {
                servers.removeValue(forKey: channel)?.stop(); ports[channel] = nil
            } else if servers[channel] == nil {
                await startServer(channel)
            }
        }
        if let next = shares.map(\.expiresAt).min() {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 0.5)))
                if !Task.isCancelled { await self?.refresh() }
            }
        }
    }

    private func startServer(_ channel: Channel) async {
        ports[channel] = nil
        let identity = channel == .encrypted ? try? ShareIdentity.load(from: store.root) : nil
        fingerprint = identity?.fingerprint ?? fingerprint
        // An encrypted share must never fall back to an open server.
        if channel == .plain || identity != nil {
            let preferred = channel == .plain ? ShareServer.preferredPort : ShareServer.preferredSecurePort
            // A stable port keeps earlier links valid; if taken, one of the next ones replaces it.
            for candidate in loopbackOnly ? (0..<5).map({ _ in UInt16.random(in: 50_000...60_000) }) : (0..<5).map({ preferred + $0 }) {
                let server = ShareServer(store: store, identity: identity, loopbackOnly: loopbackOnly, onFailure: { [weak self] in Task { @MainActor in await self?.restart(channel, after: candidate) } },
                                         onComment: { [weak self] in Task { @MainActor in await self?.refresh() } })
                if let port = try? await server.start(port: candidate) {
                    servers[channel] = server; ports[channel] = port
                    return
                }
            }
        }
        problem = L("Sharing couldn't be started. Check your network settings and try creating the link again.")
    }

    /// The server stopped by itself, for example after the Mac went to sleep.
    private func restart(_ channel: Channel, after failed: UInt16) async {
        guard ports[channel] == failed, servers[channel] != nil else { return }
        servers.removeValue(forKey: channel)?.stop(); ports[channel] = nil
        try? await Task.sleep(for: .seconds(1))
        await refresh()
    }

    func stop() { expiry?.cancel(); servers.values.forEach { $0.stop() }; servers = [:] }

    func link(_ share: Share) -> String? {
        guard let port = ports[share.isEncrypted ? .encrypted : .plain], let address = loopbackOnly ? "127.0.0.1" : Self.localAddress() else { return nil }
        return "\(share.isEncrypted ? "https" : "http")://\(address):\(port)/s/\(share.token)"
    }

    /// The Mac's address on Wi-Fi or a wired network. The computer name isn't used because it would reveal the owner's name.
    static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let entry = item?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING), entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append((String(cString: entry.ifa_name), String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))
        }
        let physical = found.filter { $0.name.hasPrefix("en") && !$0.address.hasPrefix("169.254.") }.sorted { $0.name < $1.name }
        return physical.first?.address
    }
}

struct ShareSheet: View {
    let model: AppModel
    let item: ShotItem
    @State private var lifetime = Sharing.Lifetime.day
    @State private var allowsComments = true
    @State private var isEncrypted = false
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    private var sharing: Sharing { model.sharing }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Share").font(.system(size: 28, weight: .light)).accessibilityAddTraits(.isHeader)
                Text(item.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(0.75))
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
            }
            if let share = sharing.share(for: item.id) { active(share) } else { new }
        }
        .padding(24)
        .frame(width: 480)
        .foregroundStyle(.white)
        .background { Atmosphere(mood: LibrarySection.all.mood) }
        .tint(Mood.color(LibrarySection.all.mood.action))
    }

    private var new: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Anyone on the same network who gets the link can open it. It works while this Mac is on and Záběr is running.")
                .foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            Picker("Valid for", selection: $lifetime) { ForEach(Sharing.Lifetime.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            Toggle("Allow comments", isOn: $allowsComments)
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Encrypt the transfer (HTTPS)", isOn: $isEncrypted)
                Text(isEncrypted ? L("The browser will warn that the connection isn't private, because the certificate comes from this Mac. The recipient has to confirm it the first time.")
                     : L("Without encryption, others on the network could read the transfer. Don't send anything sensitive this way."))
                    .font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button("Create Link") { Task { await model.share(item, lifetime: lifetime, allowsComments: allowsComments, isEncrypted: isEncrypted) } }
                    .buttonStyle(GlossyButtonStyle()).disabled(sharing.isPreparing)
                if sharing.isPreparing { ProgressView().controlSize(.small); Text(item.duration == nil ? L("Preparing…") : L("Preparing video…")).foregroundStyle(.white.opacity(0.8)) }
            }
        }
    }

    @ViewBuilder private func active(_ share: Share) -> some View {
        if let link = sharing.link(share) {
            HStack(spacing: 10) {
                Text(link).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.edge))
                Button(copied ? L("Copied") : L("Copy Link")) {
                    Exporter.copy(text: link)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                .buttonStyle(GlossyButtonStyle())
            }
        } else {
            Label(sharing.problem ?? L("This Mac isn't on a local network right now. Connect it to Wi-Fi and the link will appear."), systemImage: "wifi.exclamationmark").fixedSize(horizontal: false, vertical: true)
        }
        Text("Valid until \(share.expiresAt.formatted(.dateTime.day().month().hour().minute().locale(Wording.locale))). Later edits won't show up in the link.")
            .monospacedDigit().foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        if share.isEncrypted, let fingerprint = sharing.fingerprint {
            VStack(alignment: .leading, spacing: 6) {
                Text("Certificate fingerprint").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: fingerprint).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("The browser will show a warning. To be sure no one is intercepting the transfer, the recipient can compare this SHA-256 fingerprint with the certificate in the browser before continuing.")
                    .font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            }
        }
        if share.allowsComments {
            VStack(alignment: .leading, spacing: 8) {
                Text("Comments").font(.headline).accessibilityAddTraits(.isHeader)
                if share.comments.isEmpty {
                    Text("No one has written anything yet.").foregroundStyle(.white.opacity(0.75))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(share.comments) { comment in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: comment.author).fontWeight(.semibold)
                                    Text(verbatim: comment.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }
            }
        }
        Button("Stop Sharing") { Task { await model.stopSharing(item) } }.buttonStyle(GlassButtonStyle()).help("The link stops working immediately")
    }
}
