import SwiftUI

// Bandeau du haut : les quatre pages, l'état du VPN et la recherche d'un pays.

/// Page affichée, et demandes de recherche venues du bandeau ou de la barre des menus
final class Navigation: ObservableObject {
    @Published var page = Page.home
    /// Demandé par ⌘K : la page Serveurs place alors le curseur dans sa recherche
    @Published var searchWanted = false
    /// Filtres de la page Serveurs, gardés d'une page à l'autre
    @Published var filters = ServerFilters()

    /// Réglage ouvert en entier à gauche de la page Réglages, et recherche dans « Avancé »
    @Published var setting: SettingsItem?
    @Published var settingSearch = ""

    func searchCountry() {
        page = .servers
        searchWanted = true
    }
}

enum HeaderSize {
    static let height: CGFloat = 60
    /// Place des boutons de la fenêtre (fermer, réduire, agrandir)
    static let trafficLights: CGFloat = 78
}

/// Contenu de la fenêtre, partagé avec les tests d'écrans
struct AppContent: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation
    @ObservedObject var preview: MapPreview
    let add: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            Theme.sea.ignoresSafeArea()
            if navigation.page == .home {
                HomePage(navigation: navigation, preview: preview)
            } else {
                // Les bandeaux poussent la page au lieu de la couvrir
                VStack(spacing: 0) {
                    Banners().padding(.horizontal, 16)
                    page.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                    .padding(.top, HeaderSize.height)
                    .ignoresSafeArea(edges: .top)
            }
            HeaderBar(navigation: navigation).ignoresSafeArea(edges: .top)
            if navigation.page == .home {
                // À côté du panneau d'état et du zoom de la carte, jamais dessus
                Banners()
                    .padding(.top, HeaderSize.height)
                    .padding(.leading, PanelWidth.state + PanelWidth.margin + 20)
                    .padding(.trailing, 58)
                    .ignoresSafeArea(edges: .top)
            }
        }
        .foregroundStyle(Theme.text)
    }

    @ViewBuilder private var page: some View {
        switch navigation.page {
        case .home: EmptyView()
        case .servers: ServersView(navigation: navigation, preview: preview, add: add)
        case .activity: ActivityPage(navigation: navigation)
        case .settings: SettingsPage(navigation: navigation)
        }
    }
}

struct HeaderBar: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation

    private var home: Bool { navigation.page == .home }
    private var look: StateLook { model.look }

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 12) {
                if !home { state }
                Spacer(minLength: 0)
                search
            }
            .padding(.leading, HeaderSize.trafficLights).padding(.trailing, 14)
            // Centrés, sauf en petite fenêtre : décalés pour laisser sa place à l'état
            GeometryReader { space in
                tabs.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: space.size.width < 1060 ? 30 : 0)
            }
        }
        .frame(height: HeaderSize.height)
        .background { if !home { look.fill } }
        .animation(.easeOut(duration: 0.25), value: look)
    }

    private var state: some View {
        HStack(spacing: 10) {
            ShieldMark(look: look, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(look.title).font(.system(size: 14, weight: .bold))
                Text(model.shortPlace).font(.system(size: 12))
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            stateButton
        }
        .foregroundStyle(look.ink)
        // Jamais sous les onglets, centrés
        .frame(maxWidth: 240, alignment: .leading)
    }

    @ViewBuilder private var stateButton: some View {
        let style = PillStyle(fill: look.ink, ink: look.inverse, height: 30, size: 13, wide: false, padding: 12)
        if look.working {
            ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
        } else if model.installed {
            Button("Arrêter") { model.stop() }.buttonStyle(style).help("Couper le VPN").fixedSize()
        } else {
            Button("Connecter") { model.canStart ? model.apply() : (navigation.page = .servers) }
                .buttonStyle(style).fixedSize()
                .disabled(model.canStart && !model.canApply)
                .help(model.canStart ? String(localized: "Démarrer le VPN") : model.startHint)
        }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, item in
                let active = navigation.page == item
                Button { navigation.page = item } label: {
                    Text(item.label)
                        .font(.system(size: 14, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Theme.text : Theme.dim)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(active ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(item.label) (⌘\(index + 1))")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
        .fixedSize()
    }

    private var search: some View {
        Button { navigation.searchCountry() } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.accent)
                Text("Aller dans un pays").foregroundStyle(Theme.text)
                Text(verbatim: "⌘K").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Chercher un pays ou un serveur (⌘K)")
    }
}

/// Statistiques et journal réunis
struct ActivityPage: View {
    @ObservedObject var navigation: Navigation
    @AppStorage("showCircuit") private var showCircuit = false

    var body: some View {
        GeometryReader { space in
            HStack(spacing: 12) {
                StatsPage().frame(maxWidth: .infinity, maxHeight: .infinity)
                LogPage {
                    showCircuit = true
                    navigation.page = .home
                }
                .frame(width: space.size.width < 1100 ? 300 : 376)
                .padding(.bottom, 16)
            }
            .padding(.top, 12).padding(.horizontal, 14)
        }
    }
}
