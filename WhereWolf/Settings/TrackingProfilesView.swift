import SwiftUI
import UniformTypeIdentifiers

struct TrackingProfilesView: View {
    @State private var bridge = GLManagerBridge.shared
    @State private var naming: ProfileKind?
    @State private var name = ""
    @State private var importing = false

    var body: some View {
        Form {
            ForEach(ProfileKind.allCases) { kind in
                Section {
                    let inUse = bridge.profileInUse(kind)?.id
                    ForEach(bridge.profiles.filter { $0.kind == kind }) { profile in
                        NavigationLink { TrackingProfileView(id: profile.id) } label: {
                            LabeledContent(profile.name, value: profile.id == inUse ? "In Use" : "")
                        }
                    }
                    Button(kind == .tracking ? "Save Current Tracking Settings…" : "Save Current Trip Settings…") {
                        name = ""
                        naming = kind
                    }
                    .disabled(bridge.profiles.count >= GLManagerBridge.profileLimit)
                } header: {
                    if kind == .tracking { SettingsSectionHeader(title: kind.title, topic: .profiles) } else { Text(kind.title) }
                } footer: {
                    Text(kind == .tracking
                         ? "Holds everything in Tracking & Accuracy. Choose one under Usage Preset."
                         : "Holds a trip’s accuracy, filters, indicator, pausing and screen lock. Choose one in Trips.")
                }
                .settingsRowBackground()
            }
            Section {
                Button("Import Profile…") { importing = true }
            }
            .settingsRowBackground()
        }
        .settingsFormStyle()
        .navigationTitle("Saved Profiles")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { bridge.refresh() }
        .alert("Name This Profile", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { kind in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { bridge.saveCurrentSettings(as: name, kind: kind) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.wherewolfProfile, .overlandProfile, .json]) { result in
            if case .success(let url) = result { ProfileImporter.open(url) }
        }
    }
}

extension UTType {
    static let wherewolfProfile = UTType(exportedAs: "me.joshpatra.wherewolf.profile", conformingTo: .json)
    static let overlandProfile = UTType(importedAs: "com.aaronpk.overland.profile", conformingTo: .json)
}

private struct TrackingProfileView: View {
    let id: String
    @State private var bridge = GLManagerBridge.shared
    @State private var name = ""
    @State private var confirmingReplace = false
    @State private var confirmingDelete = false
    @State private var file: URL?
    @FocusState private var editingName: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let profile = bridge.profiles.first(where: { $0.id == id }) {
                let live = bridge.liveSettings(profile.kind)
                let current = profile.settings.allSatisfy { live[$0.key] == $0.value }
                Section {
                    TextField("Name", text: $name)
                        .focused($editingName)
                        .submitLabel(.done)
                        .onChange(of: editingName) { _, editing in if !editing { rename() } }
                    Button(current ? "In Use" : "Use This Profile") { bridge.useProfile(profile) }
                        .disabled(current || !bridge.canUse(profile))
                } footer: {
                    if !current && !bridge.canUse(profile) { Text("Finish the current trip before using this profile.") }
                }
                .settingsRowBackground()
                Section("Settings") {
                    ForEach(profile.kind.fields.filter { profile.settings[$0.key] != nil }, id: \.key) { field in
                        LabeledContent(field.label, value: field.text(profile.settings[field.key] ?? 0))
                    }
                }
                .settingsRowBackground()
                Section {
                    if let file { ShareLink("Share Profile", item: file) }
                    Button("Replace with Current Settings") { confirmingReplace = true }.disabled(current)
                    Button("Delete Profile", role: .destructive) { confirmingDelete = true }
                }
                .settingsRowBackground()
                .onChange(of: profile, initial: true) { _, profile in file = try? ProfileTransfer.file(for: profile) }
                .alert("Replace “\(profile.name)”?", isPresented: $confirmingReplace) {
                    Button("Cancel", role: .cancel) {}
                    Button("Replace") {
                        bridge.updateProfile(id) { $0.settings = bridge.liveSettings(profile.kind) }
                    }
                } message: { Text("Its settings change to the ones WhereWolf uses now.") }
                .alert("Delete “\(profile.name)”?", isPresented: $confirmingDelete) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete", role: .destructive) {
                        dismiss()
                        bridge.profiles.removeAll { $0.id == id }
                    }
                } message: { Text("WhereWolf keeps the settings it uses now.") }
            }
        }
        .settingsFormStyle()
        .navigationTitle(bridge.profiles.first { $0.id == id }?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = bridge.profiles.first { $0.id == id }?.name ?? "" }
        .onDisappear { rename() }
    }

    private func rename() {
        guard let profile = bridge.profiles.first(where: { $0.id == id }) else { return }
        let wanted = TrackingProfile.cleanName(name)
        guard !wanted.isEmpty, wanted != profile.name else { name = profile.name; return }
        let unique = bridge.uniqueProfileName(wanted, kind: profile.kind, except: id)
        bridge.updateProfile(id) { $0.name = unique }
        name = unique
    }
}
