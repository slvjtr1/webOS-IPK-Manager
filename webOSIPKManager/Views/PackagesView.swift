import SwiftUI
import UniformTypeIdentifiers

struct PackagesView: View {
    @Environment(AppStore.self) private var store
    @State private var showImporter = false
    @State private var installTarget: IPKPackage?
    @State private var errorMessage: String?

    private let ipkTypes: [UTType] = {
        var types: [UTType] = [.data, .archive, .item]
        if let ipk = UTType(filenameExtension: "ipk") {
            types.insert(ipk, at: 0)
        }
        return types
    }()

    var body: some View {
        NavigationStack {
            List {
                if store.packages.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No IPK Packages", systemImage: "shippingbox")
                        } description: {
                            Text("Import one or more .ipk files from the Files app. Package metadata (ID, version, size) is parsed locally on your iPhone.")
                        } actions: {
                            Button("Import .ipk") { showImporter = true }
                                .buttonStyle(.borderedProminent)
                        }
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section("Imported Packages (\(store.packages.count))") {
                        ForEach(store.packages) { pkg in
                            packageRow(pkg)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        store.deletePackage(pkg)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .navigationTitle("Packages")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import", systemImage: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: ipkTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    for url in urls {
                        do {
                            _ = try store.importIPK(from: url)
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                case .failure(let err):
                    errorMessage = err.localizedDescription
                }
            }
            .sheet(item: $installTarget) { pkg in
                InstallSheet(package: pkg)
            }
            .alert("Import Error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func packageRow(_ pkg: IPKPackage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AppTheme.accentSoft)
                        .frame(width: 44, height: 44)
                    Image(systemName: "shippingbox.fill")
                        .foregroundStyle(AppTheme.accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(pkg.displayName)
                        .font(.headline)
                        .lineLimit(1)

                    if let pkgId = pkg.packageId {
                        Text(pkgId)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        if let v = pkg.version { badge("v\(v)") }
                        if let arch = pkg.architecture { badge(arch) }
                        badge(pkg.formattedSize)
                        statusPill(pkg.lastStatus)
                    }
                }
            }

            if let warn = pkg.parseWarning {
                Text(warn)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            HStack {
                if let tvName = pkg.lastInstalledTVName, pkg.lastStatus == .installed {
                    Text("Last installed on \(tvName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    installTarget = pkg
                } label: {
                    Label("Install on TV", systemImage: "arrow.up.to.line.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func statusPill(_ status: PackageInstallBadge) -> some View {
        let color: Color = {
            switch status {
            case .ready:     return .secondary
            case .installed: return .green
            case .failed:    return .red
            }
        }()
        return Text(status.rawValue)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}
