import SwiftUI

let env = ProcessInfo.processInfo.environment
let root = env["VPNROTATE_TEST_ROOT"] ?? ""
/// Dossier réservé à l'administrateur, rempli par install.sh
let helperPath = root + "/Library/PrivilegedHelperTools/local.vpnrotate"
let sharePath = helperPath + "/share"
let logPath = root + "/var/log/vpnrotate.log"
let plistPath = root + "/Library/LaunchDaemons/local.vpnrotate.plist"
let statsPlistPath = root + "/Library/LaunchDaemons/local.vpnrotate.stats.plist"

@MainActor
final class Model: ObservableObject {
    @Published var library = Library() { didSet { if library != oldValue { save(); syncPeers(); updateCountryWeek() } } }
    /// Empreinte de chaque serveur (voir ServerTraits.peer), pour repérer les doublons
    var peers: [UUID: String] = [:]
    @Published var applied: Library?
    @Published var installed = false
    @Published var hasWireGuard = false
    /// Dernier relevé du blocage hors VPN dans le pare-feu du Mac
    @Published var blockState: BlockState?
    @Published var currentID: String?
    @Published var interface: String?
    @Published var lastChange: Date?
    /// Aucun serveur ne répond : le tunnel reste en place en attendant (nil si connecté)
    @Published var waiting: WaitingTunnel?
    /// VPN en pause, jusqu'à ce que la reprise commence vraiment (nil sinon)
    @Published var paused: Pause?
    /// Connexion du Mac utilisée par le VPN (nil : hors VPN ou type inconnu)
    @Published var uplink: Uplink?
    /// Durée entre deux changements ; 0 : serveur unique, sans rotation
    @Published var interval: TimeInterval = 1800
    @Published var activeNames: [String: String] = [:]
    /// Serveurs mis de côté après des pannes répétées, avec la fin de la mise à l'écart
    @Published var benched: [String: Date] = [:]
    /// Échecs d'affilée de chaque serveur, pour repérer ceux qui ne répondent plus
    @Published var failures: [UUID: ServerFailures] = ServerFailures.load()
    /// Serveurs injoignables depuis la dernière connexion réussie, pas encore comptés
    var unconfirmedFailures: [String] = []
    /// Durées de connexion, coupures et dernière utilisation de chaque serveur
    @Published var records: [UUID: ServerRecord] = ServerRecord.load()
    /// Durée de chaque changement de serveur (SwitchChart.swift)
    @Published var switches: [SwitchPoint] = SwitchHistory.load()
    /// Derniers serveurs retirés, tant que le retrait peut être annulé
    @Published var removal: Removal?
    /// Dernier serveur vu « connecté » dans le journal : la durée du changement le suit
    var lastConnectedName: String?
    @Published var log: [String] = []
    /// Le journal en phrases simples (voir Journal.swift)
    @Published var events: [JournalEvent] = []
    @Published var stats: [ServerStat] = []
    /// Secondes passées dans chaque pays de sortie ces 7 derniers jours, pour colorer la carte
    @Published var countryWeek: [String: Double] = [:]
    @Published var statsSince: Date?
    @Published var statsEnabled = false
    /// Les scripts installés ne sont plus ceux de l'application
    @Published var scriptsOutdated = false
    @Published var history: [HistoryEntry] = []
    /// Données passées hors VPN, relevées par l'application tant qu'elle est ouverte
    @Published var offline: [HistoryEntry] = []
    @Published var ip: IPInfo?
    @Published var ipError = false
    /// Adresses visibles avec le VPN, la plus récente d'abord
    @Published var ipLog: [IPLogEntry] = IPLog.load()
    /// Session pendant laquelle l'adresse affichée a été relevée (nil : hors VPN).
    /// Pas l'identifiant du serveur : un serveur unique s'appelle toujours vpn01.
    @Published var ipChange: Date?
    /// Vrai si le serveur actuel sort avec la même adresse IP que le serveur précédent
    @Published var sameIP = false
    /// Session, serveur et adresse de la dernière connexion VPN relevée
    var lastVPNAddress: (session: Date, server: String, ip: String)?
    /// Dernière position relevée VPN arrêté ("latitude,longitude"), pour la carte
    @Published var homeLocation = UserDefaults.standard.string(forKey: "homeLocation") {
        didSet { cachedCircuit = nil }
    }
    /// Position relevée pour chaque serveur (par nom), pour tracer le circuit
    @Published var serverLocations =
        UserDefaults.standard.dictionary(forKey: "serverLocations") as? [String: String] ?? [:] {
        didSet { cachedCircuit = nil }
    }
    @Published var circuit: [Visit] = [] { didSet { cachedCircuit = nil } }
    let live = Live()
    /// Derniers temps de réponse mesurés, gardés seulement tant que l'application est ouverte
    @Published var latencies: [UUID: Latency] = [:]
    @Published var latencyDate: Date?
    @Published var measuring = false
    var measurement: PingCancel?
    @Published var busy = false
    /// Action en cours (premier mot envoyé à control.sh), pour la nommer à l'écran
    @Published var action: String?
    @Published var message: String?
    /// Notifications refusées dans les Réglages Système
    @Published var notificationsDenied = false

