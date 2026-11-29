import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Picking an application, used both for what a scene claims and for what a
/// key opens. One list, so the two never drift apart.
struct AppPickerPopover: View {
    @StateObject private var installed = Installed.shared
    @State private var search = ""
    @State private var pickerError: String?
    /// Bundle IDs already chosen, shown ticked.
    var chosen: Set<String> = []
    let onPick: (Installed.App) -> Void

    private var matches: [Installed.App] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return installed.apps }
        return installed.apps.filter {
            $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(T("action.app.choose"), text: $search)
                    .textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .chip()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(matches) { app in
                        Button {
                            onPick(app)
                        } label: {
                            HStack(spacing: 9) {
                                Image(nsImage: installed.icon(for: app))
                                    .resizable()
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(app.name).lineLimit(1)
                                    Text(app.bundleID)
                                        .font(.appCaption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if chosen.contains(app.bundleID) {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            Button(action: browseForApplication) {
                Label(T("app.picker.browse"), systemImage: "folder")
                    .font(.appCallout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.pult)

            if installed.apps.isEmpty {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 340, height: 400)
        .task { installed.load() }
        .alert(T("app.picker.error.title"), isPresented: Binding(
            get: { pickerError != nil },
            set: { if !$0 { pickerError = nil } }
        )) {
            Button(T("cancel"), role: .cancel) { pickerError = nil }
        } message: {
            Text(pickerError ?? "")
        }
    }

    private func browseForApplication() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.applicationBundle, .aliasFile]
        panel.message = T("app.picker.browse.message")
        let steamLibrary = URL(fileURLWithPath: NSHomeDirectory())
            .appending(
                path: "Library/Application Support/Steam/steamapps/common",
                directoryHint: .isDirectory
            )
        if FileManager.default.fileExists(atPath: steamLibrary.path) {
            panel.directoryURL = steamLibrary
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            onPick(try installed.add(url))
        } catch InstalledError.notApplication {
            pickerError = T("app.picker.invalid")
        } catch {
            pickerError = error.localizedDescription
        }
    }
}

/// Height shared by the application chips and the button that adds one, so the
/// row reads as one row.
let chipHeight: CGFloat = 26

/// An application shown as itself: its icon and its name, with the bundle ID
/// kept for the tooltip. A row of reverse-DNS strings tells you nothing.
struct AppChip: View {
    @EnvironmentObject private var state: AppState
    @StateObject private var installed = Installed.shared
    let bundleID: String
    var onRemove: (() -> Void)?

    private var app: Installed.App? {
        installed.apps.first { $0.bundleID == bundleID }
    }

    private var name: String {
        app?.name ?? state.name(ofApp: bundleID)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let app {
                Image(nsImage: installed.icon(for: app))
                    .resizable()
                    .frame(width: 16, height: 16)
            } else if let icon = state.runningIcons[bundleID] {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "app.dashed")
                    .font(.appCaption)
                    .foregroundStyle(.tertiary)
            }

            Text(name).font(.appCallout).lineLimit(1)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.app(9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: chipHeight)
        .chip()
        .help(bundleID)
        .task { installed.load() }
    }
}
