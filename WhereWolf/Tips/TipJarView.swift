import SwiftUI
import StoreKit

struct TipJarView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var store = TipStore.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                explanation
                tips
            }
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .tint(.blue)
        .navigationTitle("Tip Jar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task { await store.load() }
        .alert(item: $store.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
    }

    private var header: some View {
        DrawerHeader(title: "SoPat712", subtitle: "Creator of WhereWolf") {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "heart.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.blue)
                    .padding(14)
                    .glassCapsule()
                    .accessibilityHidden(true)
            }
        }
    }

    private var explanation: some View {
        Text("WhereWolf is based on [Overland](https://github.com/aaronpk/Overland-iOS), the open source app by Aaron Parecki (aaronpk). I keep building on it. If it's useful to you, a tip helps me keep working on it.")
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .drawerCard()
    }

    private var tips: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Leave a tip", systemImage: "gift")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("A one-time thank-you.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(TipProduct.names, id: \.self) { name in
                    tipButton(name)
                }
                if store.loading {
                    ProgressView("Loading tips…")
                        .frame(maxWidth: .infinity)
                } else if let message = store.loadMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry") { Task { await store.load() } }
                        .glassButtonStyle()
                }
            }
            .drawerCard()

            VStack(alignment: .leading, spacing: 12) {
                Button {
                    Task { await store.restore() }
                } label: {
                    Label("Restore Purchases", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .glassButtonStyle()
                .disabled(store.busy)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) { legalLinks }
                    VStack(alignment: .leading, spacing: 12) { legalLinks }
                }
                .font(.footnote)
            }
            .padding(.horizontal, 20)
        }
    }

    private func tipButton(_ name: String) -> some View {
        let product = store.products[TipProduct.id(name)]
        return Button {
            guard let product else { return }
            Task { await store.purchase(product) }
        } label: {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    Text(product?.displayPrice ?? "Unavailable").font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
            } else {
                HStack {
                    Text(name).font(.body.weight(.medium))
                    Spacer(minLength: 12)
                    Text(product?.displayPrice ?? "—").font(.headline.monospacedDigit())
                }
                .padding(.vertical, 6)
            }
        }
        .glassButtonStyle()
        .disabled(product == nil || store.busy)
        .accessibilityLabel("\(name), \(product?.displayPrice ?? "Unavailable"), one-time tip")
    }

    private var legalLinks: some View {
        Group {
            Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            Link("Privacy Policy", destination: WhereWolfLinks.privacy)
        }
    }
}