    let notifier = Notifier()
    /// Instance utilisée par les commandes AppleScript
    static weak var shared: Model?
    // Automatisations (Automation.swift)
    var automationCheck = Date.distantPast
    var offReminderCheck = Date.distantPast
    var offReminderReady = Date.distantPast
    var scheduleRetry = Date.distantPast
    var lastSSID: String?
    // Rotation intelligente (Smart.swift)
    var slowCheck = Date.distantPast
    var slowSession: Date?
    var slowSwitches: [Date] = []
    var fastSession: Date?
    var checkingSlow = false
    /// Historique des actions automatiques (changements pour lenteur, mesures de la semaine)
    @Published var smartLog: [SmartEvent] = SmartEvent.load()
    var autoSpeedAttempt = Date.distantPast
    var autoSpeedRunning = false
    // Appel ou téléchargement en cours (Quiet.swift)
    /// Raison du report affichée (nil : aucun report)
    @Published var holdReason: QuietReason?
    var holdUntil: Date?
    var holdStarted: Date?
    /// Report demandé depuis la notification, jusqu'à cette heure
    var snoozeUntil: Date?
    /// « Garder ce serveur » jusqu'à cette heure (gardé si l'app redémarre)
    @Published var profiles: [Profile] = Profile.load() { didSet { if profiles != oldValue { Profile.save(profiles) } } }
    /// Listes de serveurs (ServerLists.swift)
    @Published var serverLists: [ServerList] = ServerList.load() { didSet { if serverLists != oldValue { ServerList.save(serverLists) } } }
    @Published var keepUntil: Date? = KeepServer.load() { didSet { if keepUntil != oldValue { KeepServer.save(keepUntil) } } }
    /// Changement déjà annoncé (par l'heure du dernier changement)
    var upcomingWarned: Date?
    var holdExhausted = false
    var holdLogged = false
    var holdRequesting = false
    // Apps et réveil (Apps.swift)
    /// App qui a mis le VPN en pause (nil : pas de pause pour une app)
    @Published var appPause: String?
    var appPauseDeclined = false
    var appPauseRenewing = false
    var sleptAt: Date?
    /// Débits mesurés au fil du temps, par serveur (SpeedChart.swift)
    @Published var speedHistory: [UUID: [SpeedPoint]] = SpeedHistory.load()
    /// Relevés du tunnel : date, durée couverte, octets reçus
    var trafficSamples: [(Date, TimeInterval, UInt64)] = []
    @Published var checkingLeaks = false
    @Published var leakReport: LeakReport?
    /// Session déjà vérifiée automatiquement (une seule vérification par changement de serveur)
    var autoLeakSession: Date?
    /// Débit mesuré de chaque serveur
    @Published var speeds: [UUID: SpeedResult] = SpeedResult.load()
    /// Texte de progression du test de débit (nil : aucun test en cours)
    @Published var speedStatus: String?
    var speedTask: Task<Void, Never>?
    /// Taille du journal déjà lue : seules les lignes suivantes déclenchent une notification
    var logOffset: Int?
    /// Plus aucun serveur joignable, jusqu'à la prochaine connexion
    var failed = false
    /// Aucun serveur ne répond, mais le tunnel est gardé, jusqu'à la prochaine connexion
    var unanswered = false
    var downSince: Date?
    var downNotified = false
    /// Rétablissement déjà annoncé d'après le tunnel, avant que le journal ne note la connexion
    var recoveredAt: Date?

    let folder: URL
    var previous: (time: Date, interface: String?, bytes: [String: (UInt64, UInt64)])?
    var tickCount = 0
    var timer: Timer?
    var lastRefresh = Date.distantPast
    var lastSave = Date()
    var lastIPFetch = Date.distantPast
    /// Requête d'adresse en cours, pour ne pas en lancer deux pour le même serveur
    var fetchingIP: String?
    /// Surveillance des fichiers écrits par les scripts, à la place d'une relecture régulière
    var watchers: [String: DispatchSourceFileSystemObject] = [:]
    var pendingReload: DispatchWorkItem?
    var stamps: [String: FileStamp] = [:]
    var scriptsMatch = false
    var statsMatch = false
    /// Dernier contenu de stats.state
    var savedState: [String] = []
    /// Relevés hors VPN pas encore ajoutés à `offline`
    var pendingOffline: [HistoryEntry] = []
    private var cachedCircuit: Circuit?
    var uplinkReader = UplinkReader()
    var offlineFile: URL { folder.appendingPathComponent("offline.tsv") }
    /// Faux si le fichier existe mais n'a pas pu être lu : il ne faut pas l'écraser
    var offlineWritable = false
    var offlineChanged = false
    let store: LibraryStore
    /// Faux si la liste existe mais n'a pas pu être lue : il ne faut pas l'écraser
    var libraryWritable = true
    /// Sauvegarde du jour déjà faite
    var lastBackup: URL?
    /// Sauvegardes automatiques, la plus récente d'abord
    @Published var automaticBackups: [URL] = []

