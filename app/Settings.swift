import SwiftUI

/// Groupes de la colonne « Avancé » de la page Réglages
enum SettingsTab: String, CaseIterable, Identifiable {
    case rotation = "Rotation", security = "Sécurité et mesures", app = "App", maintenance = "Entretien"
    var id: Self { self }
    var label: String { String(localized: String.LocalizationValue(rawValue)) }

    var hint: LocalizedStringKey {
        switch self {
        case .rotation: "Rythme, ordre, horaires, profils"
        case .security: "Blocage, fuites, débit, forfait"
        case .app: "Notifications, barre des menus, clavier"
        case .maintenance: "Mises à jour, sauvegarde, diagnostic"
        }
    }
}

/// Chaque carte des Réglages, dans l'ordre d'affichage, avec ses mots-clés de recherche
enum SettingsItem: String, CaseIterable, Identifiable {
    case mode = "Mode de connexion", frequency = "Fréquence de rotation", order = "Ordre des serveurs"
    case schedule = "Horaires", battery = "Mode batterie", profiles = "Profils", wifi = "Réseaux Wi-Fi", quiet = "Ne pas déranger", apps = "Apps et réveil"
    case killSwitch = "Blocage hors VPN", leaks = "Vérifier les fuites", speed = "Débit des serveurs", dataCap = "Limite de données"
    case notifications = "Notifications", menuBar = "Barre des menus", hotkey = "Raccourci clavier", shortcuts = "Raccourcis"
    case login = "Ouverture automatique"
    case diagnostic = "Diagnostic", updates = "Mises à jour", backup = "Sauvegarde", wireGuard = "WireGuard"
    case uninstall = "Désinstaller le service"
    var id: Self { self }

    var tab: SettingsTab {
        switch self {
        case .mode, .profiles, .frequency, .order, .schedule, .battery, .wifi, .quiet, .apps: .rotation
        case .killSwitch, .leaks, .speed, .dataCap: .security
        case .notifications, .menuBar, .hotkey, .shortcuts, .login: .app
        case .diagnostic, .updates, .backup, .wireGuard, .uninstall: .maintenance
        }
    }

    var label: String { String(localized: String.LocalizationValue(rawValue)) }

    /// Mots en plus du titre, en français et en anglais
    private var keywords: String {
        switch self {
        case .mode: "rotation serveur unique single server connection"
        case .profiles: "profil maison travail streaming home work profile"
        case .frequency: "rythme minutes intervalle durée changer interval frequency"
        case .order: "aléatoire hasard pays suite random country order"
        case .schedule: "nuit heure plage horaire night schedule time"
        case .battery: "batterie secteur énergie battery power"
        case .wifi: "wifi réseau maison câble network home ethernet"
        case .quiet: "appel téléchargement micro caméra call download do not disturb"
        case .apps: "app veille réveil pause sleep wake"
        case .killSwitch: "kill switch blocage coupure sécurité block protection"
        case .leaks: "fuite dns ipv6 adresse leak address test"
        case .speed: "débit vitesse rapide lent cloudflare speed fast slow latency temps de réponse pertes loss appels jeux calls games"
        case .dataCap: "données go forfait limite quota data cap gb"
        case .notifications: "rappel arrêté reminder stopped alerte prévenir résumé semaine mois alert notify summary weekly monthly"
        case .menuBar: "icône couleur compte à rebours menu bar icon countdown"
        case .hotkey: "clavier touche raccourci keyboard shortcut hotkey"
        case .shortcuts: "applescript raccourcis siri shortcuts automation"
        case .login: "démarrage ouverture session login startup launch"
        case .diagnostic: "problème panne vérifier rapport erreur santé problem check report error health"
        case .updates: "version mise à jour github update"
        case .backup: "sauvegarde restaurer exporter importer fichier backup restore export import"
        case .wireGuard: "wireguard wg tunnel"
        case .uninstall: "supprimer désinstaller retirer remove uninstall delete"
        }
    }

    /// Vrai si chaque mot cherché se trouve dans le titre (français ou traduit) ou les mots-clés
    func matches(_ query: String) -> Bool {
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let haystack = fold([rawValue, String(localized: String.LocalizationValue(rawValue)), keywords, tab.label].joined(separator: " "))
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
    }
}

