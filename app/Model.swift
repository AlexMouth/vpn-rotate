import SwiftUI

private let env = ProcessInfo.processInfo.environment
private let root = env["VPNROTATE_TEST_ROOT"] ?? ""
/// Dossier réservé à l'administrateur, rempli par install.sh
let helperPath = root + "/Library/PrivilegedHelperTools/local.vpnrotate"
let sharePath = helperPath + "/share"
let logPath = root + "/var/log/vpnrotate.log"
let plistPath = root + "/Library/LaunchDaemons/local.vpnrotate.plist"
let statsPlistPath = root + "/Library/LaunchDaemons/local.vpnrotate.stats.plist"

struct Server: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var enabled = true
    /// Pour retrouver le serveur plus vite : sans effet sur le VPN
    var favorite = false
    /// Fournisseur VPN ("" : inconnu, nil : pas encore deviné)
    var provider: String?
    /// Secure Core, P2P… (nil : pas encore deviné)
    var kinds: [ServerKind]?
    var file: String { "\(id.uuidString).conf" }
}

extension Server {
    // Sans ceci, une liste enregistrée avant l'ajout d'un champ serait illisible, donc perdue
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        // Un type inconnu (version plus récente) ne doit pas rendre toute la liste illisible : il est redeviné
        kinds = try? c.decodeIfPresent([ServerKind].self, forKey: .kinds)
    }
}

struct Library: Codable, Equatable {
    var servers: [Server] = []
    var minutes = 30
    var random = false
    /// Bloque le trafic hors du tunnel (pare-feu pf)
    var killSwitch = true
    /// Reste sur un seul serveur, sans rotation
    var single = false
    /// Serveur de ce mode, gardé quand on repasse en rotation
    var singleServer: UUID?

    init() {}

    // Les réglages enregistrés avant l'ajout d'un champ restent lisibles
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        servers = try c.decodeIfPresent([Server].self, forKey: .servers) ?? []
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 30
        random = try c.decodeIfPresent(Bool.self, forKey: .random) ?? false
        killSwitch = try c.decodeIfPresent(Bool.self, forKey: .killSwitch) ?? true
        single = try c.decodeIfPresent(Bool.self, forKey: .single) ?? false
        singleServer = try c.decodeIfPresent(UUID.self, forKey: .singleServer)
    }

    /// Serveurs à installer, dans l'ordre : vpn01, vpn02…
    var selected: [Server] { servers.filter { single ? $0.id == singleServer : $0.enabled } }

    /// Seulement ce qui change le service : le reste n'a pas besoin d'être appliqué
    var service: Library {
        var result = self
        if single {
            result.servers = selected.map { Server(id: $0.id, name: $0.name) }
            result.minutes = 30
            result.random = false
        } else {
            result.singleServer = nil
            for index in result.servers.indices {
                result.servers[index].favorite = false
                result.servers[index].provider = nil
                result.servers[index].kinds = nil
            }
        }
        return result
    }
}

struct IPInfo: Decodable, Equatable {
    let ip: String
    let city: String?
    let country: String?
    let org: String?
    let loc: String?
}

/// Services qui donnent l'adresse publique : le second ne sert que si le premier ne répond pas
enum IPService: CaseIterable {
    case main, spare

    var url: URL {
        switch self {
        case .main: URL(string: "https://ipinfo.io/json")!
        case .spare: URL(string: "https://ipwho.is/")!
        }
    }

    func decode(_ data: Data) throws -> IPInfo {
        guard self == .spare else { return try JSONDecoder().decode(IPInfo.self, from: data) }
        struct Reply: Decodable {
            struct Network: Decodable { let asn: Int?; let org: String? }
            let success: Bool
            let ip: String
            let city, country_code: String?
            let latitude, longitude: Double?
            let connection: Network?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.success else { throw URLError(.badServerResponse) }
        // Même présentation que le premier service : « AS13335 Cloudflare », « 48.85,2.35 »
        let org = [reply.connection?.asn.map { "AS\($0)" }, reply.connection?.org].compactMap { $0 }.joined(separator: " ")
        var loc: String?
        if let latitude = reply.latitude, let longitude = reply.longitude { loc = "\(latitude),\(longitude)" }
        return IPInfo(ip: reply.ip, city: reply.city, country: reply.country_code, org: org.isEmpty ? nil : org, loc: loc)
    }

    static func fetch(with session: URLSession) async throws -> (IPInfo, IPService) {
        var failure: Error = URLError(.unknown)
        for service in allCases {
            var request = URLRequest(url: service.url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = service == .main ? 8 : 5
            do {
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                return (try service.decode(data), service)
            } catch {
                failure = error
                // Mac hors ligne : le second service ne répondrait pas non plus
                if (error as? URLError)?.code == .notConnectedToInternet { break }
            }
        }
        throw failure
    }
}

/// Cumul enregistré par stats.sh pour un serveur
struct ServerStat: Identifiable, Equatable {
    let id: String
    var name: String
    var seconds: Double = 0
    var received: Int64 = 0
    var sent: Int64 = 0
    var bytes: Int64 { received + sent }
}

struct Sample: Identifiable {
    let id: Int
    let down: Double
    let up: Double
}

/// Données du tunnel depuis la connexion au serveur en cours
struct Connection {
    let start: Date
    /// Octets reçus et envoyés au dernier relevé de WireGuard
    var recorded: (UInt64, UInt64)
    /// Mesuré sur la carte réseau depuis ce relevé
    var since: (UInt64, UInt64) = (0, 0)
    var received: UInt64 = 0
    var sent: UInt64 = 0

    mutating func update(recorded new: (UInt64, UInt64), traffic: (UInt64, UInt64)) {
        if new == recorded {
            since = (since.0 + traffic.0, since.1 + traffic.1)
        } else {
            recorded = new
            since = (0, 0)
        }
        // Un total affiché ne recule pas quand le relevé corrige l'estimation
        received = max(received, recorded.0 + since.0)
        sent = max(sent, recorded.1 + since.1)
    }
}

/// Compteurs d'octets (64 bits) des cartes réseau "en*". Les compteurs 32 bits de
/// getifaddrs repartent de zéro tous les 4 Go et obligeaient à relever chaque seconde.
func byteCounters() -> [String: (UInt64, UInt64)] {
    var result: [String: (UInt64, UInt64)] = [:]
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    var length = 0
    guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return result }
    // Marge si une interface apparaît entre les deux appels
    length += 512
    var buffer = [UInt8](repeating: 0, count: length)
    guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return result }
    buffer.withUnsafeBytes { raw in
        let header = MemoryLayout<if_msghdr2>.size
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
            let size = Int(message.ifm_msglen)
            guard size > 0 else { break }
            defer { offset += size }
            guard Int32(message.ifm_type) == RTM_IFINFO2,
                  offset + header + MemoryLayout<sockaddr_dl>.size <= length else { continue }
            let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
            // Le nom de l'interface suit l'en-tête, dans l'adresse de lien
            let link = raw.loadUnaligned(fromByteOffset: offset + header, as: sockaddr_dl.self)
            let start = offset + header + MemoryLayout.offset(of: \sockaddr_dl.sdl_data)!
            guard start + Int(link.sdl_nlen) <= length else { continue }
            let name = String(decoding: raw[start..<start + Int(link.sdl_nlen)], as: UTF8.self)
            guard name.hasPrefix("en") else { continue }
            result[name] = (info.ifm_data.ifi_ibytes, info.ifm_data.ifi_obytes)
        }
    }
    return result
}

/// Octets passés entre deux lectures des compteurs
func traffic(from old: [String: (UInt64, UInt64)], to new: [String: (UInt64, UInt64)],
             seconds: TimeInterval) -> (UInt64, UInt64) {
    // Au-delà de 12 Gbit/s, l'écart vient d'une interface recréée, pas du trafic
    let limit = max(seconds, 1) * 1.5e9
    var received: UInt64 = 0, sent: UInt64 = 0
    for (name, value) in new {
        guard let before = old[name] else { continue }
        // Un compteur qui recule : interface recréée, rien à compter
        if value.0 >= before.0, Double(value.0 - before.0) < limit { received += value.0 - before.0 }
        if value.1 >= before.1, Double(value.1 - before.1) < limit { sent += value.1 - before.1 }
    }
    return (received, sent)
}

