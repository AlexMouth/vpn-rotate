import AppKit
import CryptoKit
import Foundation
import SwiftUI

/// Dernière version publiée dans les Releases GitHub du projet
struct Release: Equatable {
    let version: String
    let notes: String
    let page: URL
    let download: URL
    /// Signature de l'archive par l'auteur (nil : version publiée sans signature, refusée)
    let signature: URL?
}

/// Mise à jour depuis GitHub : recherche, téléchargement, remplacement de l'application, relance
@MainActor
final class Updater: ObservableObject {
    enum Phase: Equatable {
        case idle, checking, upToDate
        case available(Release)
        case installing(Release, String)
        case failed(String)
    }

    static let autoKey = "autoCheckUpdates"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let api = URL(string: "https://api.github.com/repos/AlexMouth/vpn-rotate/releases/latest")!
    private static let assetName = "VPN-Rotate.zip"
    /// Clé publique de l'auteur : la clé privée correspondante ne quitte pas son Mac (tools/sign.swift)
    nonisolated static let authorKey = "MhoZMLaC95y351/ynLm3Gufmgr2CUoG5yB0aQtALLRs="

    @Published private(set) var phase = Phase.idle
    let current: String
    private let app: URL

    init(current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
         app: URL = Bundle.main.bundleURL) {
        self.current = current
        self.app = app
        Task { await checkPeriodically() }
    }

    var available: Release? {
        if case .available(let release) = phase { return release }
        return nil
    }

    var busy: Bool {
        switch phase {
        case .checking, .installing: true
        default: false
        }
    }

    /// Une recherche discrète au plus par jour, tant que l'application est ouverte
    private func checkPeriodically() async {
        while !Task.isCancelled {
            let enabled = UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true
            let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
            if enabled, Date().timeIntervalSince(last) > 86_400, !busy, available == nil {
                await check(quietly: true)
            }
            try? await Task.sleep(for: .seconds(3_600))
        }
    }

    /// `quietly` : une erreur réseau ne s'affiche pas (recherche automatique)
    func check(quietly: Bool = false) async {
        guard !busy else { return }
        let before = phase
        phase = .checking
        do {
            let release = try await Self.latest()
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            phase = Self.isNewer(release.version, than: current) ? .available(release) : .upToDate
        } catch {
            phase = quietly ? before : .failed(String(localized: "Recherche impossible : \(error.localizedDescription)"))
        }
    }

    private static func latest() async throws -> Release {
        var request = URLRequest(url: api, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VPN-Rotate", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 404: throw UpdateError(String(localized: "aucune version publique trouvée sur GitHub"))
        default: throw UpdateError(String(localized: "GitHub ne répond pas"))
        }

        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable { let tag_name: String; let body: String?; let html_url: URL; let assets: [Asset] }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let asset = payload.assets.first(where: { $0.name == assetName }) else {
            throw UpdateError(String(localized: "La dernière version ne contient pas \(assetName)"))
        }
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        return Release(version: version, notes: payload.body ?? "", page: payload.html_url,
                       download: asset.browser_download_url,
                       signature: payload.assets.first { $0.name == assetName + ".sig" }?.browser_download_url)
    }

    /// Compare "2.10" et "2.9" chiffre par chiffre
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Installation