struct SettingsPage: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation
    @StateObject var confirmUninstall = Box(false)
    @StateObject var restoreFile = Box<URL?>(nil)
    @StateObject var backupNote = Box<String?>(nil)
    @AppStorage(Notifier.alertsKey) var notifyAlerts = true
    @AppStorage(Notifier.changesKey) var notifyChanges = false
    @AppStorage(Notifier.upcomingKey) var notifyUpcoming = false
    @AppStorage(OffReminder.key) var offReminder = true
    @AppStorage(OffReminder.minutesKey) var offMinutes = OffReminder.defaultMinutes
    @AppStorage(WeeklySummary.key) var weeklySummary = true
    @AppStorage(MonthlyReport.key) var monthlyReport = true
    @AppStorage(MenuBarSetting.key) var menuBar = true
    @AppStorage(MenuBarLabel.colorKey) var menuBarColor = false
    @AppStorage(MenuBarLabel.countdownKey) var menuBarCountdown = false
    @AppStorage(Hotkey.key) var hotkeyOn = false
    @AppStorage(SmartRotation.countryKey) var differentCountry = true
    @ObservedObject var hotkey = Hotkey.shared
    @StateObject var loginItem = LoginItem()
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.autoKey) var autoUpdate = true
    // Ceux de « L'essentiel » ; les cartes les changent aussi
    @AppStorage(WiFiRules.onKey) var wifiOn = false
    @AppStorage(WiFiRules.startKey) var wifiStart = true
    @AppStorage(QuietTimes.callsKey) var quietCalls = true
    @StateObject var location = LocationAccess()
    /// Groupe déplié dans « Avancé » (vide : aucun)
    @AppStorage("settingsGroup") var openGroup = SettingsTab.rotation.rawValue
    /// Change à chaque réglage modifié, pour relire les valeurs affichées à droite
    @StateObject var changes = Box(0)

    /// Réglages qui ont un sens dans la situation actuelle
    func available(_ item: SettingsItem) -> Bool {
        switch item {
        case .frequency, .order, .schedule: !model.library.single
        case .battery: !model.library.single && BatteryMode.hasBattery
        default: true
        }
    }

    @ViewBuilder func card(_ item: SettingsItem) -> some View {
        switch item {
        case .mode: mode
        case .profiles: ProfilesCard()
        case .frequency: frequency
        case .order: order
        case .schedule: ScheduleCard()
        case .battery: BatteryCard()
        case .wifi: WiFiCard()
        case .quiet: QuietCard()
        case .apps: AppsCard()
        case .killSwitch: killSwitch
        case .leaks: LeakCard()
        case .speed: SpeedCard()
        case .dataCap: DataCapCard()
        case .notifications: notifications
        case .menuBar: menuBarCard
        case .hotkey: hotkeyCard
        case .shortcuts: ShortcutsCard()
        case .login: loginCard
        case .diagnostic: DiagnosticCard()
        case .updates: updates
        case .backup: backupCard
        case .wireGuard: wireGuard
        case .uninstall: uninstall
        }
    }

    let presets = [5, 10, 15, 30, 60, 120]

    var minutes: Binding<Int> {
        Binding(get: { model.library.minutes },
                set: { model.library.minutes = min(1440, max(1, $0)) })
    }

    var body: some View {
        GeometryReader { box in
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let item = navigation.setting, available(item) { opened(item) } else { essentials }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .surfaceCard()
                AdvancedSettings(page: self)
                    .frame(width: box.size.width < 1100 ? 344 : 460)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .surfaceCard()
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
        }
        .confirmationDialog("Désinstaller le service VPN ?", isPresented: $confirmUninstall.value) {
            Button("Désinstaller", role: .destructive) { model.uninstall() }
        } message: {
            Text("Le VPN sera coupé.")
        }
        .confirmationDialog("Remplacer la liste de serveurs et les réglages actuels ?",
                            isPresented: Binding(get: { restoreFile.value != nil }, set: { if !$0 { restoreFile.value = nil } })) {
            Button("Restaurer", role: .destructive) {
                if let url = restoreFile.value { backupNote.value = model.restoreBackup(from: url) }
                restoreFile.value = nil
            }
        } message: {
            Text("Les serveurs absents de la sauvegarde seront retirés. Le VPN en cours n'est pas touché tant que vous n'appliquez pas.")
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)) { _ in changes.value += 1 }
        // Au retour des Réglages Système, où ce choix peut aussi être changé
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }
}