/// Empreinte d'un fichier : évite de le relire tant qu'il n'a pas changé
private struct FileStamp: Equatable {
    var seconds = 0, nanoseconds = 0
    var size: off_t = 0
    var inode: ino_t = 0

    init(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        size = info.st_size
        inode = info.st_ino
    }
}

/// Ce qui change chaque seconde, à part : seule la carte de débit se redessine
@MainActor
final class Live: ObservableObject {
    private(set) var samples: [Sample] = []
    private(set) var connection: Connection?
    /// Fenêtre cachée : les mesures continuent, plus espacées, sans rien redessiner
    var visible = true {
        didSet {
            guard visible != oldValue else { return }
            // Le graphique repart de zéro : des points pris toutes les 30 s n'y ont pas leur place
            if visible { objectWillChange.send() } else { samples = [] }
        }
    }

    /// `oldest` : les relevés jusqu'à ce numéro sortent de la fenêtre affichée
    func record(_ sample: Sample?, oldest: Int, connection: Connection?) {
        let count = samples.count
        if let sample { samples.append(sample) }
        samples.removeAll { $0.id <= oldest }
        let changed = sample != nil || samples.count != count
            || connection?.start != self.connection?.start
            || connection?.received != self.connection?.received || connection?.sent != self.connection?.sent
        self.connection = connection
        // Rien de neuf : rien à redessiner
        if visible, changed { objectWillChange.send() }
    }
}

/// Pause demandée. Dates passées : elle est finie, la reprise n'a pas encore commencé.
struct Pause: Equatable {
    let start: Date
    let end: Date

    static let over = Pause(start: .distantPast, end: .distantPast)

    /// Mêmes vérifications que pause_active dans net.sh, sauf le redémarrage du Mac :
    /// un fichier vide, illisible ou incorrect veut dire que le VPN doit reprendre.
    init(file text: String, now: Date = Date()) {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, let start = Int(parts[0]), let end = Int(parts[1]),
              start > 0, end > start, end - start <= 3600,
              TimeInterval(start) <= now.timeIntervalSince1970 else { self = .over; return }
        self.init(start: Date(timeIntervalSince1970: TimeInterval(start)),
                  end: Date(timeIntervalSince1970: TimeInterval(end)))
    }

    private init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

/// Tunnel monté dont le serveur ne répond pas encore
struct WaitingTunnel: Equatable {
    let id: String
    let interface: String
    let since: Date
}

@MainActor
final class Model: ObservableObject {
    @Published var library = Library() { didSet { if library != oldValue { save(); syncPeers(); updateCountryWeek() } } }
    /// Empreinte de chaque serveur (voir ServerTraits.peer), pour repérer les doublons
    private var peers: [UUID: String] = [:]
    @Published var applied: Library?
    @Published var installed = false
    @Published var hasWireGuard = false
    @Published var currentID: String?
    @Published var interface: String?
    @Published var lastChange: Date?
    /// Aucun serveur ne répond : le tunnel reste en place en attendant (nil si connecté)
    @Published private(set) var waiting: WaitingTunnel?
    /// VPN en pause, jusqu'à ce que la reprise commence vraiment (nil sinon)
    @Published private(set) var paused: Pause?
    /// Connexion du Mac utilisée par le VPN (nil : hors VPN ou type inconnu)
    @Published private(set) var uplink: Uplink?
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
    @Published private(set) var events: [JournalEvent] = []
    @Published var stats: [ServerStat] = []
    /// Secondes passées dans chaque pays de sortie ces 7 derniers jours, pour colorer la carte
    @Published private(set) var countryWeek: [String: Double] = [:]
    @Published var statsSince: Date?
    @Published var statsEnabled = false
    /// Les scripts installés ne sont plus ceux de l'application
    @Published var scriptsOutdated = false
    @Published var history: [HistoryEntry] = []
    /// Données passées hors VPN, relevées par l'application tant qu'elle est ouverte
    @Published private(set) var offline: [HistoryEntry] = []
    @Published var ip: IPInfo?
    @Published var ipError = false
    /// Adresses visibles avec le VPN, la plus récente d'abord
    @Published var ipLog: [IPLogEntry] = IPLog.load()
    /// Session pendant laquelle l'adresse affichée a été relevée (nil : hors VPN).
    /// Pas l'identifiant du serveur : un serveur unique s'appelle toujours vpn01.
    @Published private(set) var ipChange: Date?
    /// Vrai si le serveur actuel sort avec la même adresse IP que le serveur précédent
    @Published private(set) var sameIP = false
    /// Session, serveur et adresse de la dernière connexion VPN relevée
    private var lastVPNAddress: (session: Date, server: String, ip: String)?
    /// Dernière position relevée VPN arrêté ("latitude,longitude"), pour la carte
    @Published private(set) var homeLocation = UserDefaults.standard.string(forKey: "homeLocation") {
        didSet { cachedCircuit = nil }
    }
    /// Position relevée pour chaque serveur (par nom), pour tracer le circuit
    @Published private(set) var serverLocations =
        UserDefaults.standard.dictionary(forKey: "serverLocations") as? [String: String] ?? [:] {
        didSet { cachedCircuit = nil }
    }
    @Published private(set) var circuit: [Visit] = [] { didSet { cachedCircuit = nil } }
    let live = Live()
    /// Derniers temps de réponse mesurés, gardés seulement tant que l'application est ouverte
    @Published private(set) var latencies: [UUID: Latency] = [:]
    @Published private(set) var latencyDate: Date?
    @Published private(set) var measuring = false
    private var measurement: PingCancel?
    @Published var busy = false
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
    private var logOffset: Int?
    /// Plus aucun serveur joignable, jusqu'à la prochaine connexion
    private var failed = false
    /// Aucun serveur ne répond, mais le tunnel est gardé, jusqu'à la prochaine connexion
    private var unanswered = false
    private var downSince: Date?
    private var downNotified = false
    /// Rétablissement déjà annoncé d'après le tunnel, avant que le journal ne note la connexion
    private var recoveredAt: Date?

    private let folder: URL
    private var previous: (time: Date, interface: String?, bytes: [String: (UInt64, UInt64)])?
    private var tickCount = 0
    private var timer: Timer?
    private var lastRefresh = Date.distantPast
    private var lastSave = Date()
    private var lastIPFetch = Date.distantPast
    /// Requête d'adresse en cours, pour ne pas en lancer deux pour le même serveur
    private var fetchingIP: String?
    /// Surveillance des fichiers écrits par les scripts, à la place d'une relecture régulière
    private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    private var pendingReload: DispatchWorkItem?
    private var stamps: [String: FileStamp] = [:]
    private var scriptsMatch = false
    private var statsMatch = false
    /// Dernier contenu de stats.state
    private var savedState: [String] = []
    /// Relevés hors VPN pas encore ajoutés à `offline`
    private var pendingOffline: [HistoryEntry] = []
    private var cachedCircuit: Circuit?
    private var uplinkReader = UplinkReader()
    private var offlineFile: URL { folder.appendingPathComponent("offline.tsv") }
    /// Faux si le fichier existe mais n'a pas pu être lu : il ne faut pas l'écraser
    private var offlineWritable = false
    private var offlineChanged = false
    private let store: LibraryStore
    /// Faux si la liste existe mais n'a pas pu être lue : il ne faut pas l'écraser
    private var libraryWritable = true
    /// Sauvegarde du jour déjà faite
    private var lastBackup: URL?
    /// Sauvegardes automatiques, la plus récente d'abord
    @Published private(set) var automaticBackups: [URL] = []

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

    // MARK: Bibliothèque

    private func read(_ name: String) -> Library? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(Library.self, from: data)
    }