    init() {
        defer { Model.shared = self }
        if let custom = env["VPNROTATE_LIBRARY"] {
            folder = URL(fileURLWithPath: custom)
        } else {
            folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("VPNRotation")
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        store = LibraryStore(folder: folder)
        var loaded = Library(), notice: String?, recovered = false
        switch store.load() {
        case .ready(let saved): loaded = saved
        case .new: break
        case .recovered(let saved, let date):
            loaded = saved
            recovered = true
            notice = String(localized: "La liste de serveurs était illisible : elle a été reprise de la sauvegarde automatique du \(date.formatted(date: .abbreviated, time: .shortened)).")
        case .lost(let copy):
            notice = String(localized: "La liste de serveurs est illisible. L'ancien fichier est gardé sous le nom « \(copy) ». Vous pouvez restaurer une sauvegarde dans les réglages.")
        case .locked:
            libraryWritable = false
            notice = String(localized: "La liste de serveurs n'a pas pu être lue. Rien ne sera enregistré, pour ne pas l'écraser : quittez puis rouvrez l'application.")
        }
        Self.describe(&loaded, in: folder)
        library = loaded
        message = notice
        if recovered { save() }
        automaticBackups = store.backups()
        syncPeers()
        applied = read("applied.json")
        loadOffline()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveOffline() }
        }
        // Fenêtre affichée ou non : le rythme de la mesure en dépend
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Après coup : une fenêtre qui se ferme est encore visible pendant la notification
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateVisibility() } }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
                self?.wentToSleep()
            }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // Le temps passé en veille n'est pas du temps hors VPN
            MainActor.assumeIsolated {
                self?.previous?.time = Date()
                self?.reload()
                self?.wokeUp()
            }
        }
        watchApps()
        refresh()
        lastRefresh = Date()
        watchFiles()
        startTicking()
        if notifier.alerts || notifier.changes || notifier.upcoming || OffReminder.on { enableNotifications() }
        notifier.onSnooze = { [weak self] in MainActor.assumeIsolated { self?.snooze() } }
        notifier.onStart = { [weak self] in MainActor.assumeIsolated { self?.startFromReminder() } }
    }

    /// Demande l'autorisation de macOS et note si elle est refusée
    func enableNotifications() {
        notifier.authorize { [weak self] denied in self?.assign(\.notificationsDenied, denied) }
    }

    /// Le circuit placé sur la carte, recalculé seulement quand ses données changent
    var circuitMap: Circuit {
        if let cachedCircuit { return cachedCircuit }
        let result = Circuit(visits: circuit, locations: serverLocations, home: homeLocation)
        cachedCircuit = result
        return result
    }

    var currentName: String? { currentID.map { activeNames[$0] ?? $0 } }
    /// Serveur connecté, ou celui dont on attend la réponse
    var tunnelName: String? { currentName ?? waiting.map { activeNames[$0.id] ?? $0.id } }
    /// Carte du tunnel, que le serveur réponde ou non
    var tunnelInterface: String? { interface ?? waiting?.interface }
    /// Début de la connexion ou de l'attente en cours (nil : hors VPN)
    var session: Date? { lastChange ?? waiting?.since }
    var enabledCount: Int { library.servers.filter(\.enabled).count }
    var pending: Bool { installed && applied?.service != library.service }
    /// Assez de serveurs choisis pour le mode demandé
    var canStart: Bool { library.selected.count >= (library.single ? 1 : 2) }
    var startHint: String { library.single ? String(localized: "Choisissez un serveur") : String(localized: "Cochez au moins 2 serveurs") }
    /// Le service installé reste sur un seul serveur, même si un autre mode attend d'être appliqué
    var singleRunning: Bool { installed && interval == 0 }

    /// Serveur connecté, retrouvé par son rang dans ce qui a été installé
    var connectedServer: UUID? { currentID.flatMap(installedServer) }

    /// Serveur installé sous cet identifiant (vpn01, vpn02…)
    private func installedServer(_ id: String) -> UUID? {
        guard let rank = Int(id.dropFirst(3)),
              let servers = applied?.selected, servers.indices.contains(rank - 1) else { return nil }
        return servers[rank - 1].id
    }

    func isFavorite(installed id: String) -> Bool {
        guard let server = installedServer(id) else { return false }
        return library.servers.contains { $0.id == server && $0.favorite }
    }
}
