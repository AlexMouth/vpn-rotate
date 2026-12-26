import SwiftUI

/// Liste des serveurs : lecture, enregistrement, ajout, doublons, retrait et annulation
extension Model {
    func read(_ name: String) -> Library? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(Library.self, from: data)
    }

    func write(_ value: Library, to name: String) {
        do {
            try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            message = String(localized: "Enregistrement impossible : \(error.localizedDescription)")
        }
    }

    func save() {
        guard libraryWritable else {
            message = String(localized: "Modification non enregistrée : la liste de serveurs n'a pas pu être lue. Quittez puis rouvrez l'application.")
            return
        }
        write(library, to: "library.json")
    }

    /// Lit l'empreinte des serveurs nouveaux et oublie celle des serveurs retirés
    func syncPeers() {
        let ids = Set(library.servers.map(\.id))
        peers = peers.filter { ids.contains($0.key) }
        for server in library.servers where peers[server.id] == nil {
            let file = folder.appendingPathComponent(server.file)
            peers[server.id] = ServerTraits.peer(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    /// Serveurs en double, chacun avec celui qui est gardé (en favori, sinon coché, sinon le premier)
    var duplicates: [UUID: Server] {
        var groups: [String: [Server]] = [:]
        for server in library.servers {
            guard let peer = peers[server.id], !peer.isEmpty else { continue }
            groups[peer, default: []].append(server)
        }
        var result: [UUID: Server] = [:]
        for group in groups.values where group.count > 1 {
            let kept = group.first(where: \.favorite) ?? group.first(where: \.enabled) ?? group[0]
            for server in group where server.id != kept.id { result[server.id] = kept }
        }
        return result
    }

    /// Retire les doublons, en gardant un exemplaire de chaque serveur
    func removeDuplicates() {
        let extra = Set(duplicates.keys)
        remove(library.servers.filter { extra.contains($0.id) })
    }

    /// Fournisseur et type des serveurs ajoutés avant cette fonction, lus dans leur copie du .conf
    static func describe(_ library: inout Library, in folder: URL) {
        for index in library.servers.indices
        where library.servers[index].provider == nil || library.servers[index].kinds == nil {
            let file = folder.appendingPathComponent(library.servers[index].file)
            library.servers[index].describe(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    /// Devine de nouveau le fournisseur et le type d'un serveur, après un choix à la main
    func redescribe(_ id: UUID) {
        guard let index = library.servers.firstIndex(where: { $0.id == id }) else { return }
        var server = library.servers[index]
        server.provider = nil
        server.kinds = nil
        let file = folder.appendingPathComponent(server.file)
        server.describe(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        library.servers[index] = server
    }

    func add(_ urls: [URL]) {
        var rejected: [String] = [], twins: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "\t", with: " ")
            guard url.pathExtension.lowercased() == "conf",
                  let text = try? String(contentsOf: url, encoding: .utf8), Self.validConfig(text)
            else {
                rejected.append(url.lastPathComponent)
                continue
            }
            // Même serveur qu'un autre déjà dans la liste : pas ajouté une deuxième fois
            let peer = ServerTraits.peer(config: text)
            if !peer.isEmpty, let twin = library.servers.first(where: { peers[$0.id] == peer }) {
                twins.append(String(localized: "\(name) (comme \(twin.name))"))
                continue
            }
            var server = Server(name: name)
            server.describe(config: text)
            let target = folder.appendingPathComponent(server.file)
            if FileManager.default.createFile(atPath: target.path, contents: Data(text.utf8),
                                              attributes: [.posixPermissions: 0o600]) {
                library.servers.append(server)
            } else {
                rejected.append(url.lastPathComponent)
            }
        }
        var notes: [String] = []
        if !rejected.isEmpty { notes.append(String(localized: "Fichiers refusés : \(rejected.joined(separator: ", "))")) }
        if !twins.isEmpty { notes.append(String(localized: "Déjà dans la liste : \(twins.joined(separator: ", "))")) }
        message = notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    /// Fichier WireGuard acceptable : sans commande à lancer, car le service tourne en administrateur
    nonisolated static func validConfig(_ text: String) -> Bool {
        text.contains("[Interface]") && text.contains("[Peer]")
            && text.range(of: "(?im)^\\s*(pre|post)(up|down)\\s*=", options: .regularExpression) == nil
    }

    /// Retire des serveurs en une fois ; « Annuler » les remet tous
    func remove(_ servers: [Server]) {
        let ids = Set(servers.map(\.id))
        let items = library.servers.enumerated().filter { ids.contains($0.element.id) }.map { index, server in
            Removal.Item(server: server, index: index,
                         config: try? Data(contentsOf: folder.appendingPathComponent(server.file)),
                         latency: latencies[server.id], record: records[server.id], failures: failures[server.id])
        }
        guard !items.isEmpty else { return }
        let removed = Removal(items: items, latencyDate: latencyDate, kept: Set(library.servers.map(\.id)).subtracting(ids))
        library.servers.removeAll { ids.contains($0.id) }
        for item in items {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.server.file))
            latencies[item.server.id] = nil
        }
        if latencies.isEmpty { latencyDate = nil }
        removal = removed
        DispatchQueue.main.asyncAfter(deadline: .now() + Removal.delay) { [weak self] in
            // Un retrait plus récent a son propre délai
            if self?.removal?.id == removed.id { self?.removal = nil }
        }
    }

    /// Remet les derniers serveurs retirés, à leur place et avec leurs mesures
    func undoRemoval() {
        guard var removed = removal else { return }
        // Même fichier ajouté de nouveau entre-temps : le remettre ferait un doublon
        let added = Set(library.servers.filter { !removed.kept.contains($0.id) }.compactMap { peers[$0.id] })
        removed.items.removeAll { item in
            guard let config = item.config else { return false }
            let peer = ServerTraits.peer(config: String(decoding: config, as: UTF8.self))
            return !peer.isEmpty && added.contains(peer)
        }
        // Fichiers d'abord : sans eux, les serveurs remis ne marcheraient pas
        for item in removed.items {
            guard let config = item.config else { continue }
            do {
                try PrivateFile.write(config, to: folder.appendingPathComponent(item.server.file))
            } catch {
                message = String(localized: "Annulation impossible : le fichier de \(item.server.name) n'a pas pu être écrit.")
                return
            }
        }
        removal = nil
        library.servers = removed.restored(in: library.servers)
        for item in removed.items {
            let id = item.server.id
            if let latency = item.latency { latencies[id] = latency }
            if let record = item.record { records[id] = record }
            if let failure = item.failures { failures[id] = failure }
        }
        if latencyDate == nil, !latencies.isEmpty { latencyDate = removed.latencyDate }
        ServerRecord.save(records)
        ServerFailures.save(failures)
    }
}
