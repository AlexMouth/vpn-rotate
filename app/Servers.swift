import SwiftUI

struct ServersView: View {
    @EnvironmentObject var model: Model
    @StateObject private var dropping = Box(false)
    @StateObject var removal = Box<Server?>(nil)
    @StateObject var filter = Box(ServerGroup.all)
    /// Pays gardés pendant qu'un nom est modifié : la ligne ne doit pas changer de place
    @StateObject private var frozen = Box<[UUID: String]>([:])
    @FocusState var editing: UUID?
    /// Noms gardés pendant qu'un nom est modifié, pour le tri par nom
    @StateObject private var frozenNames = Box<[UUID: String]>([:])
    /// Serveur dont on écrit le fournisseur
    @StateObject var naming = Box<Server?>(nil)
    @StateObject var providerText = Box("")
    /// Texte cherché dans la liste
    @StateObject private var search = Box("")
    @StateObject var confirmTwins = Box(false)
    /// Serveurs de la liste en cours de création, et son nom
    @StateObject private var newList = Box<[UUID]?>(nil)
    @StateObject private var listName = Box("")
    @StateObject var managingLists = Box(false)
    /// Ancien réglage, gardé tant que le regroupement n'a pas été choisi
    @AppStorage("groupByCountry") private var byCountry = false
    @AppStorage(ServerSort.key) var sortValue = ServerSort.rotation.rawValue
    @AppStorage(ServerGrouping.key) var groupingValue = -1
    /// Pays survolé, montré sur la carte
    @ObservedObject var preview: MapPreview
    let add: () -> Void
    let close: () -> Void

