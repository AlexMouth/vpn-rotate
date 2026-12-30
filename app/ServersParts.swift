import SwiftUI

/// Autour de la liste des serveurs : titres de groupe, menus de tri et de rotation, bandeaux
extension ServersView {
    func footer(movable: Bool) -> some View {
        Text(model.library.single
             ? "Le VPN reste sur le serveur où vous vous connectez."
             : model.pending
             ? "Appliquez les changements pour pouvoir choisir un serveur."
             : movable
             ? "Glissez les lignes pour changer l'ordre de la rotation."
             : "Pour changer l'ordre, affichez tous les serveurs dans l'ordre de la rotation, sans les regrouper.")
            .font(.callout).foregroundStyle(.secondary)
    }

    /// Nom du groupe affiché, avec le choix de ses serveurs pour la rotation
    func groupHeader(_ title: String, _ members: [Server]) -> some View {
        let enabled = members.filter(\.enabled).count
        return HStack {
            Text(title)
            Spacer()
            if model.library.single {
                Text("\(members.count)").monospacedDigit()
                    .accessibilityLabel("\(members.count) serveur\(members.count > 1 ? "s" : "")")
            } else {
                Menu("\(enabled) sur \(members.count) dans la rotation") {
                    Button("Tout ajouter à la rotation") { model.library.setRotation(members, .add) }
                        .disabled(enabled == members.count)
                    Button("Tout retirer de la rotation") { model.library.setRotation(members, .remove) }
                        .disabled(enabled == 0)
                    Divider()
                    Button("Utiliser seulement ces serveurs") { model.library.setRotation(members, .only) }
                        .disabled(members.count < 2)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("\(title) : \(enabled) sur \(members.count) dans la rotation")
            }
        }
    }

    /// Ne change que l'affichage, jamais la rotation
    @ViewBuilder var displayChoices: some View {
        Picker("Trier par", selection: Binding(get: { sort }, set: { sortValue = $0.rawValue })) {
            ForEach(ServerSort.allCases) { Text($0.title).tag($0) }
        }
        Picker("Regrouper par", selection: Binding(get: { grouping }, set: { groupingValue = $0.rawValue })) {
            ForEach(ServerGrouping.allCases) { Text($0.title).tag($0) }
        }
    }

    /// Serveurs de la rotation. Comme les autres réglages, rien ne change avant de les appliquer.
    /// `shown` : serveurs affichés, pour les ajouter ou les retirer d'un coup
    @ViewBuilder func rotationChoices(_ shown: [Server]) -> some View {
        let groups = groups
        let enabled = shown.filter(\.enabled).count
        if shown.count < model.library.servers.count {
            Button("Ajouter les \(shown.count) serveurs affichés") { model.library.setRotation(shown, .add) }
                .disabled(enabled == shown.count)
            Button("Retirer les \(shown.count) serveurs affichés") { model.library.setRotation(shown, .remove) }
                .disabled(enabled == 0)
            Divider()
        }
        Button("Tout cocher") { model.library.setRotation(groups.servers, .only) }
        Button("Tout décocher") { model.library.setRotation([], .only) }
        Section("Mes listes") {
            ForEach(groups.listGroups, id: \.self) { onlyButton($0, groups) }
            Button("Enregistrer les serveurs cochés comme liste…") {
                askNewList(model.library.servers.filter(\.enabled))
            }
            .disabled(model.enabledCount == 0)
            Button("Gérer les listes…") { managingLists.value = true }
        }
        Section("Utiliser seulement") {
            onlyButton(.favorites, groups)
            ForEach(groups.continents, id: \.self) { onlyButton($0, groups) }
            Menu("Un pays") { ForEach(groups.countries, id: \.self) { onlyButton($0, groups) } }
            if groups.providers.count > 1 {
                Menu("Un fournisseur") { ForEach(groups.providers, id: \.self) { onlyButton($0, groups) } }
            }
            if !groups.kinds.isEmpty {
                Menu("Un type") {
                    ForEach(groups.kinds, id: \.self) { onlyButton($0, groups) }
                    if !groups.members(.kinds([])).isEmpty { onlyButton(.kinds([]), groups) }
                }
            }
        }
    }

    /// Une rotation demande au moins 2 serveurs
    private func onlyButton(_ group: ServerGroup, _ groups: ServerGroups) -> some View {
        let members = groups.members(group)
        return Button("\(group.title) (\(members.count))") { model.library.setRotation(members, .only) }
            .disabled(members.count < 2)
    }

    /// Résultat de la dernière mesure. Rien n'est changé sans un clic.
    func summary(_ fastest: [Server], _ date: Date) -> some View {
        let time = fastest.first.flatMap { model.latencies[$0.id]?.milliseconds }
        let measured = model.latencies.values.filter { $0.milliseconds != nil }.count
        let title: String
        if let first = fastest.first, let time {
            title = fastest.count == 1 ? String(localized: "Le plus rapide à répondre : \(first.name) (\(time) ms)")
                : String(localized: "\(fastest.count) serveurs à égalité (\(time) ms)")
        } else {
            title = measured == 0 ? String(localized: "Aucun serveur ne répond au ping") : String(localized: "Un seul serveur mesuré")
        }
        let detail = fastest.isEmpty
            ? String(localized: "Impossible de comparer. Un serveur sans réponse au ping peut quand même fonctionner.")
            : String(localized: "Temps de réponse seulement, pas le débit. Un serveur sans réponse au ping peut quand même fonctionner.")
        // En rotation, se connecter à un seul serveur arrête la rotation : le bouton le dit
        let action = model.library.single ? String(localized: "Se connecter") : String(localized: "Rester sur ce serveur")
        return HStack(spacing: 12) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.title2).foregroundStyle(fastest.isEmpty ? Color.secondary : Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text("\(detail) Mesuré à \(date.formatted(date: .omitted, time: .shortened)).")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if fastest.count == 1, let server = fastest.first {
                if !(model.singleRunning && model.connectedServer == server.id) {
                    Button(action) { model.connectOnly(server) }.buttonStyle(SoftStyle(height: 32)).disabled(!canConnect)
                }
            } else if !fastest.isEmpty {
                Menu(model.library.single ? "Se connecter à" : "Rester sur") {
                    ForEach(fastest) { server in
                        Button(server.name) { model.connectOnly(server) }
                    }
                }
                .menuStyle(.button).buttonStyle(SoftStyle(height: 32)).fixedSize().disabled(!canConnect)
            }
        }
        .padding(.vertical, 6)
    }

    func deadBanner(_ count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.horizontal.circle").font(.title3).foregroundStyle(Theme.warm)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? "1 serveur ne répond plus" : "\(count) serveurs ne répondent plus")
                    .font(.body.weight(.semibold))
                Text("Aucune connexion réussie depuis au moins deux jours, alors que les autres serveurs répondaient. Leur fichier est peut-être périmé.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Sortir de la rotation") { model.benchDeadServers() }
                .buttonStyle(SoftStyle(height: 32))
                .help("Ils restent dans la liste : vous pourrez les remettre dans la rotation à tout moment")
        }
        .padding(.vertical, 6)
    }

    func twinsBanner(_ count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.on.square").font(.title3).foregroundStyle(Theme.warm)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? "1 serveur en double" : "\(count) serveurs en double").font(.body.weight(.semibold))
                Text("Même clé et même adresse qu'un autre serveur de la liste : ils mènent au même endroit.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Retirer les doublons…") { confirmTwins.value = true }
                .buttonStyle(SoftStyle(height: 32))
        }
        .padding(.vertical, 6)
    }
}
