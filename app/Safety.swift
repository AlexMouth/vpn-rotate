import Foundation

/// Réglages, liste des serveurs et leurs fichiers .conf (avec leurs clés)
struct Backup: Codable {
    var format = 1
    var date = Date()
    var library: Library
    var configs: [String: String]
    var preferences: [String: Bool]
    /// Ajoutés en 2.19 : absents des sauvegardes plus anciennes
    var numbers: [String: Int]?
    var lists: [String: [String]]?
    /// Ajouté en 2.26
    var profiles: [Profile]?
    /// Ajouté en 2.36
    var serverLists: [ServerList]?

    static func read(_ url: URL) -> Backup? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let backup = try? decoder.decode(Backup.self, from: data), backup.format == 1 else { return nil }
        return backup
    }

    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // Contient les clés des serveurs : lisible seulement par vous
        try PrivateFile.write(encoder.encode(self), to: url)
    }
}

/// Fichier lisible seulement par vous, remplacé d'un coup : jamais à moitié écrit
enum PrivateFile {
    static func write(_ data: Data, to url: URL) throws {
        let draft = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(draft.path, url.path) == 0 else {
            let reason = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: draft)
            throw reason
        }
    }
}

/// Lecture prudente de la liste de serveurs, et une sauvegarde automatique par jour
struct LibraryStore {
    enum Loaded {
        case ready(Library)
        /// Première ouverture : ni liste, ni sauvegarde
        case new
        /// Liste absente ou abîmée, remplacée par la dernière sauvegarde automatique
        case recovered(Library, Date)
        /// Liste abîmée, mise de côté, sans sauvegarde pour la remplacer
        case lost(copy: String)
        /// Fichier présent mais impossible à lire ou à copier : ne rien écrire par-dessus
        case locked
    }

    static let kept = 7
    let folder: URL
    var file: URL { folder.appendingPathComponent("library.json") }
    var backupFolder: URL { folder.appendingPathComponent("backups") }

    func load(now: Date = Date()) -> Loaded {
        let fm = FileManager.default
        var copy: String?
        if fm.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else { return .locked }
            if let library = try? JSONDecoder().decode(Library.self, from: data) { return .ready(library) }
            // Contenu abîmé : gardé à côté avant toute écriture
            let name = "library-illisible-\(Int(now.timeIntervalSince1970)).json"
            do { try PrivateFile.write(data, to: folder.appendingPathComponent(name)) } catch { return .locked }
            copy = name
        }
        for url in backups() {
            guard let backup = Backup.read(url) else { continue }
            var library = backup.library
            // Un fichier .conf encore présent est plus récent que celui de la sauvegarde
            library.servers = library.servers.filter { server in
                let target = folder.appendingPathComponent(server.file)
                if fm.fileExists(atPath: target.path) { return true }
                guard let text = backup.configs[server.id.uuidString], Model.validConfig(text) else { return false }
                return (try? PrivateFile.write(Data(text.utf8), to: target)) != nil
            }
            guard !library.servers.isEmpty else { continue }
            return .recovered(library, backup.date)
        }
        return copy.map { .lost(copy: $0) } ?? .new
    }

    /// Sauvegardes automatiques, la plus récente d'abord
    func backups() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: backupFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { Self.day(of: $0) != nil }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func backupURL(for date: Date) -> URL {
        backupFolder.appendingPathComponent(Self.format.string(from: date) + ".json")
    }

    /// Jour d'une sauvegarde automatique, d'après son nom (nil : autre fichier)
    static func day(of url: URL) -> Date? {
        guard url.pathExtension == "json" else { return nil }
        return format.date(from: url.deletingPathExtension().lastPathComponent)
    }

    /// Écrit la sauvegarde du jour et ne garde que les dernières
    func save(_ backup: Backup, now: Date = Date()) throws {
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try backup.write(to: backupURL(for: now))
        for old in backups().dropFirst(Self.kept) { try? FileManager.default.removeItem(at: old) }
    }

    private static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        format.isLenient = false
        return format
    }()
}

/// Serveurs retirés ensemble, gardés en mémoire quelques minutes pour pouvoir annuler
struct Removal {
    struct Item {
        var server: Server
        /// Place dans la liste avant le retrait
        var index: Int
        /// Contenu du .conf (nil : fichier déjà absent)
        var config: Data?
        var latency: Latency?
        var record: ServerRecord?
        var failures: ServerFailures?
    }
    static let delay: TimeInterval = 300
    let id = UUID()
    /// Dans l'ordre de la liste
    var items: [Item]
    var latencyDate: Date?
    /// Serveurs restés dans la liste
    var kept: Set<UUID> = []

    var text: String {
        items.count == 1 ? String(localized: "« \(items[0].server.name) » retiré.")
            : String(localized: "\(items.count) serveurs retirés.")
    }

    /// La liste avec ces serveurs remis à leur place
    func restored(in servers: [Server]) -> [Server] {
        var result = servers
        for item in items where !result.contains(where: { $0.id == item.server.id }) {
            result.insert(item.server, at: min(item.index, result.count))
        }
        return result
    }
}
