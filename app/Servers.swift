import SwiftUI

struct ServersView: View {
    @EnvironmentObject var model: Model
    @StateObject private var dropping = Box(false)
    @StateObject var removal = Box<Server?>(nil)
    /// Serveur dont on écrit le nom, ou le fournisseur
    @StateObject var renaming = Box<Server?>(nil)
    @StateObject var nameText = Box("")
    @StateObject var naming = Box<Server?>(nil)
    @StateObject var providerText = Box("")
    @StateObject var confirmTwins = Box(false)
    /// Serveurs de la liste en cours de création, et son nom
    @StateObject private var newList = Box<[UUID]?>(nil)
    @StateObject private var listName = Box("")
    @StateObject var managingLists = Box(false)
    @FocusState private var searching: Bool
    /// Ancien réglage, gardé tant que le regroupement n'a pas été choisi
    @AppStorage("groupByCountry") private var byCountry = false
    @AppStorage(ServerSort.key) var sortValue = ServerSort.rotation.rawValue
    @AppStorage(ServerGrouping.key) var groupingValue = -1
    @ObservedObject var navigation: Navigation
    /// Pays survolé, montré sur la carte
    @ObservedObject var preview: MapPreview
    let add: () -> Void

    /// Largeur à partir de laquelle la carte tient à côté de la liste
    private static let mapWidth: CGFloat = 1180

