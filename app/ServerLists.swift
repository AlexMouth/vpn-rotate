import SwiftUI

// MARK: - Listes de serveurs

/// Liste nommée de serveurs (« Rapides », « Europe »…), pour choisir la rotation en un clic.
/// Contrairement à un profil, elle ne garde que des serveurs : ni rythme, ni mode, ni ordre.
struct ServerList: Codable, Equatable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var servers: [UUID]

    static let key = "serverLists"
    static let limit = 30
    static let nameLength = 40

    static func load() -> [ServerList] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ServerList].self, from: data) else { return [] }
        return Array(list.prefix(limit))
    }

    static func save(_ list: [ServerList]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    static func clean(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLength))
    }

    /// Serveurs de la liste encore présents, dans l'ordre de la rotation
    func members(_ library: Library) -> [Server] {
        let ids = Set(servers)
        return library.servers.filter { ids.contains($0.id) }
    }

    /// La rotation actuelle est exactement cette liste
    func matches(_ library: Library) -> Bool {
        let inside = Set(members(library).map(\.id))
        return !library.single && !inside.isEmpty && Set(library.servers.filter(\.enabled).map(\.id)) == inside
    }
}

extension Model {
    /// Crée une liste ; une liste du même nom est remplacée. Rend faux si rien n'est créé.
    @discardableResult
    func saveList(named raw: String, servers: [UUID]) -> Bool {
        let name = ServerList.clean(raw)
        guard !name.isEmpty else { return false }
        if let index = serverLists.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            serverLists[index].name = name
            serverLists[index].servers = servers
        } else if serverLists.count < ServerList.limit {
            serverLists.append(ServerList(name: name, servers: servers))
        } else {
            message = String(localized: "\(ServerList.limit) listes au maximum.")
            return false
        }
        return true
    }

    func renameList(_ list: ServerList, to raw: String) {
        let name = ServerList.clean(raw)
        guard !name.isEmpty, let index = serverLists.firstIndex(where: { $0.id == list.id }),
              !serverLists.contains(where: { $0.id != list.id && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { return }
        serverLists[index].name = name
    }

    func deleteList(_ list: ServerList) { serverLists.removeAll { $0.id == list.id } }

    /// Ajoute ou retire un serveur d'une liste
    func toggle(_ server: Server, in list: ServerList) {
        guard let index = serverLists.firstIndex(where: { $0.id == list.id }) else { return }
        if serverLists[index].servers.contains(server.id) {
            serverLists[index].servers.removeAll { $0 == server.id }
        } else {
            serverLists[index].servers.append(server.id)
        }
    }

    /// Fait tourner sur cette liste seulement, et l'applique tout de suite si le VPN tourne
    func useList(_ list: ServerList) {
        guard !busy else { return }
        let members = list.members(library)
        guard members.count >= 2 else {
            message = String(localized: "La liste « \(list.name) » a moins de 2 serveurs encore dans l'app.")
            return
        }
        useServers(members)
    }

    /// Fait tourner sur ces serveurs seulement, et l'applique tout de suite si le VPN tourne
    func useServers(_ servers: [Server]) {
        guard !busy, servers.count >= 2 else { return }
        var new = library
        new.setRotation(servers, .only)
        new.single = false
        guard new != library else { return }
        library = new
        keepUntil = nil
        if installed && canApply { apply() }
    }
}

/// Sous-menu « Liste » de la barre des menus
struct ServerListChoices: View {
    @ObservedObject var model: Model

    var body: some View {
        ForEach(model.serverLists) { list in
            let count = list.members(model.library).count
            Toggle("\(list.name) (\(count))", isOn: Binding(get: { list.matches(model.library) },
                                                          set: { _ in model.useList(list) }))
                .disabled(count < 2)
        }
    }
}

/// Fenêtre « Mes listes » : renommer, utiliser, supprimer
struct ServerListsSheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @StateObject private var removal = Box<ServerList?>(nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconBadge(symbol: "list.bullet.rectangle.fill", color: Theme.action)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mes listes").font(.title3.weight(.semibold))
                    Text("Des groupes de serveurs à vous. Choisissez-en une pour faire tourner le VPN seulement sur ses serveurs.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            Divider()
            if model.serverLists.isEmpty {
                ContentUnavailableView {
                    Label("Aucune liste", systemImage: "list.bullet.rectangle")
                } description: {
                    Text("Dans la page Serveurs, choisissez des filtres puis « Garder comme liste ». Ou ouvrez le menu « … » d'un serveur, puis « Listes ».")
                }
                .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.serverLists) { list in row(list) }
                        .onMove { model.serverLists.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text("Glissez les lignes pour changer l'ordre. Rien ne change dans la rotation avant « Utiliser ».")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("OK") { dismiss() }.buttonStyle(SoftStyle(prominent: true)).keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 440)
        .confirmationDialog("Supprimer la liste « \(removal.value?.name ?? "") » ?",
                            isPresented: Binding(get: { removal.value != nil }, set: { if !$0 { removal.value = nil } }),
                            presenting: removal.value) { list in
            Button("Supprimer", role: .destructive) { model.deleteList(list) }
        } message: { _ in
            Text("Seule la liste disparaît : ses serveurs restent dans l'app.")
        }
    }

    private func row(_ list: ServerList) -> some View {
        let members = list.members(model.library)
        let active = list.matches(model.library)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Nom", text: Binding(get: { list.name }, set: { model.renameList(list, to: $0) }))
                    .textFieldStyle(.plain).font(.body.weight(.medium))
                Text(members.isEmpty ? String(localized: "Aucun serveur")
                     : members.prefix(4).map(\.name).joined(separator: ", ") + (members.count > 4 ? "…" : ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("\(members.count)").monospacedDigit().foregroundStyle(.secondary)
                .accessibilityLabel("\(members.count) serveurs")
            if active {
                Label("En cours", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly)
                    .foregroundStyle(.green).help("La rotation utilise cette liste")
            } else {
                Button("Utiliser") { model.useList(list) }
                    .disabled(members.count < 2 || model.busy)
                    .help(members.count < 2 ? "Il faut au moins 2 serveurs" : "Faire tourner le VPN seulement sur ces serveurs")
            }
            Button { removal.value = list } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Supprimer la liste")
                .accessibilityLabel("Supprimer la liste \(list.name)")
        }
        .padding(.vertical, 4)
    }
}

/// Demande le nom d'une nouvelle liste
struct NewListPrompt: ViewModifier {
    @ObservedObject var servers: Box<[UUID]?>
    @ObservedObject var text: Box<String>
    let save: ([UUID], String) -> Void

    func body(content: Content) -> some View {
        content.alert("Nouvelle liste", isPresented: Binding(get: { servers.value != nil },
                                                            set: { if !$0 { servers.value = nil } })) {
            TextField("Nom de la liste", text: $text.value)
            Button("Créer") {
                if let chosen = servers.value { save(chosen, text.value) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("\(servers.value?.count ?? 0) serveurs. Une liste du même nom est remplacée.")
        }
    }
}
