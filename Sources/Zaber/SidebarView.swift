import SwiftUI
import ZaberCore

/// Four tasks and Settings.
struct SidebarView: View {
    static let width: CGFloat = 186
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            ForEach(LibrarySection.allCases) { section in
                row(section.title, symbol: section.symbol, selected: model.section == section) { model.section = section }
            }
            Spacer(minLength: 12)
            if !model.sharing.shares.isEmpty {
                row(L("Shared: \(model.sharing.shares.count)"), symbol: "link", selected: model.section == .all && model.filter == .shared) { model.section = .all; model.query = ""; model.filter = .shared }
            }
            row(L("Settings"), symbol: "gearshape.fill", selected: false) { model.openSettings() }
        }
        .padding(.horizontal, 12).padding(.top, 14).padding(.bottom, 14)
        .frame(width: Self.width)
    }

    private func row(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 22)
                    .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(selected ? 0.85 : 0.6)], startPoint: .top, endPoint: .bottom))
                Text(title).lineLimit(1).foregroundStyle(.white.opacity(selected ? 1 : 0.78))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background { if selected { Color.clear.glass(10) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
