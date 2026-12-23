import AppKit
import Observation
import SwiftUI
import ZaberCore

/// Sdílení v místní síti. Server běží, jen dokud existuje platný odkaz.
@Observable
final class Sharing {
    enum Lifetime: Double, CaseIterable, Identifiable {
        case hour = 3600, day = 86_400, week = 604_800
        var id: Self { self }
        var title: String {
            switch self {
            case .hour: "1 hodina"
            case .day: "1 den"
            case .week: "7 dní"
            }
        }
    }

    private(set) var shares: [Share] = []
    private(set) var port: UInt16?
    private(set) var isPreparing = false
    /// Proč odkazy právě nefungují.
    private(set) var problem: String?

    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private let store: ShareStore
    @ObservationIgnored private let loopbackOnly: Bool
    @ObservationIgnored private var server: ShareServer?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    init(root: URL, loopbackOnly: Bool = false) {
        store = ShareStore(root: root); self.loopbackOnly = loopbackOnly
    }

    func share(for item: UUID) -> Share? { shares.first { $0.itemID == item } }

    /// Po spuštění obnoví odkazy, které uživatel dřív vytvořil a ještě platí.
    func resume() async { await refresh() }

    func create(item: UUID, title: String, kind: Share.Kind, lifetime: Lifetime, allowsComments: Bool, file: () async throws -> URL) async throws {
        guard !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        let url = try await file()
        do {
            _ = try await store.create(itemID: item, title: title, kind: kind, file: url, lifetime: lifetime.rawValue, allowsComments: allowsComments)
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

    /// Obnovení jdou po jednom, jinak by se mohly spustit dva servery.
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
        if shares.isEmpty {
            server?.stop(); server = nil; port = nil; problem = nil
            return
        }
        if server == nil { await startServer() }
        if let next = shares.map(\.expiresAt).min() {
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 0.5)))
                if !Task.isCancelled { await self?.refresh() }
            }
        }
    }

    private func startServer() async {
        // Stálý port drží dřívější odkazy v platnosti; obsazený nahradí některý z dalších.
        for candidate in loopbackOnly ? (0..<5).map({ _ in UInt16.random(in: 50_000...60_000) }) : (0..<5).map({ ShareServer.preferredPort + $0 }) {
            let server = ShareServer(store: store, loopbackOnly: loopbackOnly, onFailure: { [weak self] in Task { @MainActor in await self?.restart(after: candidate) } },
                                     onComment: { [weak self] in Task { @MainActor in await self?.refresh() } })
            if let port = try? await server.start(port: candidate) {
                self.server = server; self.port = port; problem = nil
                return
            }
        }
        problem = "Sdílení se nepodařilo spustit. Zkontrolujte nastavení sítě a\u{A0}zkuste odkaz vytvořit znovu."
    }

    /// Server přestal běžet sám, třeba po uspání Macu.
    private func restart(after failed: UInt16) async {
        guard port == failed, server != nil else { return }
        server?.stop(); server = nil; port = nil
        try? await Task.sleep(for: .seconds(1))
        await refresh()
    }

    func stop() { expiry?.cancel(); server?.stop(); server = nil }

    func link(_ share: Share) -> String? {
        guard let port, let address = loopbackOnly ? "127.0.0.1" : Self.localAddress() else { return nil }
        return "http://\(address):\(port)/s/\(share.token)"
    }

    /// Adresa Macu ve Wi-Fi nebo kabelové síti. Název počítače se nepoužívá, prozrazoval by jméno majitele.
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
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    private var sharing: Sharing { model.sharing }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sdílet").font(.system(size: 28, weight: .light)).accessibilityAddTraits(.isHeader)
                Text(item.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.white.opacity(0.75))
                Spacer()
                Button("Zavřít") { dismiss() }.buttonStyle(GlassButtonStyle()).keyboardShortcut(.cancelAction)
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
            Text("Odkaz otevře kdokoli ve stejné síti, komu ho pošlete. Funguje, dokud je tento Mac zapnutý a\u{A0}Záběr běží. Přenos není šifrovaný, citlivé věci proto takhle neposílejte.")
                .foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            Picker("Platnost", selection: $lifetime) { ForEach(Sharing.Lifetime.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            Toggle("Povolit komentáře", isOn: $allowsComments)
            HStack(spacing: 12) {
                Button("Vytvořit odkaz") { Task { await model.share(item, lifetime: lifetime, allowsComments: allowsComments) } }
                    .buttonStyle(GlossyButtonStyle()).disabled(sharing.isPreparing)
                if sharing.isPreparing { ProgressView().controlSize(.small); Text(item.duration == nil ? "Připravuje se…" : "Připravuje se video…").foregroundStyle(.white.opacity(0.8)) }
            }
        }
    }

    @ViewBuilder private func active(_ share: Share) -> some View {
        if let link = sharing.link(share) {
            HStack(spacing: 10) {
                Text(link).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                    .background(Palette.well, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.edge))
                Button(copied ? "Zkopírováno" : "Kopírovat odkaz") {
                    Exporter.copy(text: link)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
                .buttonStyle(GlossyButtonStyle())
            }
        } else {
            Label(sharing.problem ?? "Mac teď není v\u{A0}žádné místní síti. Připojte ho k\u{A0}Wi-Fi a\u{A0}odkaz se objeví.", systemImage: "wifi.exclamationmark").fixedSize(horizontal: false, vertical: true)
        }
        Text("Platí do \(share.expiresAt.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "cs_CZ")))). Pozdější úpravy se do odkazu nepromítnou.")
            .monospacedDigit().foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        if share.allowsComments {
            VStack(alignment: .leading, spacing: 8) {
                Text("Komentáře").font(.headline).accessibilityAddTraits(.isHeader)
                if share.comments.isEmpty {
                    Text("Zatím nikdo nic nenapsal.").foregroundStyle(.white.opacity(0.75))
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
        Button("Zrušit sdílení") { Task { await model.stopSharing(item) } }.buttonStyle(GlassButtonStyle()).help("Odkaz okamžitě přestane fungovat")
    }
}