    private func write(_ value: Library, to name: String) {
        do {
            try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            message = String(localized: "Enregistrement impossible : \(error.localizedDescription)")
        }
    }

    private func save() {
        guard libraryWritable else {
            message = String(localized: "Modification non enregistrée : la liste de serveurs n'a pas pu être lue. Quittez puis rouvrez l'application.")
            return
        }
        write(library, to: "library.json")
    }

    /// Lit l'empreinte des serveurs nouveaux et oublie celle des serveurs retirés
    private func syncPeers() {
        let ids = Set(library.servers.map(\.id))
        peers = peers.filter { ids.contains($0.key) }
        for server in library.servers where peers[server.id] == nil {
            let file = folder.appendingPathComponent(server.file)
            peers[server.id] = ServerTraits.peer(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    /// Serveurs en double, chacun avec celui qui est gardé (en favori, sinon coché, sinon le premier)
    var duplicates: [UUID: Server] {
        var groups: [String: [Server]] = [:]
        for server in library.servers {
            guard let peer = peers[server.id], !peer.isEmpty else { continue }
            groups[peer, default: []].append(server)
        }
        var result: [UUID: Server] = [:]
        for group in groups.values where group.count > 1 {
            let kept = group.first(where: \.favorite) ?? group.first(where: \.enabled) ?? group[0]
            for server in group where server.id != kept.id { result[server.id] = kept }
        }
        return result
    }

    /// Retire les doublons, en gardant un exemplaire de chaque serveur
    func removeDuplicates() {
        let extra = Set(duplicates.keys)
        remove(library.servers.filter { extra.contains($0.id) })
    }

    /// Fournisseur et type des serveurs ajoutés avant cette fonction, lus dans leur copie du .conf
    private static func describe(_ library: inout Library, in folder: URL) {
        for index in library.servers.indices
        where library.servers[index].provider == nil || library.servers[index].kinds == nil {
            let file = folder.appendingPathComponent(library.servers[index].file)
            library.servers[index].describe(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        }
    }

    /// Devine de nouveau le fournisseur et le type d'un serveur, après un choix à la main
    func redescribe(_ id: UUID) {
        guard let index = library.servers.firstIndex(where: { $0.id == id }) else { return }
        var server = library.servers[index]
        server.provider = nil
        server.kinds = nil
        let file = folder.appendingPathComponent(server.file)
        server.describe(config: (try? String(contentsOf: file, encoding: .utf8)) ?? "")
        library.servers[index] = server
    }

    func add(_ urls: [URL]) {
        var rejected: [String] = [], twins: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let name = url.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "\t", with: " ")
            guard url.pathExtension.lowercased() == "conf",
                  let text = try? String(contentsOf: url, encoding: .utf8), Self.validConfig(text)
            else {
                rejected.append(url.lastPathComponent)
                continue
            }
            // Même serveur qu'un autre déjà dans la liste : pas ajouté une deuxième fois
            let peer = ServerTraits.peer(config: text)
            if !peer.isEmpty, let twin = library.servers.first(where: { peers[$0.id] == peer }) {
                twins.append(String(localized: "\(name) (comme \(twin.name))"))
                continue
            }
            var server = Server(name: name)
            server.describe(config: text)
            let target = folder.appendingPathComponent(server.file)
            if FileManager.default.createFile(atPath: target.path, contents: Data(text.utf8),
                                              attributes: [.posixPermissions: 0o600]) {
                library.servers.append(server)
            } else {
                rejected.append(url.lastPathComponent)
            }
        }
        var notes: [String] = []
        if !rejected.isEmpty { notes.append(String(localized: "Fichiers refusés : \(rejected.joined(separator: ", "))")) }
        if !twins.isEmpty { notes.append(String(localized: "Déjà dans la liste : \(twins.joined(separator: ", "))")) }
        message = notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    /// Fichier WireGuard acceptable : sans commande à lancer, car le service tourne en administrateur
    nonisolated static func validConfig(_ text: String) -> Bool {
        text.contains("[Interface]") && text.contains("[Peer]")
            && text.range(of: "(?im)^\\s*(pre|post)(up|down)\\s*=", options: .regularExpression) == nil
    }

    // MARK: Sauvegarde

    private static let backupPreferences = [Notifier.alertsKey, Notifier.changesKey, Notifier.upcomingKey, MenuBarSetting.key, MenuBarLabel.colorKey, MenuBarLabel.countdownKey,
                                            Hotkey.key, Updater.autoKey, "showCircuit", "groupByCountry",
                                            QuietTimes.callsKey, QuietTimes.downloadsKey, WeeklySummary.key, MonthlyReport.key,
                                            SmartRotation.slowKey, SmartRotation.fastKey, SmartRotation.weeklyKey, SmartRotation.countryKey,
                                            LeakWatch.key, NightSchedule.onKey, WiFiRules.onKey, WiFiRules.startKey,
                                            AppRules.holdOnKey, AppRules.pauseOnKey, WakeRotation.key, DataCap.onKey, BatteryMode.onKey, OffReminder.key]
    private static let backupNumbers = [NightSchedule.startKey, NightSchedule.endKey, NightSchedule.minutesKey,
                                        WakeRotation.minutesKey, Hotkey.codeKey, Hotkey.modifiersKey,
                                        ServerSort.key, ServerGrouping.key, DataCap.gigabytesKey, BatteryMode.factorKey, OffReminder.minutesKey]
    private static let backupLists = [WiFiRules.trustedKey, AppRules.holdKey, AppRules.pauseKey]

    /// Écrit la sauvegarde ; rend faux en cas d'échec (message affiché)
    @discardableResult
    func exportBackup(to url: URL) -> Bool {
        do {
            try currentBackup().write(to: url)
            return true
        } catch {
            message = String(localized: "Sauvegarde impossible : \(error.localizedDescription)")
            return false
        }
    }

    /// Une fois par jour, sur ce Mac. Une liste vide ne remplace pas les sauvegardes d'une liste remplie.
    private func backUpDaily(now: Date) {
        let day = store.backupURL(for: now)
        guard day != lastBackup, !library.servers.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: day.path) {
            // Échec (disque plein…) : nouvel essai au prochain contrôle
            guard (try? store.save(currentBackup(), now: now)) != nil else { return }
        }
        lastBackup = day
        automaticBackups = store.backups()
    }

    private func currentBackup() -> Backup {
        var configs: [String: String] = [:]
        for server in library.servers {
            if let text = try? String(contentsOf: folder.appendingPathComponent(server.file), encoding: .utf8) {
                configs[server.id.uuidString] = text
            }
        }
        var preferences: [String: Bool] = [:]
        for key in Self.backupPreferences {
            if let value = UserDefaults.standard.object(forKey: key) as? Bool { preferences[key] = value }
        }
        var numbers: [String: Int] = [:]
        for key in Self.backupNumbers {
            if let value = UserDefaults.standard.object(forKey: key) as? Int { numbers[key] = value }
        }
        var lists: [String: [String]] = [:]
        for key in Self.backupLists {
            if let value = UserDefaults.standard.stringArray(forKey: key) { lists[key] = value }
        }
        return Backup(library: library, configs: configs, preferences: preferences,
                      numbers: numbers, lists: lists, profiles: profiles, serverLists: serverLists)
    }

    /// Remplace la liste des serveurs et les réglages par ceux de la sauvegarde.
    /// Rend un résumé, ou nil en cas d'échec (message affiché). Le service n'est pas touché : il faut appliquer.
    func restoreBackup(from url: URL) -> String? {
        guard let backup = Backup.read(url) else {
            message = String(localized: "Ce fichier n'est pas une sauvegarde de VPN Rotate.")
            return nil
        }
        var restored = backup.library
        restored.minutes = min(1440, max(1, restored.minutes))
        restored.servers = restored.servers.filter { backup.configs[$0.id.uuidString].map(Self.validConfig) ?? false }
        for index in restored.servers.indices {
            restored.servers[index].name = restored.servers[index].name
                .replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
        }
        let skipped = backup.library.servers.count - restored.servers.count
        if let single = restored.singleServer, !restored.servers.contains(where: { $0.id == single }) {
            restored.singleServer = nil
        }
        if restored.single && restored.singleServer == nil { restored.single = false }

        // Fichiers d'abord, chacun remplacé d'un coup : un échec ne fait perdre aucun fichier
        for server in restored.servers {
            do {
                try PrivateFile.write(Data(backup.configs[server.id.uuidString]!.utf8),
                                      to: folder.appendingPathComponent(server.file))
            } catch {
                message = String(localized: "Restauration impossible : le fichier de \(server.name) n'a pas pu être écrit.")
                return nil
            }
        }
        // Remplacement demandé : même une liste qui n'a pas pu être lue peut l'être
        libraryWritable = true
        let kept = Set(restored.servers.map(\.id))
        for server in library.servers where !kept.contains(server.id) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(server.file))
            latencies[server.id] = nil
        }
        if latencies.isEmpty { latencyDate = nil }
        Self.describe(&restored, in: folder)
        peers = [:]
        removal = nil
        library = restored
        for (key, value) in backup.preferences where Self.backupPreferences.contains(key) {
            UserDefaults.standard.set(value, forKey: key)
        }
        // Heures de 0 à 23, rythme parmi les choix proposés
        for (key, value) in backup.numbers ?? [:] where Self.backupNumbers.contains(key) {
            let valid = switch key {
            case NightSchedule.minutesKey: NightSchedule.choices.contains(value)
            case WakeRotation.minutesKey: WakeRotation.choices.contains(value)
            case OffReminder.minutesKey: OffReminder.choices.contains(value)
            case Hotkey.codeKey: (0..<128).contains(value)
            case Hotkey.modifiersKey: Hotkey.validModifiers(value)
            case ServerSort.key: ServerSort(rawValue: value) != nil
            case ServerGrouping.key: value == -1 || ServerGrouping(rawValue: value) != nil
            case DataCap.gigabytesKey: DataCap.range.contains(value)
            case BatteryMode.factorKey: BatteryMode.choices.contains(value)
            default: (0..<24).contains(value)
            }
            if valid { UserDefaults.standard.set(value, forKey: key) }
        }
        for (key, value) in backup.lists ?? [:] where Self.backupLists.contains(key) {
            let kept = key == WiFiRules.trustedKey ? Array(value.prefix(100)) : Array(value.filter(AppRules.valid).prefix(AppRules.limit))
            UserDefaults.standard.set(kept, forKey: key)
        }
        if let saved = backup.profiles {
            profiles = Array(saved.prefix(Profile.limit)).map { profile in
                var kept = profile
                kept.name = Profile.clean(profile.name)
                kept.minutes = min(1440, max(1, profile.minutes))
                return kept
            }.filter { !$0.name.isEmpty }
        }
        if let saved = backup.serverLists {
            serverLists = Array(saved.prefix(ServerList.limit)).map { list in
                var kept = list
                kept.name = ServerList.clean(list.name)
                return kept
            }.filter { !$0.name.isEmpty }
        }
        lastSSID = nil
        scheduleRetry = .distantPast
        Hotkey.shared.reload()
        message = nil

        let count = restored.servers.count
        let savedAt = backup.date.formatted(date: .abbreviated, time: .shortened)
        var summary = count == 1 ? String(localized: "Sauvegarde du \(savedAt) restaurée : 1 serveur.")
            : String(localized: "Sauvegarde du \(savedAt) restaurée : \(count) serveurs.")
        if skipped > 0 { summary += " " + (skipped == 1 ? String(localized: "1 ignoré (fichier absent ou refusé).") : String(localized: "\(skipped) ignorés (fichier absent ou refusé).")) }
        return summary
    }