    var body: some View {
        Group {
            if model.library.servers.isEmpty {
                ContentUnavailableView {
                    Label("Aucun serveur", systemImage: "square.and.arrow.down")
                } description: {
                    Text("Glissez ici les fichiers WireGuard .conf de votre fournisseur VPN (ou une archive .zip), ou choisissez-les.")
                } actions: {
                    Button("Ajouter des fichiers .conf", action: add).buttonStyle(SoftStyle(prominent: true, height: 40))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .surfaceCard()
            } else {
                GeometryReader { space in columns(map: space.size.width >= Self.mapWidth) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background {
            Button("Revenir à la carte") {
                if navigation.filters.search.isEmpty { navigation.page = .home } else { navigation.filters.search = "" }
            }
            .keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
        .onChange(of: navigation.searchWanted, initial: true) { _, wanted in
            guard wanted else { return }
            navigation.searchWanted = false
            // Le champ doit être à l'écran avant de recevoir le curseur
            DispatchQueue.main.async { searching = true }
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
        .modifier(ServerPrompt(title: { String(localized: "Fournisseur de « \($0) »") }, field: "Nom du fournisseur",
                               server: naming, text: providerText) { server, name in
            binding(server).wrappedValue.provider = name
        })
        .modifier(ServerPrompt(title: { String(localized: "Renommer « \($0) »") }, field: "Nom",
                               server: renaming, text: nameText) { server, name in
            if !name.isEmpty { binding(server).wrappedValue.name = name }
        })
        .modifier(NewListPrompt(servers: newList, text: listName) { servers, name in
            if model.saveList(named: name, servers: servers),
               let list = model.serverLists.first(where: { $0.name.caseInsensitiveCompare(ServerList.clean(name)) == .orderedSame }) {
                navigation.filters = ServerFilters(chosen: [.list(list.id, list.name)])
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

    /// Filtres, liste et carte. Tout est calculé une fois ici, à partir des mêmes données.
    private func columns(map: Bool) -> some View {
        let duplicates = model.duplicates
        let data = FilterData(groups, latencies: model.latencies,
                              dead: Set(model.failures.filter(\.value.dead).keys), duplicates: Set(duplicates.keys))
        let filters = navigation.filters.valid(in: data)
        let shown = filters.members(data)
        let countries = ServerGroups(shown).countries.compactMap { group -> String? in
            if case .country(let code) = group { return code }
            return nil
        }
        return HStack(spacing: 12) {
            FiltersPanel(navigation: navigation, filters: filters, data: data)
                .frame(width: 226).surfaceCard()
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    tools(shown)
                    counter(shown.count, filters)
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                if shown.isEmpty {
                    nothing
                } else {
                    list(shown, filters, twins: duplicates.count)
                    if !map {
                        Divider().overlay(Theme.line)
                        HStack {
                            SelectionButtons(servers: shown, keep: askNewList)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surfaceCard()
            if map {
                SelectionMap(preview: preview, servers: shown, countries: countries, keep: askNewList)
                    .frame(width: 330)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
            }
        }
    }

    // MARK: Au-dessus de la liste

    private func tools(_ shown: [Server]) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim).accessibilityHidden(true)
                TextField("Pays, type, nom du fichier", text: $navigation.filters.search)
                    .textFieldStyle(.plain).font(.system(size: 14)).focused($searching)
                if !navigation.filters.search.isEmpty {
                    Button { navigation.filters.search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim)
                    }
                    .buttonStyle(.plain).help("Effacer la recherche")
                    .accessibilityLabel("Effacer la recherche")
                }
            }
            .padding(.horizontal, 12).frame(height: 38)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            Menu { displayChoices } label: { ToolIcon("arrow.up.arrow.down") }
                .help("Trier ou regrouper les serveurs")
                .accessibilityLabel("Affichage")
            Menu { rotationChoices(shown) } label: { ToolIcon("checklist") }
                .disabled(model.library.single)
                .help("Choisir les serveurs de la rotation : favoris, continent, pays, fournisseur ou type")
                .accessibilityLabel("Choisir la rotation")
            if model.measuring {
                ProgressView().controlSize(.small).frame(width: 38, height: 38)
                    .help("Mesure des temps de réponse…")
                    .accessibilityLabel("Mesure des temps de réponse en cours")
            } else {
                Button { model.measureLatencies() } label: { ToolIcon("gauge.with.dots.needle.67percent") }
                    .disabled(model.busy)
                    .help("Mesurer les temps de réponse (VPN arrêté)")
                    .accessibilityLabel("Mesurer les temps de réponse")
            }
            Button(action: add) { ToolIcon("plus") }
                .help("Ajouter des fichiers .conf (⌘O)")
                .accessibilityLabel("Ajouter des serveurs")
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
    }

    private func counter(_ count: Int, _ filters: ServerFilters) -> some View {
        let total = model.library.servers.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(filters.active ? "\(count) serveurs sur \(total)" : "\(total) serveurs")
                    .font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(model.library.single ? "Serveur unique, sans rotation" : "\(model.enabledCount) dans la rotation")
                    .font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
            if filters.active { FilterChips(navigation: navigation, filters: filters) }
        }
    }

    private var nothing: some View {
        VStack(spacing: 8) {
            Text("Aucun serveur avec ces filtres").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            Text("Retirez un filtre pour élargir la recherche.").font(.system(size: 14)).foregroundStyle(Theme.dim)
            Button("Tout effacer") { navigation.filters = ServerFilters() }
                .buttonStyle(SoftStyle(prominent: true, height: 38)).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Liste

    private func list(_ shown: [Server], _ filters: ServerFilters, twins: Int) -> some View {
        let fastest = model.fastest
        let best = Set(fastest.map(\.id))
        let sort = sort
        let grouping = grouping
        let scores = scores
        // Les positions affichées sont celles de la liste complète : on peut la réordonner
        let movable = !filters.active && grouping == .none && sort == .rotation
        let visible = ServerGroups(shown, lists: model.serverLists)
        var unsearched = filters
        unsearched.search = ""
        return List {
            // Une recherche ou un filtre montre d'abord ce qu'il trouve
            if !filters.active {
                if twins > 0 { twinsBanner(twins).serverLine() }
                let dead = model.deadInRotation
                if !dead.isEmpty, !model.library.single { deadBanner(dead.count).serverLine() }
                if let date = model.latencyDate { summary(fastest, date).serverLine() }
            }
            if grouping != .none {
                ForEach(visible.sections(grouping), id: \.self) { section in
                    let members = visible.sorted(visible.members(section), by: sort, latencies: model.latencies, scores: scores)
                    Section {
                        ForEach(members) { row($0, fastest: best.contains($0.id), movable: false).serverLine() }
                    } header: {
                        groupHeader(section.title, members)
                    }
                }
            } else {
                ForEach(visible.sorted(shown, by: sort, latencies: model.latencies, scores: scores)) {
                    row($0, fastest: best.contains($0.id), movable: movable).serverLine()
                }
                .onMove(perform: movable ? { model.library.servers.move(fromOffsets: $0, toOffset: $1) } : nil)
            }
            footer(movable: movable).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Une liste neuve pour chaque présentation : macOS gère mal le passage de l'une à l'autre
        .id([AnyHashable(grouping), AnyHashable(sort), AnyHashable(unsearched)])
    }

    var groups: ServerGroups { ServerGroups(model.library.servers, lists: model.serverLists) }

    /// Demande un nom, puis crée une liste avec ces serveurs
    func askNewList(_ servers: [Server]) {
        listName.value = ""
        newList.value = servers.map(\.id)
    }

    var sort: ServerSort { ServerSort(rawValue: sortValue) ?? .rotation }
    var scores: [UUID: Double] { model.scores }
    var grouping: ServerGrouping { ServerGrouping(rawValue: groupingValue) ?? (byCountry ? .country : .none) }
}

private extension View {
    /// Ligne de la liste : même fond et même trait partout
    func serverLine() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)).listRowBackground(Color.clear).listRowSeparatorTint(Theme.line)
    }
}

/// Bouton carré au-dessus de la liste
private struct ToolIcon: View {
    let symbol: String
    init(_ symbol: String) { self.symbol = symbol }

    var body: some View {
        Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
            .frame(width: 38, height: 38)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// Texte écrit à la main pour un serveur : son nom ou son fournisseur
private struct ServerPrompt: ViewModifier {
    let title: (String) -> String
    let field: LocalizedStringKey
    @ObservedObject var server: Box<Server?>
    @ObservedObject var text: Box<String>
    let save: (Server, String) -> Void

    func body(content: Content) -> some View {
        content.alert(title(server.value?.name ?? ""),
                      isPresented: Binding(get: { server.value != nil }, set: { if !$0 { server.value = nil } })) {
            TextField(field, text: $text.value)
            Button("OK") {
                if let chosen = server.value { save(chosen, text.value.trimmingCharacters(in: .whitespaces)) }
            }
            Button("Annuler", role: .cancel) {}
        }
    }
}
