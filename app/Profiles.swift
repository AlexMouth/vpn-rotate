import SwiftUI

/// Profil : serveurs de la rotation (dans leur ordre), rythme et mode, à remettre en un clic.
/// Le blocage hors VPN n'en fait pas partie : une protection ne change pas sans qu'on le voie.
struct Profile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var servers: [UUID]
    var minutes: Int
    var random: Bool
    var single: Bool
    var singleServer: UUID?

    static let key = "profiles"
    static let limit = 20
    static let nameLength = 40

    init(name: String, library: Library) {
        self.name = name
        servers = library.servers.filter(\.enabled).map(\.id)
        minutes = library.minutes
        random = library.random
        single = library.single
        singleServer = library.singleServer
    }

    /// Les réglages actuels sont ceux de ce profil
    func matches(_ library: Library) -> Bool {
        guard library.single == single else { return false }
        if single { return library.singleServer == singleServer }
        return library.minutes == minutes && library.random == random
            && library.servers.filter(\.enabled).map(\.id) == servers.filter { id in library.servers.contains { $0.id == id } }
    }

    static func load() -> [Profile] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Profile].self, from: data) else { return [] }
        return Array(list.prefix(limit))
    }

    static func save(_ list: [Profile]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }

    static func clean(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLength))
    }
}

extension Model {
    /// Profil correspondant aux réglages actuels
    var currentProfile: Profile? { profiles.first { $0.matches(library) } }

    /// Enregistre les réglages actuels ; un profil du même nom est remplacé
    func saveProfile(named raw: String) {
        let name = Profile.clean(raw)
        guard !name.isEmpty else { return }
        var profile = Profile(name: name, library: library)
        if let index = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            profile.id = profiles[index].id
            profiles[index] = profile
        } else if profiles.count < Profile.limit {
            profiles.append(profile)
        } else {
            message = String(localized: "\(Profile.limit) profils au maximum.")
        }
    }

    func deleteProfile(_ profile: Profile) { profiles.removeAll { $0.id == profile.id } }

    /// Remet les réglages du profil, et les applique tout de suite si le VPN tourne
    func useProfile(_ profile: Profile) {
        guard !busy else { return }
        var new = library
        let known = Set(new.servers.map(\.id))
        let chosen = profile.servers.filter(known.contains)
        if profile.single {
            guard let server = profile.singleServer, known.contains(server) else {
                message = String(localized: "Le serveur du profil « \(profile.name) » n'est plus dans votre liste.")
                return
            }
            new.singleServer = server
        } else {
            guard chosen.count >= 2 else {
                message = String(localized: "Le profil « \(profile.name) » a moins de 2 serveurs encore dans votre liste.")
                return
            }
            // Les serveurs du profil d'abord, dans son ordre ; les autres ensuite, sans changer leur ordre
            let rank = Dictionary(uniqueKeysWithValues: chosen.enumerated().map { ($0.element, $0.offset) })
            new.servers = new.servers.enumerated().sorted { a, b in
                let (x, y) = (rank[a.element.id] ?? Int.max, rank[b.element.id] ?? Int.max)
                return x != y ? x < y : a.offset < b.offset
            }.map(\.element)
            for index in new.servers.indices { new.servers[index].enabled = rank[new.servers[index].id] != nil }
            new.minutes = profile.minutes
            new.random = profile.random
        }
        new.single = profile.single
        guard new != library else { return }
        library = new
        keepUntil = nil
        if installed && canApply { apply() }
    }
}

/// Liste des profils dans les réglages
struct ProfilesCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var newName = Box("")

    var body: some View {
        SettingsCard(symbol: "person.crop.rectangle.stack.fill", color: .pink, title: "Profils",
                     subtitle: "Maison, Travail, Streaming… Chaque profil garde ses serveurs, leur ordre, le rythme et le mode. Passez de l'un à l'autre ici ou depuis la barre des menus.") {
            ForEach(model.profiles) { profile in
                HStack {
                    Image(systemName: profile.matches(model.library) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(profile.matches(model.library) ? Color.green : Color.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                        Text(detail(profile)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Utiliser") { model.useProfile(profile) }
                        .disabled(model.busy || profile.matches(model.library))
                    Button(role: .destructive) { model.deleteProfile(profile) } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Supprimer ce profil (vos serveurs ne bougent pas)")
                    .accessibilityLabel("Supprimer le profil \(profile.name)")
                }
                Divider()
            }
            HStack {
                TextField("Nom du profil", text: $newName.value)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Enregistrer les réglages actuels", action: save)
                    .disabled(Profile.clean(newName.value).isEmpty || !model.canStart)
            }
            Text("Un profil du même nom est remplacé. Le blocage hors VPN ne change pas avec les profils.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        guard !Profile.clean(newName.value).isEmpty, model.canStart else { return }
        model.saveProfile(named: newName.value)
        newName.value = ""
    }

    private func detail(_ profile: Profile) -> String {
        if profile.single {
            let name = model.library.servers.first { $0.id == profile.singleServer }?.name ?? String(localized: "serveur retiré")
            return String(localized: "Serveur unique : \(name)")
        }
        let count = profile.servers.filter { id in model.library.servers.contains { $0.id == id } }.count
        return String(localized: "\(count) serveurs, toutes les \(profile.minutes) min") + (profile.random ? String(localized: ", ordre au hasard") : "")
    }
}

/// Sous-menu « Profil » de la barre des menus
struct ProfileChoices: View {
    @ObservedObject var model: Model

    var body: some View {
        ForEach(model.profiles) { profile in
            Toggle(profile.name, isOn: Binding(get: { profile.matches(model.library) },
                                               set: { _ in model.useProfile(profile) }))
        }
    }
}
