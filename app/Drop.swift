import SwiftUI
import UniformTypeIdentifiers

/// Ajout de serveurs par glisser-déposer : fichiers .conf, archives .zip et dossiers
enum ServerFiles {
    /// Types acceptés par le bouton d'ajout
    static var types: [UTType] { [UTType(filenameExtension: "conf") ?? .data, .zip, .folder] }
    /// Au-delà, l'archive n'est pas ouverte : des fichiers .conf pèsent quelques kilo-octets
    static let maxZip = 50_000_000
    static let maxFiles = 500

    /// Remplace chaque archive et chaque dossier par les fichiers .conf qu'il contient.
    /// Les archives sont ouvertes dans un dossier temporaire, rendu par `cleanup`.
    static func expand(_ urls: [URL]) -> (files: [URL], cleanup: [URL]) {
        var files: [URL] = [], cleanup: [URL] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            if isFolder.boolValue {
                files += confs(in: url)
            } else if url.pathExtension.lowercased() == "zip" {
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxZip,
                      let folder = unzip(url) else {
                    files.append(url)  // refusé plus loin, avec son nom
                    continue
                }
                cleanup.append(folder)
                let found = confs(in: folder)
                files += found.isEmpty ? [url] : found
            } else {
                files.append(url)
            }
        }
        return (Array(files.prefix(maxFiles)), cleanup)
    }

    /// Fichiers .conf d'un dossier et de ses sous-dossiers, sans les fichiers cachés (dont ceux de macOS dans les archives)
    private static func confs(in folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "conf" {
            if url.pathComponents.contains("__MACOSX") { continue }
            found.append(url)
            if found.count >= maxFiles { break }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private static func unzip(_ zip: URL) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("VPNRotate-\(UUID().uuidString)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, folder.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return folder
    }
}

extension Model {
    /// Comme `add`, mais accepte aussi les archives .zip et les dossiers
    func addFiles(_ urls: [URL]) {
        let (files, cleanup) = ServerFiles.expand(urls)
        defer { cleanup.forEach { try? FileManager.default.removeItem(at: $0) } }
        add(files)
    }
}

/// Cadre affiché pendant qu'on survole la fenêtre avec des fichiers
struct DropHint: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.25))
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square.fill")
                    .font(.system(size: 38)).foregroundStyle(Theme.accent)
                Text("Déposez vos fichiers pour ajouter des serveurs").font(.title3.weight(.semibold))
                Text("Fichiers .conf WireGuard, archive .zip ou dossier")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 36).padding(.vertical, 28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
