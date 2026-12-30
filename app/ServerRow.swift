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

    /// Temps de réponse, avec une barre d'autant plus courte que le serveur répond vite
    @ViewBuilder
    private func latencyLabel(_ latency: Latency, fastest: Bool) -> some View {
        switch latency {
        case .time:
            let time = latency.milliseconds ?? 0
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(time) ms").font(.system(size: 13, weight: fastest ? .bold : .medium)).monospacedDigit()
                    .foregroundStyle(fastest ? Theme.accent : Theme.text)
                Capsule().fill(Theme.raised).frame(width: 56, height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(fastest ? Theme.accent : Theme.dim)
                            .frame(width: max(4, 56 * min(1, Double(time) / ServerFilters.times.upperBound)))
                    }
            }
            .help(fastest ? "Temps de réponse le plus court" : "Temps de réponse")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fastest ? "Temps de réponse : \(time) millisecondes, le plus court"
                                : "Temps de réponse : \(time) millisecondes")
        case .silent:
            Text("Pas de réponse").responseNote()
                .help("Ce serveur n'a pas assez répondu au ping pour être comparé. Il peut quand même fonctionner.")
        case .unreachable:
            Text("Non mesuré").responseNote()
                .help("Adresse introuvable, ou impossible à joindre avec cette connexion")
        }
    }

    func row(_ server: Server, fastest: Bool, movable: Bool) -> some View {
        let binding = binding(server)
        let single = model.library.single
        let connected = model.connectedServer == server.id
        let country = countryCode(in: server.name)
        let dimmed = !single && !server.enabled
        return HStack(spacing: 10) {
            if movable {
                Image(systemName: "line.3.horizontal").font(.system(size: 11)).foregroundStyle(Theme.dim).accessibilityHidden(true)
            }
            CountryIcon(code: country, size: 32, color: dimmed ? Theme.dim : Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: country.map(countryName) ?? server.name)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(dimmed ? Theme.dim : Theme.text)
                detail(server, country: country)
                warnings(server)
            }
            Spacer(minLength: 0)
            Group {
                if let latency = model.latencies[server.id] { latencyLabel(latency, fastest: fastest) }
            }
            .frame(width: 64, alignment: .trailing)
            Group {
                if let score = scores[server.id] { ScoreLabel(score: score) }
            }
            .frame(width: 44)
            connection(server, connected: connected)
            if !single {
                VStack(spacing: 2) {
                    Toggle("Dans la rotation", isOn: binding.enabled)
                        .toggleStyle(SmallSwitch())
                    if let position = position(server) {
                        Text("N° \(position)").font(.system(size: 11)).foregroundStyle(Theme.dim).monospacedDigit()
                    }
                }
                .frame(width: 36)
                .help(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation")
            }
            Button { binding.wrappedValue.favorite.toggle() } label: {
                Image(systemName: server.favorite ? "star.fill" : "star").font(.system(size: 15))
                    .frame(width: 22, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(server.favorite ? Theme.accent : Theme.dim)
            .help(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            .accessibilityLabel(server.favorite ? "Retirer \(server.name) des favoris"
                                : "Ajouter \(server.name) aux favoris")
            Menu { rowMenu(server, binding, connected: connected) } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.dim)
                    .frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .help("Renommer, listes, fournisseur, type, retirer…")
            .accessibilityLabel("Actions pour \(server.name)")
        }
        .frame(minHeight: 48)
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { preview.country = country } else if preview.country == country { preview.country = nil }
        }
        .contextMenu { rowMenu(server, binding, connected: connected) }
    }

    /// Place dans la rotation, si elle suit un ordre
    private func position(_ server: Server) -> Int? {
        guard !model.library.random else { return nil }
        return model.library.servers.filter(\.enabled).firstIndex { $0.id == server.id }.map { $0 + 1 }
    }

    /// Un clic pour aller sur ce serveur, ou l'état si le VPN y est déjà
    @ViewBuilder private func connection(_ server: Server, connected: Bool) -> some View {
        if connected {
            Text("Connecté").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 106, height: 32).background(Theme.connected, in: Capsule())
        } else {
            // Un serveur de la rotation n'a de place dans le tunnel qu'une fois les changements appliqués
            let waiting = !model.library.single && server.enabled && model.installed && model.pending
            Button { model.go(to: server) } label: {
                Text("Se connecter").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .frame(width: 106, height: 32)
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1.5))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canConnect || waiting)
            .help(waiting ? String(localized: "Appliquez les changements pour pouvoir choisir un serveur.") : model.goHint(server))
        }
    }

    /// Sous le pays : fichier, pays d'entrée, type, fournisseur et débit, selon la place
    private func detail(_ server: Server, country: String?) -> some View {
        var parts: [String] = country == nil ? [] : [server.name]
        if let entry = route(in: server.name).entry { parts.append(viaPhrase(entry)) }
        if !server.kindList.isEmpty { parts.append(server.kindList.map(\.title).joined(separator: ", ")) }
        if model.library.single, server.id == model.library.singleServer { parts.append(String(localized: "Serveur choisi")) }
        // Le fournisseur n'est utile que s'il y en a plusieurs
        if groups.providers.count > 1, let provider = server.provider, !provider.isEmpty { parts.append(provider) }
        if let speed = model.speeds[server.id] { parts.append(SpeedResult.text(speed.mbps)) }
        let all = parts.joined(separator: " · ")
        return ViewThatFits(in: .horizontal) {
            ForEach((0..<max(1, parts.count)).reversed(), id: \.self) { last in
                Text(verbatim: parts.prefix(last + 1).joined(separator: " · ")).lineLimit(1).fixedSize()
            }
            Text(verbatim: parts.first ?? "").lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 13)).foregroundStyle(Theme.dim)
        .help(all)
        .accessibilityLabel(all)
    }

    @ViewBuilder private func warnings(_ server: Server) -> some View {
        Group {
            if let kept = model.duplicates[server.id] {
                Label("Doublon de « \(kept.name) »", systemImage: "square.on.square")
                    .help("Même serveur qu'un autre de la liste : vous pouvez retirer celui-ci")
            }
            if let failures = model.failures[server.id], failures.dead {
                Label("Ne répond plus depuis le \(failures.since.formatted(date: .abbreviated, time: .omitted))",
                      systemImage: "bolt.horizontal.circle")
                    .help("\(failures.count) échecs d'affilée, sans aucune connexion réussie entre deux. Le fichier est peut-être périmé : téléchargez-en un nouveau chez votre fournisseur.")
            }
            if let id = model.rotationID(server), let until = model.benched[id], until > .now {
                Label("Mis de côté jusqu'\(benchedTime(until))", systemImage: "exclamationmark.triangle")
                    .help("Plusieurs pannes en 24 h : ce serveur est essayé en dernier jusque-là")
            }
            if let loss = model.speeds[server.id]?.loss, loss >= SpeedResult.badLoss { LossLabel(loss: loss) }
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.warm)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Tout ce qu'on peut faire d'un serveur : bouton « … » et clic droit
    @ViewBuilder private func rowMenu(_ server: Server, _ binding: Binding<Server>, connected: Bool) -> some View {
        if model.library.single {
            if !connected { Button("Se connecter") { model.connectOnly(server) }.disabled(!canConnect) }
        } else {
            if let id = model.rotationID(server), !connected { Button("Se connecter") { model.changeNow(id) }.disabled(model.busy) }
            Button("Rester sur ce serveur") { model.connectOnly(server) }.disabled(!canConnect)
            Button(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation") {
                binding.wrappedValue.enabled.toggle()
            }
        }
        Button(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris") {
            binding.wrappedValue.favorite.toggle()
        }
        Button("Renommer…") {
            nameText.value = server.name
            renaming.value = server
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
}

private extension Text {
    /// À la place du temps de réponse
    func responseNote() -> some View {
        font(.system(size: 11)).foregroundStyle(Theme.dim).multilineTextAlignment(.trailing).lineLimit(2)
    }
}
