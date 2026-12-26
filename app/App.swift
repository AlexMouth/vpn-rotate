import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable, Identifiable {
    case home = "Carte", servers = "Serveurs", stats = "Statistiques", settings = "Réglages", log = "Journal"
    var id: Self { self }
    /// Nom affiché, traduit
    var label: String { String(localized: String.LocalizationValue(rawValue)) }
    var symbol: String {
        switch self {
        case .home: "map"
        case .servers: "server.rack"
        case .stats: "chart.bar.fill"
        case .settings: "gearshape"
        case .log: "list.bullet.rectangle"
        }
    }
}

struct Banner<Trailing: View>: View {
    let symbol: String
    let color: Color
    let text: Text
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color)
            text.lineLimit(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 560)
        .glassPanel(RoundedRectangle(cornerRadius: 14, style: .continuous), shadow: 10)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.45)))
    }
}

struct Banners: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(spacing: 8) {
            if let message = model.message {
                Banner(symbol: "exclamationmark.octagon.fill", color: .red, text: Text(verbatim: message)) {
                    Button { model.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Fermer le message")
                }
            }
            if let removal = model.removal {
                Banner(symbol: "arrow.uturn.backward.circle.fill", color: .blue, text: Text(verbatim: removal.text)) {
                    Button("Annuler le retrait") { model.undoRemoval() }
                        .buttonStyle(.borderedProminent)
                        .help("Remettre dans la liste, à la même place et avec les mêmes mesures")
                    Button { model.removal = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Fermer le message")
                }
            }
            if !model.hasWireGuard {
                Banner(symbol: "wrench.and.screwdriver.fill", color: .orange,
                       text: Text("WireGuard n'est pas inclus dans cette copie de l'application.")) { EmptyView() }
            }
            if model.installed && !model.pending && (model.scriptsOutdated || !model.statsEnabled) {
                Banner(symbol: "arrow.down.circle.fill", color: .blue,
                       text: model.paused == nil
                           ? Text("Réappliquez les réglages pour installer la mise à jour (brève coupure).")
                           : Text("Réappliquez les réglages pour installer la mise à jour (met fin à la pause).")) {
                    Button("Mettre à jour") { model.apply() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy || !model.hasWireGuard || !model.canStart)
                }
            }
            if model.pending {
                Banner(symbol: "arrow.triangle.2.circlepath", color: .orange,
                       text: !model.canStart ? Text("\(model.startHint) pour appliquer.")
                           : model.paused == nil ? Text("Modifications non appliquées.")
                           : Text("Modifications non appliquées. Les appliquer met fin à la pause.")) {
                    Button("Appliquer") { model.apply() }
                        .buttonStyle(.borderedProminent).disabled(!model.canApply)
                        .keyboardShortcut("s")
                        .help("Appliquer les changements (⌘S)")
                }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: Model
    @AppStorage(MenuBarSetting.key) var menuBar = true
    @StateObject private var page = Box(Page.home)
    @StateObject private var importing = Box(false)
    @StateObject private var dropping = Box(false)
    @StateObject private var welcome = Box(false)
    @StateObject private var preview = MapPreview()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var serversOpen: Bool { page.value == .servers }
    /// Place prise à gauche par le panneau ouvert
    private var leading: CGFloat { serversOpen ? PanelWidth.servers : PanelWidth.control }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DashboardView(leading: leading, serversOpen: serversOpen, preview: preview)
            panel
                // Collé à la fenêtre à gauche, en haut et en bas ; l'écart reste côté carte
                .padding(.trailing, PanelWidth.margin)
                // Le panneau monte sous les boutons de la fenêtre ; la carte, elle,
                // garde les marges pour cadrer dans la zone libre
                .ignoresSafeArea()
                .zIndex(1)
            Banners()
                .padding(.top, 14)
                .padding(.leading, leading + 14).padding(.trailing, 64)
                .frame(maxWidth: .infinity, alignment: .top)
                .zIndex(2)
            if let sheet = sheetTitle {
                FloatingSheet(title: sheet, close: { page.value = .home }) { content }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(3)
            }
            if dropping.value {
                DropHint().ignoresSafeArea().transition(.opacity).zIndex(4)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropping.value)
        // Fichiers glissés sur la fenêtre : ajoutés, puis la liste des serveurs s'ouvre
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.addFiles(files)
            page.value = .servers
            return true
        } isTargeted: { dropping.value = $0 }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.3), value: page.value)
        .environmentObject(model)
        .frame(minWidth: 900, minHeight: 640)
        .background { shortcuts }
        .fileImporter(isPresented: $importing.value,
                      allowedContentTypes: ServerFiles.types,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
        .onChange(of: serversOpen) { if !serversOpen { preview.country = nil } }
        // Tâche à part : elle continue si la fenêtre se referme aussitôt (ouverture à la connexion au Mac)
        .onAppear { Task { await model.fetchIP() } }
        // Premier lancement : le guide, une seule fois
        .onAppear { if Welcome.shouldShow(model) { welcome.value = true } }
        .sheet(isPresented: $welcome.value) {
            WelcomeView(close: { welcome.value = false }).environmentObject(model)
        }
        // Fenêtre ouverte : icône dans le Dock. Fermée : seulement la barre des menus
        .onAppear { NSApp.setActivationPolicy(.regular) }
        .onDisappear { if menuBar { NSApp.setActivationPolicy(.accessory) } }
    }

    /// Panneau de contrôle, ou la liste des serveurs qui prend sa place
    @ViewBuilder private var panel: some View {
        if serversOpen {
            ServersView(preview: preview, add: { importing.value = true }, close: { page.value = .home })
                .frame(width: PanelWidth.servers - PanelWidth.margin)
                .frame(maxHeight: .infinity)
                .panelClip()
                .panelGlass()
                .transition(.move(edge: .leading).combined(with: .opacity))
        } else {
            ControlPanel(page: $page.value)
                .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    private var sheetTitle: String? {
        switch page.value {
        case .stats, .settings, .log: page.value.label
        case .home, .servers: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch page.value {
        case .stats: StatsPage()
        case .settings: SettingsPage()
        case .log: LogPage()
        case .home, .servers: EmptyView()
        }
    }

    /// Raccourcis clavier : ⌘1 à ⌘5 pour les pages, ⌘O pour ajouter des fichiers
    private var shortcuts: some View {
        Group {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, item in
                Button(item.label) { page.value = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Button("Ajouter") { importing.value = true }.keyboardShortcut("o")
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

@main
struct RotationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Un seul modèle pour la fenêtre et la barre des menus : il vit tant que l'application tourne
    @StateObject private var models = Models()
    private var model: Model { models.model }
    @StateObject private var updater = Updater()
    @AppStorage(MenuBarSetting.key) var menuBar = true

    var body: some Scene {
        Window("VPN Rotate", id: "main") { RootView(model: model).environmentObject(updater) }
            // Pas de barre de titre : la carte occupe toute la fenêtre
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentMinSize)
            .defaultSize(width: 1080, height: 740)
            .commands {
                // Sous « À propos », comme dans les autres applications Mac
                CommandGroup(after: .appInfo) { UpdateCommand(updater: updater) }
            }
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarMenu(model: model, updater: updater)
        } label: {
            MenuBarLabel(state: models.menuState, countdown: models.countdown)
        }
        .menuBarExtraStyle(.menu)
    }
}