    /// Retire des serveurs en une fois ; « Annuler » les remet tous
    func remove(_ servers: [Server]) {
        let ids = Set(servers.map(\.id))
        let items = library.servers.enumerated().filter { ids.contains($0.element.id) }.map { index, server in
            Removal.Item(server: server, index: index,
                         config: try? Data(contentsOf: folder.appendingPathComponent(server.file)),
                         latency: latencies[server.id], record: records[server.id], failures: failures[server.id])
        }
        guard !items.isEmpty else { return }
        let removed = Removal(items: items, latencyDate: latencyDate, kept: Set(library.servers.map(\.id)).subtracting(ids))
        library.servers.removeAll { ids.contains($0.id) }
        for item in items {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.server.file))
            latencies[item.server.id] = nil
        }
        if latencies.isEmpty { latencyDate = nil }
        removal = removed
        DispatchQueue.main.asyncAfter(deadline: .now() + Removal.delay) { [weak self] in
            // Un retrait plus récent a son propre délai
            if self?.removal?.id == removed.id { self?.removal = nil }
        }
    }

    /// Remet les derniers serveurs retirés, à leur place et avec leurs mesures
    func undoRemoval() {
        guard var removed = removal else { return }
        // Même fichier ajouté de nouveau entre-temps : le remettre ferait un doublon
        let added = Set(library.servers.filter { !removed.kept.contains($0.id) }.compactMap { peers[$0.id] })
        removed.items.removeAll { item in
            guard let config = item.config else { return false }
            let peer = ServerTraits.peer(config: String(decoding: config, as: UTF8.self))
            return !peer.isEmpty && added.contains(peer)
        }
        // Fichiers d'abord : sans eux, les serveurs remis ne marcheraient pas
        for item in removed.items {
            guard let config = item.config else { continue }
            do {
                try PrivateFile.write(config, to: folder.appendingPathComponent(item.server.file))
            } catch {
                message = String(localized: "Annulation impossible : le fichier de \(item.server.name) n'a pas pu être écrit.")
                return
            }
        }
        removal = nil
        library.servers = removed.restored(in: library.servers)
        for item in removed.items {
            let id = item.server.id
            if let latency = item.latency { latencies[id] = latency }
            if let record = item.record { records[id] = record }
            if let failure = item.failures { failures[id] = failure }
        }
        if latencyDate == nil, !latencies.isEmpty { latencyDate = removed.latencyDate }
        ServerRecord.save(records)
        ServerFailures.save(failures)
    }

    // MARK: Temps de réponse

    /// Serveurs au temps de réponse le plus court (plusieurs si égalité).
    /// Vide s'il n'y a pas au moins deux serveurs mesurés à comparer.
    var fastest: [Server] {
        let measured = library.servers.filter { latencies[$0.id]?.milliseconds != nil }
        guard measured.count >= 2,
              let best = measured.compactMap({ latencies[$0.id]?.milliseconds }).min() else { return [] }
        return measured.filter { latencies[$0.id]?.milliseconds == best }
    }

    /// Mesure tous les serveurs de la liste, VPN arrêté : sinon le ping passerait par
    /// le tunnel (temps faussé) ou serait arrêté par le blocage hors VPN
    func measureLatencies() {
        guard !busy, !measuring, !library.servers.isEmpty else { return }
        refresh()
        guard !installed, tunnelInterface == nil else {
            message = String(localized: "Arrêtez d'abord le VPN : les temps de réponse se mesurent sans lui, sinon ils seraient faussés.")
            return
        }
        let cards: PingCards
        do {
            cards = try PingCards.current()
        } catch PingCards.Failure.otherVPN {
            message = String(localized: "Un autre VPN est actif : coupez-le pour mesurer les temps de réponse.")
            return
        } catch {
            message = String(localized: "Pas de connexion réseau : les temps de réponse ne peuvent pas être mesurés.")
            return
        }

        var hosts: [UUID: String] = [:]
        for server in library.servers {
            hosts[server.id] = Pinger.host(in: contents(folder.appendingPathComponent(server.file).path))
        }
        let servers = library.servers.map(\.id)
        let current = PingCancel()
        measurement = current
        measuring = true
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Pinger.measure(Set(hosts.values), cards: cards) { current.cancelled }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Une action a interrompu cette mesure : ses résultats ne valent rien
                    guard self.measurement === current else { return }
                    self.cancelMeasurement()
                    self.refresh()
                    guard !self.installed, self.tunnelInterface == nil,
                          (try? PingCards.current()) == cards else {
                        self.message = String(localized: "La connexion a changé pendant la mesure : recommencez.")
                        return
                    }
                    guard result.values.contains(where: { $0 != .unreachable }) else {
                        self.message = String(localized: "Aucun serveur n'a pu être mesuré : vérifiez la connexion Internet.")
                        return
                    }
                    // Un serveur a pu être retiré entre-temps
                    let kept = Set(self.library.servers.map(\.id))
                    var latencies: [UUID: Latency] = [:]
                    for id in servers where kept.contains(id) {
                        latencies[id] = hosts[id].flatMap { result[$0] } ?? .unreachable
                    }
                    self.latencies = latencies
                    self.latencyDate = latencies.isEmpty ? nil : Date()
                }
            }
        }
    }

    private func cancelMeasurement() {
        measurement?.cancel()
        measurement = nil
        assign(\.measuring, false)
    }

    // MARK: Actions administrateur

    func apply() {
        let selected = library.selected
        guard canStart, selected.count <= 99 else {
            message = canStart ? String(localized: "99 serveurs au maximum dans la rotation.") : startHint + "."
            return
        }
        let stage = folder.appendingPathComponent("stage")
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: stage)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            var names = ""
            var ids = ""
            for (index, server) in selected.enumerated() {
                let id = String(format: "vpn%02d", index + 1)
                try fm.copyItem(at: folder.appendingPathComponent(server.file),
                                to: stage.appendingPathComponent("\(id).conf"))
                names += "\(id)\t\(server.name)\n"
                ids += "\(id)\t\(server.id.uuidString)\n"
            }
            try names.write(to: stage.appendingPathComponent("names.tsv"), atomically: true, encoding: .utf8)
            try ids.write(to: stage.appendingPathComponent("ids.tsv"), atomically: true, encoding: .utf8)
        } catch {
            message = String(localized: "Préparation impossible : \(error.localizedDescription)")
            return
        }
        let snapshot = library
        let order = snapshot.single ? "fixed" : snapshot.random ? "random" : "sequential"
        run(["apply", stage.path, String(Pace.seconds(dayMinutes: snapshot.minutes)), order,
             snapshot.killSwitch ? "on" : "off"]) {
            self.applied = snapshot
            self.write(snapshot, to: "applied.json")
        } always: {
            try? fm.removeItem(at: stage)
        }
    }

    /// Passe d'un mode à l'autre, sans l'appliquer
    func setSingle(_ single: Bool) {
        var new = library
        new.single = single
        if single, new.selected.isEmpty {
            let servers = new.servers
            new.singleServer = (servers.first { $0.id == connectedServer } ?? servers.first(where: \.enabled)
                ?? servers.first)?.id
        }
        library = new
    }

    /// Se connecte à ce serveur et y reste. Seul lui est installé : en changer
    /// demande d'appliquer à nouveau, pas seulement `now`.
    func connectOnly(_ server: Server) {
        var new = library
        new.single = true
        new.singleServer = server.id
        library = new
        keepUntil = nil
        apply()
    }

    /// Serveur suivant ou choisi ; en serveur unique, reconnecte le même. Met aussi fin à une pause.
    func changeNow(_ id: String? = nil) {
        // Changer de serveur met fin à « Garder ce serveur »
        keepUntil = nil
        // Après une mise à jour, les réglages doivent d'abord être réappliqués
        if scriptsOutdated { apply() } else { run(["now"] + (id.map { [$0] } ?? [])) }
    }
    /// Raccourci clavier global : comme « Changer de serveur maintenant », bip si impossible
    func hotkeyPressed() {
        let ok = installed && !busy
        if env["VPNROTATE_TEST_ROOT"] != nil {
            FileHandle.standardError.write(Data("HOTKEY \(ok ? "changement" : "refusé")\n".utf8))
            return
        }
        if ok { changeNow() } else { NSSound.beep() }
    }
    /// Coupe le VPN et le blocage, puis le VPN reprend tout seul. Remplace une pause en cours.
    func pause(minutes: Int) { run(["pause", "\(minutes)"]) }
    func stop() {
        keepUntil = nil
        run(["stop"])
    }

    func uninstall() {
        run(["uninstall"], always: {
            self.applied = nil
            try? FileManager.default.removeItem(at: self.folder.appendingPathComponent("applied.json"))
        })
    }

    private static let scripts = ["control.sh", "rotate.sh", "net.sh", "stats.sh"]
    private static let tools = ["bash", "wg", "wg-quick", "wireguard-go"]

    /// Vrai si le fichier installé est identique à celui de l'application
    private func upToDate(_ installedName: String, _ bundledName: String) -> Bool {
        guard let resources = Bundle.main.resourcePath else { return false }
        return FileManager.default.contentsEqual(atPath: helperPath + "/" + installedName,
                                                 andPath: resources + "/" + bundledName)
    }

    /// Première utilisation sur ce compte, ou application mise à jour
    private var needsInstall: Bool {
        !FileManager.default.fileExists(atPath: root + "/etc/sudoers.d/vpnrotate-\(getuid())")
            || !Self.scripts.allSatisfy { upToDate($0, $0) }
            || !Self.tools.allSatisfy { upToDate("bin/" + $0, "wireguard/bin/" + $0) }
    }

    /// Lance une commande ; renvoie son message d'erreur, ou nil si elle a réussi
    func execute(_ path: String, _ arguments: [String]) async -> String? {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return error.localizedDescription
        }
        // Lecture jusqu'à la fin, hors du fil principal
        let data = await Task.detached { errors.fileHandleForReading.readDataToEndOfFile() }.value
        process.waitUntilExit()
        if process.terminationStatus == 0 { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("-128") ? String(localized: "Action annulée.") : String(text.suffix(300))
    }

    /// Seule étape qui demande le mot de passe administrateur
    private func install() async -> String? {
        guard let script = Bundle.main.path(forResource: "install", ofType: "sh") else {
            return String(localized: "Programme d'installation introuvable.")
        }
        // Les arguments sont échappés par AppleScript ("quoted form")
        return await execute("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "set cmd to \"/bin/bash -p\"",
            "-e", "repeat with a in argv",
            "-e", "set cmd to cmd & \" \" & quoted form of (a as text)",
            "-e", "end repeat",
            "-e", "do shell script cmd with prompt \"" + String(localized: "Installation de VPN Rotate. Le mot de passe ne sera plus demandé pour ses actions.") + "\" with administrator privileges",
            "-e", "end run",
            script, String(getuid())
        ])
    }

    /// Suit l'état 5 fois par seconde au lieu d'attendre un temps fixe :
    /// « Connecté » s'affiche dès que le serveur répond
    private func waitForResult(of command: String, since started: Date) async {
        // Pause, arrêt, désinstallation : control.sh a fini quand il rend la main
        guard command == "apply" || command == "now" else { return refresh() }
        // Vérification des prochains serveurs (jusqu'à 10 s, tunnel actuel encore
        // actif), puis jusqu'à 15 s pour que le nouveau réponde ; au-delà, le
        // suivi régulier de l'app prend le relais
        let deadline = Date().addingTimeInterval(30)
        while true {
            refresh()
            if let lastChange, currentID != nil, lastChange >= started { return }
            if let waiting, waiting.since >= started { return }
            if Date() >= deadline { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func run(_ arguments: [String], success: @escaping () -> Void = {},
                     always: @escaping () -> Void = {}) {
        // Le tunnel va peut-être changer : une mesure en cours serait faussée
        cancelMeasurement()
        busy = true
        message = nil
        // À la seconde près, comme l'heure écrite par rotate.sh
        let started = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        Task {
            var failure: String?
            if needsInstall { failure = await install() }
            if failure == nil {
                // -n : échoue au lieu d'attendre un mot de passe
                failure = await execute("/usr/bin/sudo", ["-n", helperPath + "/control.sh"] + arguments)
            }
            if let failure {
                message = failure
            } else {
                success()
                await waitForResult(of: arguments.first ?? "", since: started)
                await fetchIP()
            }
            always()
            refresh()
            busy = false
        }
    }

    // MARK: État en direct

    /// Publie une valeur seulement si elle change : sinon toute l'interface se redessinerait
    func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<Model, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Vrai au premier appel, puis quand le fichier a changé
    private func changed(_ path: String) -> Bool {
        let stamp = FileStamp(path)
        guard stamps[path] != stamp else { return false }
        stamps[path] = stamp
        return true
    }

    private func contents(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    func refresh() {
        let fm = FileManager.default
        let share = sharePath
        assign(\.installed, fm.fileExists(atPath: plistPath))
        assign(\.hasWireGuard, Bundle.main.resourcePath
            .map { fm.isExecutableFile(atPath: $0 + "/wireguard/bin/wg-quick") } == true)

        let intervalPath = share + "/interval"
        if changed(intervalPath) {
            assign(\.interval, TimeInterval(contents(intervalPath)
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1800)
        }

        let namesPath = share + "/names.tsv"
        if changed(namesPath) {
            var names: [String: String] = [:]
            for line in contents(namesPath).split(separator: "\n") {
                let parts = line.split(separator: "\t")
                if parts.count == 2 { names[String(parts[0])] = String(parts[1]) }
            }
            assign(\.activeNames, names)
        }

        let benchedPath = share + "/benched"
        if changed(benchedPath) {
            var until: [String: Date] = [:]
            for line in contents(benchedPath).split(separator: "\n") {
                let parts = line.split(separator: " ")
                if parts.count == 2, let epoch = TimeInterval(parts[1]) {
                    until[String(parts[0])] = Date(timeIntervalSince1970: epoch)
                }
            }
            assign(\.benched, until)
        }

        func fields(_ file: String) -> [String] {
            contents(share + "/" + file).trimmingCharacters(in: .newlines)
                .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
        let status = fields("status")
        var id: String?, iface: String?, date: Date?
        if status.count == 3, let epoch = TimeInterval(status[2]) {
            id = status[0]
            iface = status[1].isEmpty ? nil : status[1]
            date = Date(timeIntervalSince1970: epoch)
            // Après un redémarrage, le fichier d'état peut rester alors que le tunnel n'existe plus
            if let name = iface, if_nametoindex(name) == 0 { id = nil; iface = nil; date = nil }
        }
        assign(\.currentID, id)
        assign(\.interface, iface)
        assign(\.lastChange, date)

        var tunnel: WaitingTunnel?
        let held = id == nil ? fields("waiting") : []
        if held.count == 3, let epoch = TimeInterval(held[2]), if_nametoindex(held[1]) != 0 {
            tunnel = WaitingTunnel(id: held[0], interface: held[1], since: Date(timeIntervalSince1970: epoch))
        }
        assign(\.waiting, tunnel)
        let pausePath = share + "/paused"
        assign(\.paused, fm.fileExists(atPath: pausePath) ? Pause(file: contents(pausePath)) : nil)
        // Le passage du Wi-Fi au câble est noté dans le journal, dont l'écriture amène ici
        assign(\.uplink, tunnelInterface == nil ? nil : uplinkReader.read())

        // Les scripts installés ne sont comparés à nouveau que si l'un d'eux a changé
        if Self.scripts.map({ changed(helperPath + "/" + $0) }).contains(true) {
            scriptsMatch = Self.scripts.allSatisfy { upToDate($0, $0) }
            statsMatch = upToDate("stats.sh", "stats.sh")
        }
        // Vrai seulement si la version installée du relevé est celle de l'application
        assign(\.statsEnabled, fm.fileExists(atPath: statsPlistPath) && statsMatch)
        assign(\.scriptsOutdated, installed && !scriptsMatch)

        loadHistory(share + "/history.tsv")

        let sincePath = share + "/stats-since"
        if changed(sincePath) {
            assign(\.statsSince, TimeInterval(contents(sincePath).trimmingCharacters(in: .whitespacesAndNewlines))
                .map(Date.init(timeIntervalSince1970:)))
        }

        let statsPath = share + "/stats.tsv"
        if changed(statsPath) {
            assign(\.stats, contents(statsPath).split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 5, let seconds = Double(parts[2]),
                      let received = Int64(parts[3]), let sent = Int64(parts[4]) else { return nil }
                return ServerStat(id: parts[0], name: parts[1], seconds: seconds, received: received, sent: sent)
            })
        }

        if changed(logPath) {
            let journal = contents(logPath)
            assign(\.log, Array(journal.split(separator: "\n").suffix(500).map(String.init)))
            assign(\.events, Journal.events(in: journal))
            // Tout le journal : les messages de WireGuard repoussent vite les connexions au-delà de 500 lignes
            assign(\.circuit, visits(inLog: journal))
            updateSwitches(log: journal)
            scanLog(journal)
        }
        watchTunnel()
    }

    // MARK: Notifications

    /// Lit les lignes ajoutées au journal depuis la dernière fois. Au premier
    /// passage et après un raccourcissement du journal, rien n'est notifié.
    private func scanLog(_ journal: String) {
        let size = journal.utf8.count
        defer { logOffset = size }
        guard let start = logOffset, size > start else { return }
        let fresh = String(decoding: journal.utf8.dropFirst(start), as: UTF8.self)
        for raw in fresh.split(separator: "\n") {
            // Retire la date "AAAA-MM-JJ HH:MM:SS "
            let chars = Array(raw.prefix(20))
            let dated = chars.count == 20 && chars[4] == "-" && chars[10] == " " && chars[13] == ":"
            notify(forLogLine: dated ? String(raw.dropFirst(20)) : String(raw))
        }
    }

    private func notify(forLogLine line: String) {
        let alerts = notifier.alerts
        if line.hasPrefix("connecté : ") {
            let name = String(line.dropFirst("connecté : ".count))
            noteConnected(name)
            recordConnected(name)
            let announced = recoveredAt.map { Date().timeIntervalSince($0) < 120 } ?? false
            recoveredAt = nil
            if failed || unanswered || downNotified {
                if alerts { notifier.post(String(localized: "VPN rétabli"), String(localized: "Connecté à \(name)."), id: "state") }
            } else if announced {
                // « VPN rétabli » vient de partir pour cette connexion : ne pas le remplacer
            } else if notifier.changes, !NSApp.isActive {
                // Serveur unique : c'est souvent le même après une reconnexion
                notifier.post(interval > 0 ? String(localized: "Nouveau serveur") : String(localized: "VPN connecté"), name, id: "state")
            }
            failed = false
            unanswered = false
            downNotified = false
            downSince = nil
        } else if line.hasPrefix("serveur injoignable : ") {
            let name = String(line.dropFirst("serveur injoignable : ".count))
            noteUnreachable(name)
            // Serveur unique : l'échec qui suit suffit
            if alerts, interval > 0 {
                notifier.post(String(localized: "Serveur injoignable"), String(localized: "\(name) ne répond pas : passage au serveur suivant."),
                              id: "unreachable-\(name)")
            }
        } else if line.hasPrefix("ÉCHEC : aucun serveur joignable") {
            forgetUnconfirmedFailures()
            let single = interval == 0
            // Serveur unique : un nouvel essai chaque minute, une seule alerte
            let repeated = single && failed
            failed = true
            if alerts, !repeated {
                notifier.post(single ? String(localized: "Serveur injoignable") : String(localized: "Aucun serveur joignable"),
                              (line.contains("trafic bloqué")
                                  ? String(localized: "Internet est bloqué pour protéger votre adresse. Vérifiez votre connexion ou arrêtez le VPN.")
                                  : String(localized: "Le VPN est coupé : votre vraie adresse est visible."))
                                  + (single ? " " + String(localized: "Nouvel essai chaque minute.") : ""),
                              id: "state", sound: true)
            }
        } else if let seconds = switchSeconds(line[...]) {
            recordSwitchTime(seconds)
        } else if line.hasPrefix("connexion instable : ") {
            if let name = droppedServer(inLogLine: line) {
                recordDrop(name)
                if alerts {
                    notifier.post(String(localized: "Connexion instable"),
                                  String(localized: "\(name) coupe par moments. Passage au serveur suivant."), id: "slow")
                }
            }
        } else if line.hasPrefix("sans réponse : ") {
            // Chaque serveur muet prend une vingtaine de secondes : la recherche n'est pas une coupure
            downSince = nil
            // Le serveur utilisé a coupé (relevé de chaque minute), pas un essai pendant un changement
            if let name = droppedServer(inLogLine: line) { recordDrop(name) }
        } else if line.hasPrefix("ÉCHEC : aucune réponse") {
            forgetUnconfirmedFailures()
            // failed reste faux : si ce tunnel disparaît à son tour, il faut le signaler
            failed = false
            unanswered = true
            if alerts {
                notifier.post(String(localized: "Aucun serveur ne répond"),
                              String(localized: "Le tunnel reste en place et le VPN reprendra dès que possible. Vérifiez votre connexion Internet."),
                              id: "state", sound: true)
            }
        } else if line.hasPrefix("ÉCHEC : ") {
            let detail = String(line.dropFirst("ÉCHEC : ".count))
            if alerts {
                notifier.post(String(localized: "Problème détecté"), detail.prefix(1).uppercased() + detail.dropFirst(),
                              id: "failure-\(detail)", sound: true)
            }
        } else if line == "VPN arrêté" {
            failed = false
            unanswered = false
        } else if line.hasPrefix("VPN en pause") {
            // Coupure voulue : la reprise ne doit pas être annoncée comme un rétablissement
            failed = false
            unanswered = false
            downNotified = false
            downSince = nil
            recoveredAt = nil
        } else if line == "fin de la pause, reprise du VPN" {
            // La connexion a droit au délai habituel
            downSince = nil
        }
    }

    /// Tunnel tombé sans message dans le journal : signalé après une minute,
    /// plus long qu'un changement de serveur normal
    private func watchTunnel() {
        guard installed, !busy, !failed else { downSince = nil; return }
        if currentID != nil {
            if downNotified {
                recoveredAt = Date()
                if notifier.alerts {
                    notifier.post(String(localized: "VPN rétabli"), String(localized: "Connecté à \(currentName ?? String(localized: "un serveur"))."), id: "state")
                }
            }
            downSince = nil
            downNotified = false
            return
        }
        // Tunnel en attente : toujours en place, rien à signaler de plus
        guard waiting == nil else { downSince = nil; return }
        let now = Date()
        // La fin de la pause est vérifiée chaque minute : la reprise peut prendre un peu de retard
        if let paused, now < paused.end.addingTimeInterval(90) { downSince = nil; return }
        guard let since = downSince else { downSince = now; return }
        guard !downNotified, now.timeIntervalSince(since) > 60 else { return }
        downNotified = true
        guard notifier.alerts else { return }
        if paused != nil {
            // Le blocage hors VPN n'est remis qu'au début de la reprise
            notifier.post(String(localized: "VPN toujours en pause"),
                          String(localized: "Le VPN n'a pas encore repris : votre vraie adresse est visible."),
                          id: "state", sound: true)
            return
        }
        notifier.post(String(localized: "VPN coupé"),
                      applied?.killSwitch ?? true
                          ? String(localized: "Le tunnel est tombé. Internet reste bloqué jusqu'à la reconnexion.")
                          : String(localized: "Le tunnel est tombé : votre vraie adresse est visible jusqu'à la reconnexion."),
                      id: "state", sound: true)
    }

    private func loadHistory(_ path: String) {
        guard changed(path) else { return }
        history = contents(path).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 5, let hour = TimeInterval(parts[0]), let seconds = Double(parts[2]),
                  let received = Int64(parts[3]), let sent = Int64(parts[4]) else { return nil }
            return HistoryEntry(hour: Date(timeIntervalSince1970: hour), server: String(parts[1]),
                                seconds: seconds, received: received, sent: sent)
        }
        updateCountryWeek()
    }

    /// Temps par pays sur 7 jours glissants, d'après l'historique heure par heure
    func updateCountryWeek(now: Date = Date()) {
        let since = now.addingTimeInterval(-7 * 86400)
        var names = Dictionary(stats.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for server in library.servers { names[server.id.uuidString] = server.name }
        var totals: [String: Double] = [:]
        for entry in history where !entry.isDaily && entry.hour >= since && entry.server != offlineID {
            guard let name = names[entry.server], let code = countryCode(in: name) else { continue }
            totals[code, default: 0] += entry.seconds
        }
        if totals != countryWeek { countryWeek = totals }
    }

    /// Une seconde fenêtre affichée (graphique), 30 s sinon : les compteurs 64 bits
    /// ne repartent pas de zéro entre deux relevés, rien n'est perdu.
    /// 60 s en mode économie d'énergie, ou sans VPN quand aucune règle Wi-Fi n'attend un changement de réseau.
    private var tickInterval: TimeInterval {
        if live.visible { return 1 }
        let relaxed = ProcessInfo.processInfo.isLowPowerModeEnabled || (tunnelInterface == nil && !WiFiRules.on)
        return relaxed ? 60 : 30
    }

    /// La mesure ne dépend pas de la fenêtre : elle continue, plus espacée, quand elle est fermée
    private func startTicking() {
        timer?.invalidate()
        let interval = tickInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Laisse macOS regrouper les réveils du processeur
        timer.tolerance = interval < 2 ? 0.2 : interval / 6
        // .common : continue aussi pendant l'ouverture d'un menu ou un défilement
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Une fenêtre principale à l'écran, pas seulement l'icône de la barre des menus
    private func updateVisibility() {
        let visible = NSApp.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain && $0.occlusionState.contains(.visible)
        }
        guard visible != live.visible else { return }
        // Relevé immédiat avec l'ancien rythme, puis le nouveau
        tick()
        live.visible = visible
        startTicking()
    }

    private func tick() {
        tickCount += 1
        let now = Date()
        // Contrôle de secours : les fichiers sont surveillés, mais un dossier peut apparaître ou disparaître
        if now.timeIntervalSince(lastRefresh) >= 29 {
            reload()
            watchFiles()
            backUpDaily(now: now)
        }
        // Après un échec (réseau pas encore prêt par exemple), nouvel essai sans attendre 15 minutes
        if now.timeIntervalSince(lastIPFetch) >= (ipError ? 60 : 900) { Task { await fetchIP() } }
        automate(now: now)

        // Toujours les cartes réseau : macOS compte presque en double ce qui est reçu sur utun
        let bytes = byteCounters()
        var moved: (UInt64, UInt64) = (0, 0)
        var sample: Sample?
        if let previous, previous.interface == tunnelInterface {
            let seconds = now.timeIntervalSince(previous.time)
            moved = traffic(from: previous.bytes, to: bytes, seconds: seconds)
            if tunnelInterface == nil, !bytes.isEmpty { recordOffline(moved, seconds: seconds, at: now) }
            if tunnelInterface != nil { noteTraffic(moved.0, seconds: seconds, at: now) }
            // Le graphique n'affiche que des points pris à une seconde d'écart
            if live.visible, seconds > 0, seconds <= 2 {
                sample = Sample(id: tickCount, down: Double(moved.0) / seconds, up: Double(moved.1) / seconds)
            }
        }
        previous = (now, tunnelInterface, bytes)
        // Seuls les points des 60 secondes affichées sont gardés, même s'il en manque
        live.record(sample, oldest: tickCount - 60, connection: trackConnection(moved))
        if now.timeIntervalSince(lastSave) >= 29 {
            lastSave = now
            saveOffline()
        }
        // Rythme à adapter (VPN démarré ou arrêté, économie d'énergie)
        if let timer, timer.timeInterval != tickInterval { startTicking() }
    }

    /// Relit l'état ; un changement de serveur demande la nouvelle adresse
    private func reload() {
        let before = session
        refresh()
        lastRefresh = Date()
        if before != session { Task { await fetchIP() } }
    }

    /// Surveille le dossier partagé (fichiers remplacés ou recréés), le journal et les
    /// programmes installés. Appelé à nouveau par le contrôle de secours : un dossier
    /// créé à l'installation ou un journal recréé est alors pris en compte.
    private func watchFiles() {
        let paths = [sharePath, logPath, helperPath]
        for (path, source) in watchers where !paths.contains(path) {
            source.cancel()
            watchers[path] = nil
        }
        for path in paths where watchers[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self, weak source] in
                MainActor.assumeIsolated {
                    guard let self, let source else { return }
                    // Fichier ou dossier supprimé ou déplacé : à surveiller de nouveau
                    if !source.data.isDisjoint(with: [.delete, .rename]) {
                        source.cancel()
                        if self.watchers[path] === source { self.watchers[path] = nil }
                    }
                    self.scheduleReload()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers[path] = source
        }
    }

    /// Regroupe les événements d'une même écriture (un script modifie plusieurs fichiers)
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reload()
                self.watchFiles()
            }
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: Hors VPN

    /// Ajoute à l'heure en cours ce qui est passé par les interfaces réseau depuis le dernier relevé
    private func recordOffline(_ moved: (UInt64, UInt64), seconds: TimeInterval, at now: Date) {
        guard seconds > 0 else { return }
        // La veille est retirée au réveil ; un écart anormal restant (processus suspendu) n'est pas compté
        let time = seconds <= 600 ? seconds : tickInterval
        let epoch = now.timeIntervalSince1970
        let hour = Date(timeIntervalSince1970: epoch - epoch.truncatingRemainder(dividingBy: 3600))
        Self.merge(HistoryEntry(hour: hour, server: offlineID, seconds: time,
                                received: Int64(clamping: moved.0), sent: Int64(clamping: moved.1)),
                   into: &pendingOffline)
    }

    private static func merge(_ new: HistoryEntry, into list: inout [HistoryEntry]) {
        if let index = list.lastIndex(where: { $0.hour == new.hour }) {
            let entry = list[index]
            list[index] = HistoryEntry(hour: new.hour, server: offlineID, seconds: entry.seconds + new.seconds,
                                       received: entry.received + new.received, sent: entry.sent + new.sent)
        } else {
            list.append(new)
        }
    }

    /// Ajoute les relevés en attente aux statistiques affichées
    func flushOffline() {
        guard !pendingOffline.isEmpty else { return }
        var merged = offline
        for entry in pendingOffline { Self.merge(entry, into: &merged) }
        pendingOffline = []
        offline = merged
        offlineChanged = true
    }

    ///   offline.tsv : heure (epoch), secondes, octets reçus, octets envoyés.
    ///   Les jours anciens n'ont qu'une ligne (voir HistoryEntry.isDaily)
    private func loadOffline() {
        guard FileManager.default.fileExists(atPath: offlineFile.path) else {
            offlineWritable = true
            return
        }
        guard let text = try? String(contentsOf: offlineFile, encoding: .utf8) else { return }
        offlineWritable = true
        offline = text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 4, let hour = TimeInterval(parts[0]), let seconds = Double(parts[1]),
                  let received = Int64(parts[2]), let sent = Int64(parts[3]) else { return nil }
            return HistoryEntry(hour: Date(timeIntervalSince1970: hour), server: offlineID,
                                seconds: seconds, received: received, sent: sent)
        }
    }

    private func saveOffline() {
        flushOffline()
        guard offlineWritable, offlineChanged else { return }
        if let shorter = History.compacted(offline) { offline = shorter }
        let text = offline.map {
            "\(Int($0.hour.timeIntervalSince1970))\t\($0.seconds)\t\($0.received)\t\($0.sent)\n"
        }.joined()
        if (try? Data(text.utf8).write(to: offlineFile, options: .atomic)) != nil { offlineChanged = false }
    }

    /// Le relevé de la minute donne le chiffre exact ; la carte réseau complète entre deux
    private func trackConnection(_ moved: (UInt64, UInt64)) -> Connection? {
        guard interface != nil, let start = lastChange else { return nil }
        let saved = savedCounters(start: start)
        let known = live.connection?.start == start ? live.connection : nil
        var current = known ?? Connection(start: start, recorded: saved)
        // La première seconde d'une connexion peut dater d'avant elle
        current.update(recorded: saved, traffic: known == nil ? (0, 0) : moved)
        return current
    }

    /// Octets de la connexion en cours au dernier relevé des statistiques
    private func savedCounters(start: Date) -> (UInt64, UInt64) {
        let path = sharePath + "/stats.state"
        if changed(path) { savedState = contents(path).split(whereSeparator: \.isWhitespace).map(String.init) }
        let parts = savedState
        guard let currentID, parts.count == 4, parts[0] == "\(currentID)-\(Int(start.timeIntervalSince1970))",
              let received = UInt64(parts[2]), let sent = UInt64(parts[3]) else { return (0, 0) }
        return (received, sent)
    }

    /// Après un changement de serveur, prévient si l'adresse publique est restée la même :
    /// certains serveurs partagent une adresse, et la rotation ne sert alors à rien
    private func compareAddress(_ address: String, server: String?, session change: Date?) {
        guard let server, let change else { assign(\.sameIP, false); return }
        guard lastVPNAddress?.session != change else { return }
        var same = false
        if let last = lastVPNAddress, last.server != server, last.ip == address, interval > 0 {
            same = true
            if notifier.alerts {
                let name = activeNames[server] ?? server, before = activeNames[last.server] ?? last.server
                notifier.post(String(localized: "Adresse IP inchangée"),
                              String(localized: "\(name) sort avec la même adresse que \(before) (\(address))."), id: "same-ip")
            }
        }
        assign(\.sameIP, same)
        lastVPNAddress = (change, server, address)
    }

    func fetchIP() async {
        let server = currentID, change = session, wasInstalled = installed
        // Même serveur qu'une requête en cours : sa réponse suffira
        let key = "\(server ?? "")|\(change?.timeIntervalSince1970 ?? 0)"
        guard fetchingIP != key else { return }
        fetchingIP = key
        defer { if fetchingIP == key { fetchingIP = nil } }
        lastIPFetch = Date()
        // Session neuve : pas de connexion réutilisée d'avant le changement
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (info, service) = try await IPService.fetch(with: session)
            // Réponse obtenue pendant un changement : on ne sait pas par où elle est passée
            guard server == currentID, change == self.session else { return }
            assign(\.ip, info)
            assign(\.ipChange, change)
            assign(\.ipError, false)
            compareAddress(info.ip, server: server, session: change)
            if let server { recordIP(info, server: activeNames[server] ?? server) }
            if server != nil { autoCheckLeaks(session: change) }
            if let server, let name = activeNames[server], let location = info.loc, serverLocations[name] != location,
               // Les deux services ne placent pas un serveur au même point : le premier garde la main
               service == .main || serverLocations[name] == nil {
                serverLocations[name] = location
                UserDefaults.standard.set(serverLocations, forKey: "serverLocations")
            }
            if !wasInstalled, !installed, !busy, server == nil, let location = info.loc {
                homeLocation = location
                UserDefaults.standard.set(location, forKey: "homeLocation")
            }
            // Adresse sans VPN, pour la vérification des fuites
            if !wasInstalled, !installed, !busy, server == nil, tunnelInterface == nil {
                UserDefaults.standard.set(info.ip, forKey: "homeIP")
                if let org = info.org { UserDefaults.standard.set(org, forKey: DNSTest.homeOrgKey) }
            }
        } catch {
            guard server == currentID, change == self.session else { return }
            assign(\.ip, nil)
            assign(\.ipError, true)
        }
    }
}
