import SwiftUI

/// Cartes des Réglages sur la connexion : mode, fréquence, ordre, blocage hors VPN
extension SettingsPage {
    var mode: some View {
        SettingsCard(symbol: "point.3.connected.trianglepath.dotted", title: "Mode de connexion",
                     subtitle: "Changer régulièrement de serveur, ou rester sur le même.") {
            HStack(spacing: 10) {
                tile(!model.library.single, "arrow.triangle.2.circlepath", "Rotation",
                     "Passe d'un serveur à l'autre, à intervalle régulier.") { model.setSingle(false) }
                tile(model.library.single, "pin.fill", "Serveur unique",
                     "Reste sur le serveur choisi. S'il est coupé, seul ce serveur est réessayé.") { model.setSingle(true) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if model.library.single, !model.library.servers.isEmpty {
                Divider()
                Picker("Serveur", selection: $model.library.singleServer) {
                    if model.library.selected.isEmpty {
                        Text("Choisir…").tag(model.library.singleServer)
                    }
                    FavoritesFirst(items: model.library.servers, id: \.id, favorite: \.favorite) {
                        Text($0.name).tag(UUID?.some($0.id))
                    }
                }
            }
        }
    }

    var frequency: some View {
        let perDay = max(1, 1440 / model.library.minutes)
        return SettingsCard(symbol: "timer", title: "Fréquence de rotation",
                            subtitle: perDay > 1 ? "Environ \(perDay) changements par jour, avec une brève coupure à chaque fois."
                                : "Environ 1 changement par jour, avec une brève coupure à chaque fois.") {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { value in
                    ChoiceTile(selected: model.library.minutes == value) {
                        minutes.wrappedValue = value
                    } content: {
                        VStack(spacing: 0) {
                            Text("\(value < 60 ? value : value / 60)")
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                            Text(value < 60 ? "min" : value == 60 ? "heure" : "heures")
                                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        }
                        .padding(.vertical, 10)
                    }
                    .accessibilityLabel(value < 60 ? "\(value) minutes" : "\(value / 60) heures")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(spacing: 8) {
                Text("Durée personnalisée")
                Spacer()
                TextField("Minutes", value: minutes, format: .number)
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .multilineTextAlignment(.trailing).frame(width: 70)
                Text("min").foregroundStyle(Theme.dim)
                Stepper("Minutes", value: minutes, in: 1...1440).labelsHidden()
            }
        }
    }

    var order: some View {
        SettingsCard(symbol: "arrow.triangle.swap", title: "Ordre des serveurs",
                     subtitle: "Comment le serveur suivant est choisi.") {
            HStack(spacing: 10) {
                tile(!model.library.random, "list.number", "Dans l'ordre",
                     "Suit votre liste de serveurs, de haut en bas.") { model.library.random = false }
                tile(model.library.random, "shuffle", "Aléatoire",
                     "Un autre serveur, tiré au hasard à chaque fois.") { model.library.random = true }
            }
            .fixedSize(horizontal: false, vertical: true)
            if model.fastFirst {
                Text("Pour l'instant, les serveurs rapides passent plus souvent : ce choix s'applique quand « Revenir plus souvent sur les serveurs rapides » est désactivé dans Débit des serveurs, ou quand l'app est fermée.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.library.random {
                Toggle(isOn: $differentCountry) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Jamais deux fois le même pays de suite")
                        Text("Le serveur suivant est pris dans un autre pays, s'il y en a un. Tant que l'app est ouverte.")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.setting)
            }
        }
    }

    private func tile(_ selected: Bool, _ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey,
                      action: @escaping () -> Void) -> some View {
        ChoiceTile(selected: selected, action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.title2)
                        .foregroundStyle(selected ? Theme.action : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Theme.action : .secondary.opacity(0.5))
                }
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }

    var killSwitch: some View {
        let on = model.library.killSwitch
        return SettingsCard(symbol: on ? "lock.shield.fill" : "lock.open.fill",
                            title: "Blocage hors VPN",
                            subtitle: "Coupe Internet quand le tunnel tombe ou pendant un changement de serveur : votre vraie adresse ne sort jamais. Le réseau local reste accessible.") {
            Toggle(isOn: Binding(get: { model.library.killSwitch },
                                 set: { model.library.killSwitch = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bloquer le trafic hors du tunnel")
                    Text(on ? "Si aucun serveur ne répond, Internet reste coupé jusqu'à « Arrêter »."
                            : "Désactivé : votre vraie adresse peut apparaître quelques secondes à chaque connexion, ou si le tunnel tombe.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
        }
    }
}