    var body: some View {
        // L'en-tête au-dessus de la liste, et non par-dessus : macOS comptait deux fois sa hauteur
        VStack(spacing: 0) {
            // Place des boutons de la fenêtre
            WindowDragArea().frame(height: 26)
            header.frame(height: 56)
            if model.library.servers.count > 1 { searchField }
            Divider()
            Group {
                if model.library.servers.isEmpty {
                    ContentUnavailableView {
                        Label("Aucun serveur", systemImage: "square.and.arrow.down")
                    } description: {
                        Text("Glissez ici les fichiers WireGuard .conf de votre fournisseur VPN (ou une archive .zip), ou choisissez-les.")
                    } actions: {
                        Button("Ajouter des fichiers .conf", action: add).buttonStyle(.borderedProminent)
                    }
                } else {
                    list
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if dropping.value {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .overlay {
                        Label("Déposez pour ajouter", systemImage: "plus.circle.fill")
                            .font(.title2.weight(.semibold))
                            .padding(16).background(.regularMaterial, in: Capsule())
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addFiles(urls.filter(\.isFileURL))
            return true
        } isTargeted: { dropping.value = $0 }
        .modifier(ProviderPrompt(server: naming, text: providerText) { server, name in
            binding(server).wrappedValue.provider = name
        })
        .modifier(NewListPrompt(servers: newList, text: listName) { servers, name in
            if model.saveList(named: name, servers: servers),
               let list = model.serverLists.first(where: { $0.name.caseInsensitiveCompare(ServerList.clean(name)) == .orderedSame }) {
                filter.value = .list(list.id, list.name)
            }
        })
        .sheet(isPresented: $managingLists.value) { ServerListsSheet() }
        .confirmationDialog("Retirer « \(removal.value?.name ?? "") » ?",
                            isPresented: Binding(get: { removal.value != nil },
                                                 set: { if !$0 { removal.value = nil } }),
                            presenting: removal.value) { server in
            Button("Retirer", role: .destructive) { model.remove([server]) }
        } message: { _ in
            Text("La copie du fichier .conf gardée par l'application sera supprimée. Vous pourrez annuler pendant 5 minutes. Votre fichier d'origine n'est pas touché.")
        }
        .confirmationDialog("Retirer les serveurs en double ?", isPresented: $confirmTwins.value) {
            Button("Retirer \(model.duplicates.count) doublons", role: .destructive) { model.removeDuplicates() }
        } message: {
            Text("Un exemplaire de chaque serveur est gardé (le favori, sinon celui qui est dans la rotation). Vous pourrez annuler pendant 5 minutes. Vos fichiers d'origine ne sont pas touchés.")
        }
    }

    /// Recherche par nom, pays, type ou fournisseur
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Chercher : pays, type, fournisseur…", text: $search.value)
                .textFieldStyle(.plain)
                .onExitCommand { search.value = "" }
            if !search.value.isEmpty {
                Button { search.value = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Effacer la recherche")
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    /// Chaque mot cherché doit se retrouver dans le nom, le pays, le type ou le fournisseur
    private func matches(_ server: Server, _ words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let codes = [route(in: server.name).entry, route(in: server.name).exit].compactMap { $0 }
        let english = Locale(identifier: "en")
        var fields = [server.name, server.provider ?? ""] + codes
        fields += codes.map(countryName) + codes.compactMap { english.localizedString(forRegionCode: $0) }
        fields += server.kindList.flatMap { [$0.title, $0.rawValue] }
        if model.duplicates[server.id] != nil { fields.append(String(localized: "Doublon")) }
        return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
    }

    /// Retour à la carte, titre et outils : la fenêtre n'a plus de barre de titre
    private var header: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 4) {
                Button(action: close) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Revenir à la carte (Échap)")
                .accessibilityLabel("Revenir à la carte")
                Text("Serveurs").font(.title2.weight(.bold)).padding(.leading, 6)
                Text("\(model.library.servers.count)").font(.title3).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Group {
                    Menu { displayChoices } label: {
                        Image(systemName: groups.existing(filter.value) == .all
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .disabled(model.library.servers.isEmpty)
                    .help("Filtrer, trier ou regrouper les serveurs")
                    .accessibilityLabel("Affichage")
                    Menu { rotationChoices } label: { Image(systemName: "checklist") }
                        .disabled(model.library.single || model.library.servers.isEmpty)
                        .help("Choisir les serveurs de la rotation : favoris, continent, pays, fournisseur ou type")
                        .accessibilityLabel("Choisir la rotation")
                    if model.measuring {
                        ProgressView().controlSize(.small).frame(width: 30)
                            .help("Mesure des temps de réponse…")
                            .accessibilityLabel("Mesure des temps de réponse en cours")
                    } else {
                        Button { model.measureLatencies() } label: {
                            Image(systemName: "gauge.with.dots.needle.67percent")
                        }
                        .disabled(model.busy || model.library.servers.isEmpty)
                        .help("Mesurer les temps de réponse (VPN arrêté)")
                        .accessibilityLabel("Mesurer les temps de réponse")
                    }
                    Button(action: add) { Image(systemName: "plus") }
                        .help("Ajouter des fichiers .conf (⌘O)")
                        .accessibilityLabel("Ajouter des serveurs")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .font(.system(size: 15))
                .frame(width: 30, height: 28)
            }
            .padding(.horizontal, 14)
        }
    }

    private var list: some View {
        let fastest = model.fastest
        let best = Set(fastest.map(\.id))
        let groups = groups
        let filter = groups.existing(filter.value)
        let words = search.value.split(whereSeparator: \.isWhitespace).map(String.init)
        let shown = groups.members(filter).filter { matches($0, words) }
        let twins = model.duplicates
        let sort = sort
        let grouping = grouping
        let names = frozenNames.value
        // Les positions affichées sont celles de la liste complète : on peut la réordonner
        let movable = filter == .all && grouping == .none && sort == .rotation && words.isEmpty
        return List {
            if !twins.isEmpty {
                Section { twinsBanner(twins.count) }
            }
            let dead = model.deadInRotation
            if !dead.isEmpty, !model.library.single {
                Section { deadBanner(dead.count) }
            }
            if let date = model.latencyDate {
                Section { summary(fastest, date) }
            }
            if !words.isEmpty, shown.isEmpty {
                Section {
                    Label("Aucun serveur ne correspond à « \(search.value) »", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
            }
            if filter != .all {
                Section {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        groupHeader(filter.title, shown)
                        Button("Tout afficher") { self.filter.value = .all }
                    }
                }
            }
            if grouping != .none {
                let visible = ServerGroups(shown, frozen: groups.places)
                let sections = visible.sections(grouping)
                ForEach(sections, id: \.self) { section in
                    let members = visible.sorted(visible.members(section), by: sort,
                                                 latencies: model.latencies, names: names, scores: scores)
                    Section {
                        ForEach(members) { row($0, fastest: best.contains($0.id), movable: false) }
                    } header: {
                        groupHeader(section.title, members)
                    } footer: {
                        if section == sections.last { footer(movable: false) }
                    }
                }
            } else {
                Section {
                    ForEach(groups.sorted(shown, by: sort, latencies: model.latencies, names: names, scores: scores)) {
                        row($0, fastest: best.contains($0.id), movable: movable)
                    }
                        .onMove(perform: movable ? { model.library.servers.move(fromOffsets: $0, toOffset: $1) } : nil)
                } header: {
                    if filter == .all {
                        Text(model.library.single ? "Serveur unique, sans rotation"
                             : "\(model.enabledCount) sur \(model.library.servers.count) dans la rotation")
                    }
                } footer: {
                    footer(movable: movable)
                }
            }
        }
        .listStyle(.inset)
        // Fond transparent : le verre du panneau se voit à travers la liste
        .scrollContentBackground(.hidden)
        // Une liste neuve pour chaque présentation : macOS gère mal le passage de l'une à l'autre.
        // Renommer un serveur ne la change pas : le champ en cours de modification reste en place.
        .id([AnyHashable(grouping), AnyHashable(sort), AnyHashable(filter)])
        .onChange(of: editing) { _, server in
            frozen.value = server == nil ? [:] : ServerGroups(model.library.servers).places
            frozenNames.value = server == nil ? [:]
                : Dictionary(model.library.servers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        }
    }

    var groups: ServerGroups {
        var groups = ServerGroups(model.library.servers, frozen: frozen.value)
        groups.lists = model.serverLists
        return groups
    }

    /// Demande un nom, puis crée une liste avec ces serveurs
    func askNewList(_ servers: [Server]) {
        listName.value = ""
        newList.value = servers.map(\.id)
    }

    var sort: ServerSort { ServerSort(rawValue: sortValue) ?? .rotation }
    var scores: [UUID: Double] { model.scores }
    var grouping: ServerGrouping { ServerGrouping(rawValue: groupingValue) ?? (byCountry ? .country : .none) }
}

/// Nom de fournisseur écrit à la main
private struct ProviderPrompt: ViewModifier {
    @ObservedObject var server: Box<Server?>
    @ObservedObject var text: Box<String>
    let save: (Server, String) -> Void

    func body(content: Content) -> some View {
        content.alert("Fournisseur de « \(server.value?.name ?? "") »",
                      isPresented: Binding(get: { server.value != nil }, set: { if !$0 { server.value = nil } })) {
            TextField("Nom du fournisseur", text: $text.value)
            Button("OK") {
                if let chosen = server.value { save(chosen, text.value.trimmingCharacters(in: .whitespaces)) }
            }
            Button("Annuler", role: .cancel) {}
        }
    }
}