    /// Télécharge, vérifie, remplace l'application puis relance la nouvelle version
    func install(_ release: Release) async {
        guard !busy else { return }
        let folder = app.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            phase = .failed(String(localized: "Impossible de remplacer l'application dans « \(folder.lastPathComponent) ». Téléchargez la nouvelle version depuis GitHub."))
            return
        }
        do {
            guard let signatureURL = release.signature else {
                throw UpdateError(String(localized: "cette version n'est pas signée par l'auteur"))
            }
            phase = .installing(release, String(localized: "Téléchargement…"))
            let (signature, answer) = try await URLSession.shared.data(from: signatureURL)
            guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError(String(localized: "Téléchargement refusé")) }
            let (zip, response) = try await URLSession.shared.download(from: release.download)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError(String(localized: "Téléchargement refusé")) }

            phase = .installing(release, String(localized: "Vérification…"))
            let app = self.app, expectedID = Bundle(url: app)?.bundleIdentifier ?? Bundle.main.bundleIdentifier ?? ""
            try await Task.detached {
                // Avant d'ouvrir l'archive : rien d'inconnu n'est décompressé
                guard Self.signed(try Data(contentsOf: zip), signature: signature) else {
                    throw UpdateError(String(localized: "la signature de l'auteur ne correspond pas, rien n'a été installé"))
                }
                let fresh = try Self.unpack(zip, near: app, expectedID: expectedID, version: release.version)
                try Self.replace(app, with: fresh)
            }.value

            phase = .installing(release, String(localized: "Redémarrage…"))
            relaunch()
        } catch {
            phase = .failed(String(localized: "Mise à jour impossible : \(error.localizedDescription)"))
        }
    }

    /// Vrai si l'auteur a signé exactement ce contenu (signature Ed25519 en base64)
    nonisolated static func signed(_ data: Data, signature: Data, key: String = authorKey) -> Bool {
        guard let rawKey = Data(base64Encoded: key),
              let author = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey),
              let raw = Data(base64Encoded: String(decoding: signature, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return author.isValidSignature(raw, for: data)
    }

    /// Décompresse l'archive à côté de l'application (même disque, pour un échange instantané)
    /// et vérifie qu'il s'agit bien de VPN Rotate, dans la version annoncée, à la signature intacte
    nonisolated static func unpack(_ zip: URL, near app: URL, expectedID: String, version: String) throws -> URL {
        let fm = FileManager.default
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        var verified = false
        defer { if !verified { try? fm.removeItem(at: work) } }
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path], String(localized: "Archive illisible"))
        guard let fresh = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else { throw UpdateError(String(localized: "Aucune application dans l'archive")) }
        let bundle = Bundle(url: fresh)
        guard bundle?.bundleIdentifier == expectedID else { throw UpdateError(String(localized: "L'archive ne contient pas VPN Rotate")) }
        guard bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateError(String(localized: "La version de l'archive ne correspond pas"))
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fresh.path], String(localized: "Signature de l'application invalide"))
        verified = true
        return fresh
    }

    /// Échange les deux applications d'un coup : l'ancienne n'est jamais à moitié remplacée
    nonisolated static func replace(_ app: URL, with fresh: URL) throws {
        _ = try FileManager.default.replaceItemAt(app, withItemAt: fresh)
        try? FileManager.default.removeItem(at: fresh.deletingLastPathComponent())
    }

    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    self.phase = .failed(String(localized: "Nouvelle version installée, mais relance impossible : \(error.localizedDescription). Rouvrez VPN Rotate."))
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String], _ failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError(failure) }
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// « Rechercher les mises à jour… » du menu VPN Rotate : la réponse s'affiche dans une petite fenêtre
struct UpdateCommand: View {
    @ObservedObject var updater: Updater

    var body: some View {
        Button("Rechercher les mises à jour…") { Task { await updater.checkFromMenu() } }
            .disabled(updater.busy)
    }
}

extension Updater {
    func checkFromMenu() async {
        guard !busy else { return }
        await check()
        if let release = available {
            let answer = await Self.ask(String(localized: "VPN Rotate \(release.version) est disponible"),
                                        String(localized: "Vous avez la version \(current). L'application se relance après l'installation."),
                                        buttons: [String(localized: "Installer et relancer"), String(localized: "Plus tard"),
                                                  String(localized: "Voir les nouveautés")])
            switch answer {
            case .alertFirstButtonReturn: await install(release)
            case .alertThirdButtonReturn: NSWorkspace.shared.open(release.page)
            default: break
            }
        } else if phase == .upToDate {
            _ = await Self.ask(String(localized: "VPN Rotate est à jour"),
                               String(localized: "La version \(current) est la plus récente."), buttons: ["OK"])
        }
        // Recherche ou installation ratée
        if case .failed(let message) = phase {
            _ = await Self.ask(String(localized: "Mises à jour"), message, buttons: ["OK"])
        }
    }

    /// Lancée par la boucle principale et non par la tâche en cours : le suivi du VPN continue pendant que la fenêtre attend
    private static func ask(_ title: String, _ text: String, buttons: [String]) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { done in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = title
                    alert.informativeText = text
                    buttons.forEach { alert.addButton(withTitle: $0) }
                    NSApp.activate(ignoringOtherApps: true)
                    done.resume(returning: alert.runModal())
                }
            }
        }
    }
}
