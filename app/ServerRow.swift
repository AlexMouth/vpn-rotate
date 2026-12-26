import SwiftUI

/// Une ligne de la liste des serveurs, avec ses menus
extension ServersView {
    /// Retrouvé par son identifiant : la ligne affichée n'a pas toujours la même position dans la liste
    func binding(_ server: Server) -> Binding<Server> {
        Binding(get: { model.library.servers.first { $0.id == server.id } ?? server },
                set: { new in
                    guard let index = model.library.servers.firstIndex(where: { $0.id == server.id }) else { return }
                    model.library.servers[index] = new
                })
    }

    @ViewBuilder
    private func latencyLabel(_ latency: Latency, fastest: Bool) -> some View {
        switch latency {
        case .time:
            HStack(spacing: 4) {
                if fastest { Image(systemName: "gauge.with.dots.needle.67percent").accessibilityHidden(true) }
                Text("\(latency.milliseconds ?? 0) ms").monospacedDigit()
            }
            .font(.callout.weight(fastest ? .semibold : .regular))
            .foregroundStyle(fastest ? Color.accentColor : Color.secondary)
            .help(fastest ? "Temps de réponse le plus court" : "Temps de réponse")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fastest ? "Temps de réponse : \(latency.milliseconds ?? 0) millisecondes, le plus court"
                                : "Temps de réponse : \(latency.milliseconds ?? 0) millisecondes")
        case .silent:
            Text("Pas de réponse").font(.callout).foregroundStyle(.tertiary)
                .help("Ce serveur n'a pas assez répondu au ping pour être comparé. Il peut quand même fonctionner.")
        case .unreachable:
            Text("Non mesuré").font(.callout).foregroundStyle(.tertiary)
                .help("Adresse introuvable, ou impossible à joindre avec cette connexion")
        }
    }

    func row(_ server: Server, fastest: Bool, movable: Bool) -> some View {
        let binding = binding(server)
        let id = activeID(server)
        let single = model.library.single
        let connected = model.connectedServer == server.id
        let dimmed = !single && !server.enabled
        return HStack(spacing: 12) {
            if movable {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            FlagBadge(name: server.name).opacity(dimmed ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Nom", text: binding.name)
                    .textFieldStyle(.plain).font(.body.weight(.medium))
                    .focused($editing, equals: server.id)
                    .onSubmit { editing = nil }
                    .foregroundStyle(dimmed ? .secondary : .primary)
                let detail = subtitle(server)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if let kept = model.duplicates[server.id] {
                    Label("Doublon de « \(kept.name) »", systemImage: "square.on.square")
                        .font(.caption).foregroundStyle(.orange)
                        .help("Même serveur qu'un autre de la liste : vous pouvez retirer celui-ci")
                }
                if let failures = model.failures[server.id], failures.dead {
                    Label("Ne répond plus depuis le \(failures.since.formatted(date: .abbreviated, time: .omitted))",
                          systemImage: "bolt.horizontal.circle")
                        .font(.caption).foregroundStyle(.red)
                        .help("\(failures.count) échecs d'affilée, sans aucune connexion réussie entre deux. Le fichier est peut-être périmé : téléchargez-en un nouveau chez votre fournisseur.")
                }
                if let id, let until = model.benched[id], until > .now {
                    Label("Mis de côté jusqu'\(benchedTime(until))", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                        .help("Plusieurs pannes en 24 h : ce serveur est essayé en dernier jusque-là")
                }
                // Sous le nom : à côté des boutons, la place manque et tout se coupe
                HStack(spacing: 12) {
                    if let score = scores[server.id] { ScoreLabel(score: score) }
                    if let latency = model.latencies[server.id] { latencyLabel(latency, fastest: fastest) }
                    if let loss = model.speeds[server.id]?.loss, loss >= SpeedResult.badLoss {
                        LossLabel(loss: loss).font(.callout)
                    }
                }
                .fixedSize()
            }
            Spacer(minLength: 0)
            if connected {
                Label("Connecté", systemImage: VPNState.connected.symbol)
                    .font(.callout.weight(.semibold)).foregroundStyle(.green).fixedSize()
            } else if single {
                Button("Se connecter") { model.connectOnly(server) }.disabled(!canConnect).fixedSize()
            } else if let id {
                Button("Se connecter") { model.changeNow(id) }.disabled(model.busy).fixedSize()
                    .help("Jusqu'au prochain changement")
            }
            if !single {
                Toggle("Dans la rotation", isOn: binding.enabled)
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation")
            }
            Button { binding.wrappedValue.favorite.toggle() } label: {
                Image(systemName: server.favorite ? "star.fill" : "star")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(server.favorite ? Color.yellow : Color.secondary)
            .help(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            .accessibilityLabel(server.favorite ? "Retirer \(server.name) des favoris"
                                : "Ajouter \(server.name) aux favoris")
            Button { removal.value = server } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Retirer de l'application")
                .accessibilityLabel("Retirer \(server.name)")
        }
        .padding(.vertical, 6)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .onHover { inside in
            let code = countryCode(in: server.name)
            if inside { preview.country = code } else if preview.country == code { preview.country = nil }
        }
        .contextMenu {
            if single {
                if !connected { Button("Se connecter") { model.connectOnly(server) }.disabled(!canConnect) }
            } else {
                if let id, !connected { Button("Se connecter") { model.changeNow(id) }.disabled(model.busy) }
                Button("Rester sur ce serveur") { model.connectOnly(server) }.disabled(!canConnect)
                Button(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation") {
                    binding.wrappedValue.enabled.toggle()
                }
            }
            Button(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris") {
                binding.wrappedValue.favorite.toggle()
            }
            Menu("Listes") {
                ForEach(model.serverLists) { list in
                    Toggle(list.name, isOn: Binding(get: { list.servers.contains(server.id) },
                                                    set: { _ in model.toggle(server, in: list) }))
                }
                if !model.serverLists.isEmpty { Divider() }
                Button("Nouvelle liste avec ce serveur…") { askNewList([server]) }
                    .disabled(model.serverLists.count >= ServerList.limit)
                Button("Gérer les listes…") { managingLists.value = true }
            }
            Divider()
            providerMenu(server, binding)
            Menu("Type") {
                ForEach(ServerKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { server.kindList.contains(kind) },
                        set: { on in
                            var chosen = Set(server.kindList)
                            if on { chosen.insert(kind) } else { chosen.remove(kind) }
                            binding.wrappedValue.kinds = ServerKind.allCases.filter(chosen.contains)
                        }))
                }
            }
            Button("Deviner fournisseur et type") { model.redescribe(server.id) }
            if model.failures[server.id] != nil {
                Button("Oublier les échecs") { model.forgetFailures(server) }
            }
            Divider()
            Button("Retirer de l'application…", role: .destructive) { removal.value = server }
        }
    }

    var canConnect: Bool { !model.busy && model.hasWireGuard }

    /// Fournisseur choisi à la main : les connus, ceux déjà présents, ou un autre nom
    private func providerMenu(_ server: Server, _ binding: Binding<Server>) -> some View {
        let present = groups.providers.compactMap { group -> String? in
            if case .provider(let name) = group, !name.isEmpty { return name }
            return nil
        }
        let names = present + ServerTraits.knownNames.filter { !present.contains($0) }
        return Menu("Fournisseur") {
            Picker("Fournisseur", selection: Binding(get: { server.provider ?? "" },
                                                     set: { binding.wrappedValue.provider = $0 })) {
                ForEach(names, id: \.self) { Text($0).tag($0) }
                Text("Inconnu").tag("")
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Autre…") {
                providerText.value = server.provider ?? ""
                naming.value = server
            }
        }
    }

    /// « à 14:05 », ou « à demain 14:05 »
    private func benchedTime(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? String(localized: "à \(time)") : String(localized: "à demain \(time)")
    }

    private func subtitle(_ server: Server) -> String {
        let country = countryCode(in: server.name).map(countryName)
        let kinds = server.kindList.isEmpty ? nil : server.kindList.map(\.title).joined(separator: ", ")
        // Le fournisseur n'est utile que s'il y en a plusieurs
        let provider = groups.providers.count > 1 ? server.provider.flatMap { $0.isEmpty ? nil : $0 } : nil
        let place: [String?] = [country, kinds, provider]
        if model.library.single {
            let chosen = server.id == model.library.singleServer ? String(localized: "Serveur choisi") : nil
            return (place + [chosen, speed(server)]).compactMap { $0 }.joined(separator: " · ")
        }
        let position = model.library.servers.filter(\.enabled).firstIndex { $0.id == server.id }
        let state: String
        if let position { state = model.library.random ? String(localized: "Dans la rotation") : String(localized: "N° \(position + 1) dans la rotation") }
        else { state = String(localized: "Hors rotation") }
        return (place + [state, speed(server)]).compactMap { $0 }.joined(separator: " · ")
    }

    private func speed(_ server: Server) -> String? { model.speeds[server.id].map { SpeedResult.text($0.mbps) } }

    /// Identifiant installé du serveur, seulement si la rotation correspond à la liste affichée
    private func activeID(_ server: Server) -> String? {
        guard model.installed, !model.pending, !model.library.single,
              let index = model.library.servers.filter(\.enabled).firstIndex(where: { $0.id == server.id })
        else { return nil }
        return String(format: "vpn%02d", index + 1)
    }
}
