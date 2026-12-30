// Dessine les écrans de l'application avec des données inventées, puis les contrôle.
// Rien n'apparaît sur le Mac : pas de fenêtre visible, pas de réseau, pas de VPN.
import SwiftUI
import Vision

/// Un écran à dessiner. `tall` : page entière, sans défilement.
struct Screen {
    var name: String
    var size = CGSize(width: 1080, height: 740)
    var dark = false
    /// Textes à retrouver sur l'image, en entier (en français : la traduction est cherchée toute seule)
    var texts: [String] = []
    var prepare: @MainActor (Model) -> Void = { _ in }
    var view: @MainActor (Model) -> AnyView
}

/// Lit le texte d'une image, sur le Mac, sans rien envoyer
enum Reading {
    /// Les textes de l'application qui contiennent « … » exprès : leur dernier mot avant « … »
    static let wanted: Set<String> = {
        guard let path = Bundle.main.path(forResource: "textes", ofType: "txt"),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Set(words(before: text))
    }()

    static func plain(_ text: String) -> String {
        String(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }.map { twins[$0] ?? $0 })
    }

    /// La lecture rend parfois des lettres russes identiques aux nôtres à l'œil (« Kееp »)
    static let twins = Dictionary(uniqueKeysWithValues: zip("асеікорхуѕј", "aceikopxysj"))

    /// Le mot collé à chaque « … »
    static func words(before text: String) -> [String] {
        let parts = text.replacingOccurrences(of: "...", with: "…").components(separatedBy: "…")
        return parts.dropLast().map { plain($0.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "") }
    }

    static func isCut(_ line: String) -> Bool { words(before: line).contains { !wanted.contains($0) } }

    /// Les pages longues sont lues par morceaux qui se recouvrent : en une fois, les petits textes sont perdus
    static func lines(_ image: NSBitmapImageRep, zoom: Int = 2) -> [String] {
        guard let whole = image.cgImage else { return [] }
        let scale = Double(whole.width) / Double(image.size.width), step = Int(600 * scale), height = Int(700 * scale)
        let tops = Array(stride(from: 0, to: max(1, whole.height - height + step), by: step))
        let lock = NSLock()
        var lines = [[String]](repeating: [], count: tops.count)
        DispatchQueue.concurrentPerform(iterations: tops.count) { index in
            guard let part = whole.cropping(to: CGRect(x: 0, y: tops[index], width: whole.width, height: min(height, whole.height - tops[index]))),
                  let large = enlarged(part, zoom) else { return }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Sans correction : elle devinerait la fin des mots coupés
            request.usesLanguageCorrection = false
            request.recognitionLanguages = Bundle.main.preferredLocalizations.first == "en" ? ["en-US"] : ["fr-FR"]
            try? VNImageRequestHandler(cgImage: large).perform([request])
            let found = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            lock.withLock { lines[index] = found }
        }
        return lines.flatMap { $0 }
    }

    /// Plus grand : les petits textes se lisent mieux
    static func enlarged(_ image: CGImage, _ zoom: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width * zoom, height: image.height * zoom, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width * zoom, height: image.height * zoom))
        return context.makeImage()
    }
}

@main @MainActor
enum Screens {
    static var failures = 0
    static let now = Date()
    static let minimum = CGSize(width: 900, height: 640)
    static let large = CGSize(width: 1280, height: 820)

    static func check(_ name: String, _ result: Bool, _ detail: String = "") {
        print(result ? "  ok   \(name)" : "  ÉCHEC \(name) \(detail)")
        if !result { failures += 1 }
    }

    static func main() {
        guard CommandLine.arguments.count > 1, let bundle = Bundle.main.bundleIdentifier,
              bundle.hasPrefix("local.vpnrotate.screens") else { print("Lancer tests/screens.sh"); exit(2) }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let defaults = UserDefaults.standard
        defaults.removePersistentDomain(forName: bundle)
        // Ni réseau, ni demande d'autorisation, ni guide de bienvenue
        for key in [Notifier.alertsKey, Notifier.changesKey, Notifier.upcomingKey, OffReminder.key, Updater.autoKey] {
            defaults.set(false, forKey: key)
        }
        defaults.set(true, forKey: Welcome.doneKey)
        // Toujours les barres de défilement larges : c'est là que la place manque le plus
        defaults.set("Always", forKey: "AppleShowScrollBars")
        NSApplication.shared.setActivationPolicy(.accessory)

        let model = Model()
        quiet(model)
        fill(model)
        let updater = Updater()
        let screens = mine()
        for screen in screens {
            fill(model)
            screen.prepare(model)
            quiet(model)
            let root = screen.view(model).environmentObject(model).environmentObject(updater)
                .transaction { $0.disablesAnimations = true }
            draw(AnyView(root), screen, in: folder)
        }
        defaults.removePersistentDomain(forName: bundle)
        print(failures == 0 ? "\(screens.count) écrans contrôlés" : "\(failures) écran(s) à revoir")
        exit(failures == 0 ? 0 : 1)
    }

    /// Les écrans demandés (débuts de noms), moins ceux que dessine l'autre moitié
    static func mine() -> [Screen] {
        let arguments = CommandLine.arguments
        let part = arguments.count > 2 ? arguments[2].split(separator: "/").compactMap { Int($0) } : []
        let names = arguments.count > 3 ? arguments[3].split(separator: ",").map(String.init) : []
        let asked = names.isEmpty ? screens : screens.filter { screen in names.contains { screen.name.hasPrefix($0) } }
        guard part.count == 2 else { return asked }
        return asked.enumerated().filter { $0.offset % part[1] == part[0] - 1 }.map(\.element)
    }

    /// Le modèle ne relit rien et ne demande rien à Internet
    static func quiet(_ model: Model) {
        model.timer?.invalidate()
        model.lastRefresh = .distantFuture
        model.lastIPFetch = .distantFuture
        model.automationCheck = .distantFuture
    }

    static func draw(_ view: AnyView, _ screen: Screen, in folder: URL) {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: screen.size)
        // Bien loin des écrans : la fenêtre est dessinée par macOS sans jamais se voir
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30000, y: -30000), size: screen.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: screen.dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderFrontRegardless()
        // Le temps que SwiftUI place tout
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            host.layoutSubtreeIfNeeded()
        }
        guard let image = capture(window, host), let data = image.representation(using: .png, properties: [:]) else {
            return check(screen.name, false, "image impossible")
        }
        try? data.write(to: folder.appendingPathComponent(screen.name + ".png"))
        var problems = review(Reading.lines(image), screen)
        // Un mot mal lu ne compte pas : le défaut doit se voir aussi sur une image plus grande
        if !problems.isEmpty { problems = review(Reading.lines(image, zoom: 3), screen) }
        check(screen.name, problems.isEmpty, problems.joined(separator: " ; "))
        window.contentView = nil
        window.close()
    }

    static func review(_ read: [String], _ screen: Screen) -> [String] {
        let all = Reading.plain(read.joined(separator: " "))
        let missing = screen.texts.map { Bundle.main.localizedString(forKey: $0, value: nil, table: nil) }
            .filter { !all.contains(Reading.plain($0)) }
        let english = Bundle.main.preferredLocalizations.first == "en"
        let french = english ? read.filter { $0.range(of: #"\d ?(j ?\d|(Go|Mo)\b)"#, options: .regularExpression) != nil } : []
        var problems: [String] = []
        for (title, lines) in [("texte coupé", read.filter(Reading.isCut)), ("texte absent ou coupé", missing), ("resté en français", french)]
            where !lines.isEmpty { problems.append(title + " : " + lines.joined(separator: " | ")) }
        if read.count < 5 { problems.append("écran presque vide") }
        return problems
    }

    /// L'image de notre seule fenêtre, avec le verre et la transparence comme à l'écran.
    /// Sans l'accès « Enregistrement de l'écran », rien n'est demandé : l'image est faite sans le verre.
    static func capture(_ window: NSWindow, _ host: NSView) -> NSBitmapImageRep? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if CGPreflightScreenCaptureAccess(), let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") {
            let function = unsafeBitCast(symbol, to: Capture.self)
            // 8 : cette fenêtre seulement ; 1 | 16 : sans son ombre, un point par pixel
            if let image = function(.null, 8, UInt32(window.windowNumber), 1 | 16)?.takeRetainedValue() {
                return NSBitmapImageRep(cgImage: image)
            }
        }
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    // MARK: - Écrans

    /// La fenêtre entière, comme dans l'application
    static func home(_ page: Page = .home, filters: ServerFilters = ServerFilters(),
                     setting: SettingsItem? = nil, search: String = "") -> AnyView {
        let navigation = Navigation()
        navigation.setting = setting
        navigation.settingSearch = search
        navigation.filters = filters
        navigation.page = page
        return AnyView(AppContent(navigation: navigation, preview: MapPreview(), add: {}))
    }

    static let panel = CGSize(width: 340, height: 560)

    /// Le panneau de la barre des menus, en haut d'une image un peu plus haute que lui
    static func menu(_ model: Model) -> AnyView {
        AnyView(VStack(spacing: 0) {
            MenuBarPanel(model: model, updater: Updater(), navigation: Navigation())
            Spacer(minLength: 0)
        })
    }

    static func settings(_ tab: SettingsTab) -> (Model) -> Void {
        { _ in UserDefaults.standard.set(tab.rawValue, forKey: "settingsGroup") }
    }

    static var screens: [Screen] {
        let connected = ["VPN connecté", "Changer de serveur", "Pause", "Arrêter le VPN", "Tourner", "Serveurs", "Réglages"]
        let stopped = ["Connecter le VPN", "Tourner"]
        var list = [
            Screen(name: "carte", texts: connected) { _ in home() },
            Screen(name: "carte-petite", size: minimum, texts: connected) { _ in home() },
            Screen(name: "carte-sombre", dark: true, texts: connected) { _ in home() },
            Screen(name: "fuite", prepare: leak) { _ in home() },
            Screen(name: "localisation", prepare: searching) { _ in home() },
            Screen(name: "circuit", prepare: { _ in UserDefaults.standard.set(true, forKey: "showCircuit") }) { _ in home() },
            Screen(name: "arret", texts: stopped, prepare: stop) { _ in home() },
            Screen(name: "arret-petite", size: minimum, texts: stopped, prepare: stop) { _ in home() },
            Screen(name: "arret-sombre", dark: true, texts: stopped, prepare: stop) { _ in home() },
            Screen(name: "connexion", texts: ["Connexion…"], prepare: connecting) { _ in home() },
            Screen(name: "connexion-sombre", size: minimum, dark: true, texts: ["Connexion…"], prepare: connecting) { _ in home() },
            Screen(name: "attente", texts: ["Changer de serveur", "Arrêter le VPN"], prepare: waiting) { _ in home() },
            Screen(name: "attente-sombre", size: minimum, dark: true, texts: ["Arrêter le VPN"], prepare: waiting) { _ in home() },
            Screen(name: "pause", texts: ["Reprendre", "Arrêter le VPN"], prepare: pause) { _ in home() },
            Screen(name: "pause-sombre", size: minimum, dark: true, texts: ["Reprendre", "Arrêter le VPN"], prepare: pause) { _ in home() },
            Screen(name: "vide", size: minimum, prepare: empty) { _ in home() },
            Screen(name: "bandeaux", size: minimum, prepare: banners) { _ in home() },
            Screen(name: "menu", size: panel, texts: ["VPN connecté", "Changer de serveur", "Arrêter", "Favoris", "Tous les serveurs", "Ouvrir l'app"]) { menu($0) },
            Screen(name: "menu-sombre", size: panel, dark: true, texts: ["Tous les serveurs"]) { menu($0) },
            Screen(name: "menu-arret", size: panel, texts: ["Connecter le VPN", "Favoris"], prepare: stop) { menu($0) },
            Screen(name: "menu-connexion", size: panel, texts: ["Connexion…"], prepare: connecting) { menu($0) },
            Screen(name: "menu-pause", size: panel, dark: true, texts: ["Reprendre", "Arrêter"], prepare: pause) { menu($0) },
            Screen(name: "serveurs", size: large, texts: ["Se connecter", "Connecté"]) { _ in home(.servers) },
            Screen(name: "serveurs-sombre", size: large, dark: true, texts: ["Se connecter", "Connecté"]) { _ in home(.servers) },
            Screen(name: "serveurs-petite", size: minimum, texts: ["Se connecter", "Connecté"]) { _ in home(.servers) },
            Screen(name: "serveurs-arret", size: large, texts: ["Connecter"], prepare: stop) { _ in home(.servers) },
            Screen(name: "serveurs-filtres", size: large, texts: ["Tout effacer", "Garder comme liste…"]) { _ in home(.servers, filters: chosen) },
            Screen(name: "serveurs-filtres-petite", size: minimum, dark: true, texts: ["Tout effacer", "Garder comme liste…"]) { _ in home(.servers, filters: chosen) },
            Screen(name: "serveurs-rien", size: large, texts: ["Aucun serveur avec ces filtres"]) { _ in home(.servers, filters: ServerFilters(search: "zzz")) },
            Screen(name: "serveurs-alertes", size: minimum, prepare: troubles) { _ in home(.servers) },
            Screen(name: "serveurs-vide", size: minimum, prepare: empty) { _ in home(.servers) },
            Screen(name: "serveurs-attente", size: large, prepare: pending) { _ in home(.servers) },
            Screen(name: "listes", size: CGSize(width: 520, height: 520)) { _ in AnyView(ServerListsSheet()) },
            Screen(name: "bienvenue", size: CGSize(width: 620, height: 620), prepare: empty) { _ in AnyView(WelcomeView(close: {})) },
            Screen(name: "activite", size: large) { _ in home(.activity) },
            Screen(name: "activite-petite", size: minimum) { _ in home(.activity) },
            Screen(name: "activite-minutes", size: minimum, prepare: shortlyStopped) { _ in home(.activity) },
            Screen(name: "activite-etroite", size: CGSize(width: 900, height: 4100)) { _ in home(.activity) },
            Screen(name: "activite-longue", size: CGSize(width: 1280, height: 4000)) { _ in home(.activity) },
            Screen(name: "activite-sombre", size: CGSize(width: 1280, height: 4000), dark: true) { _ in home(.activity) },
        ]
        let essentials = ["L'essentiel", "Avancé", "Vérifié dans le pare-feu du Mac"]
        list += [
            Screen(name: "reglages", size: large, texts: essentials, prepare: settings(.rotation)) { _ in home(.settings) },
            Screen(name: "reglages-petite", size: minimum, texts: ["L'essentiel", "Avancé"], prepare: settings(.rotation)) { _ in home(.settings) },
            Screen(name: "reglages-sombre", size: large, dark: true, texts: essentials, prepare: settings(.app)) { _ in home(.settings) },
            Screen(name: "reglages-recherche", size: large, texts: ["Ordre des serveurs"], prepare: settings(.app)) { _ in home(.settings, search: "serveurs") },
            Screen(name: "reglages-introuvable", size: minimum, dark: true, prepare: settings(.app)) { _ in home(.settings, search: "zzz") },
            Screen(name: "reglages-arret", size: large, texts: ["Agira quand le VPN tournera"], prepare: { stop($0); settings(.security)($0) }) { _ in home(.settings) },
        ]
        // Chaque réglage ouvert en entier, à la plus petite largeur
        for item in SettingsItem.allCases {
            list.append(Screen(name: "option-\(item)", size: CGSize(width: 900, height: 900), texts: [item.rawValue],
                               prepare: settings(item.tab)) { _ in home(.settings, setting: item) })
        }
        return list
    }

    // MARK: - Données inventées

    static let names = ["CH-DE-9", "FR#12", "NL-FREE#4", "US-NY#231", "JP#7", "SE-AU#2", "BR#18", "IS#3"]
    static let servers: [Server] = names.enumerated().map { index, name in
        Server(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index + 1)")!, name: name,
               enabled: index != 6, favorite: index < 4, provider: index < 6 ? "Exemple VPN" : "",
               kinds: index == 0 || index == 5 ? [.secureCore] : index == 1 ? [.p2p] : index == 2 ? [.free] : [])
    }

    static let chosen = ServerFilters(favorites: true, maxTime: 100, chosen: [.country("FR"), .country("DE"), .country("NL")])

    /// Changement pas encore appliqué, et aucune mesure
    static func pending(_ model: Model) {
        model.peers = [:]
        model.failures = [:]
        model.benched = [:]
        model.library.servers[4].enabled = false
        model.latencies = [:]
        model.latencyDate = nil
    }

    /// Doublon, serveur en panne et serveur mis de côté
    static func troubles(_ model: Model) {
        model.peers = [servers[3].id: "a", servers[4].id: "a"]
        model.failures[servers[0].id] = ServerFailures(count: 6, since: now.addingTimeInterval(-86400 * 4), last: now)
        model.benched = ["vpn03": now.addingTimeInterval(3000)]
    }

    static func connecting(_ model: Model) {
        stop(model)
        model.busy = true
        model.action = "apply"
    }

    /// Une fuite trouvée à l'instant, et une adresse pas encore connue
    static func leak(_ model: Model) {
        model.leakReport = LeakReport(date: now.addingTimeInterval(-60), items: [
            LeakItem(title: String(localized: "Adresse publique"), detail: String(localized: "Adresse IP indisponible"), ok: nil),
            LeakItem(title: String(localized: "Serveurs DNS"), detail: "192.168.1.1", ok: false),
        ])
    }

    /// Une seule courte période sans VPN : les durées s'écrivent alors en minutes, plus longues à afficher
    static func shortlyStopped(_ model: Model) {
        model.offline = Array(model.offline.prefix(3))
    }

    static func searching(_ model: Model) {
        stop(model)
        model.ip = nil
        model.ipChange = nil
    }

    static func waiting(_ model: Model) {
        model.currentID = nil
        model.waiting = WaitingTunnel(id: "vpn02", interface: "utun7", since: now.addingTimeInterval(-40))
    }

    static func stop(_ model: Model) {
        model.installed = false
        model.currentID = nil
        model.interface = nil
        model.lastChange = nil
        model.applied = nil
        athome(model)
        model.live.record(nil, oldest: 0, connection: nil)
    }

    /// Sans VPN, l'adresse relevée est celle de la maison
    static func athome(_ model: Model) {
        model.ip = IPInfo(ip: "198.51.100.7", city: "Lyon", country: "FR", org: "AS64501 Exemple Télécom", loc: "45.76,4.84")
        model.ipChange = nil
    }

    static func pause(_ model: Model) {
        athome(model)
        model.currentID = nil
        model.interface = nil
        model.lastChange = nil
        let start = Int(now.timeIntervalSince1970) - 300
        model.paused = Pause(file: "\(start) \(start + 1200) 0")
    }

    static func empty(_ model: Model) {
        stop(model)
        model.library = Library()
        model.ip = nil
        model.circuit = []
    }

    static func banners(_ model: Model) {
        model.message = String(localized: "La liste de serveurs n'a pas pu être lue. Rien ne sera enregistré, pour ne pas l'écraser : quittez puis rouvrez l'application.")
        model.library.minutes = 60
    }

    static func fill(_ model: Model) {
        model.busy = false
        model.action = nil
        model.waiting = nil
        UserDefaults.standard.set(false, forKey: "showCircuit")
        let started = now.addingTimeInterval(-1100)
        var library = Library()
        library.servers = servers
        model.library = library
        model.applied = library.service
        model.installed = true
        model.blockState = BlockState(file: "ok \(Int(Date().timeIntervalSince1970))")
        model.hasWireGuard = true
        model.statsEnabled = true
        model.scriptsOutdated = false
        model.paused = nil
        model.message = nil
        model.uplink = .wifi
        model.interval = 1800
        model.activeNames = Dictionary(uniqueKeysWithValues: library.selected.enumerated().map {
            (String(format: "vpn%02d", $0.offset + 1), $0.element.name)
        })
        model.currentID = "vpn02"
        model.interface = "utun9"
        model.lastChange = started
        model.ip = IPInfo(ip: "203.0.113.24", city: "Paris", country: "FR", org: "AS64500 Exemple Hosting", loc: "48.85,2.35")
        model.ipError = false
        model.ipChange = started
        model.homeLocation = "45.76,4.84"
        for (server, ms) in zip(servers, [38, 12, 24, 96, 240, 51, 0, 60]) {
            model.latencies[server.id] = ms == 0 ? .silent : .time(Double(ms))
        }
        model.latencyDate = now.addingTimeInterval(-600)
        for (server, mbps) in zip(servers, [310.0, 742, 88, 205, 64, 280]) {
            model.speeds[server.id] = SpeedResult(mbps: mbps, date: now.addingTimeInterval(-7200), ms: 25, loss: mbps == 64 ? 0.06 : mbps == 88 ? 0.01 : 0)
            model.speedHistory[server.id] = (0..<8).map {
                SpeedPoint(date: now.addingTimeInterval(Double($0 - 8) * 86400), mbps: mbps * (0.8 + Double($0 % 3) * 0.1), ms: 20 + Double($0))
            }
            model.records[server.id] = ServerRecord(switchTimes: [3.2, 4.1, 2.8], drops: mbps < 100 ? [now.addingTimeInterval(-90000)] : [],
                                                   lastUsed: now.addingTimeInterval(-3600), uses: 14)
        }
        model.switches = (0..<24).map {
            SwitchPoint(date: now.addingTimeInterval(Double($0 - 24) * 1800), server: names[$0 % 6], seconds: 2.4 + Double($0 % 5) * 0.6)
        }
        model.circuit = [0, 3, 5, 1].enumerated().map { index, server in
            let start = started.addingTimeInterval(Double(index - 3) * 1800)
            return Visit(id: index + 1, name: names[server], start: start,
                         end: index == 3 ? nil : start.addingTimeInterval(1800), switchTime: 3.4)
        }
        model.serverLists = [ServerList(name: "Streaming", servers: [servers[1].id, servers[3].id]),
                             ServerList(name: "Pays voisins de la France, pour le travail", servers: servers.prefix(3).map(\.id))]
        model.profiles = [Profile(name: "Travail", library: library), Profile(name: "Un seul serveur, le plus rapide", library: library)]
        history(model)
        journal(model)
        model.ipLog = (0..<6).map {
            IPLogEntry(date: now.addingTimeInterval(Double(-$0) * 1800), ip: "198.51.100.\(20 + $0)",
                       city: ["Paris", "Zurich", "Amsterdam"][$0 % 3], country: ["FR", "CH", "NL"][$0 % 3], server: names[$0 % 3])
        }
        model.smartLog = [SmartEvent(date: now.addingTimeInterval(-5000), kind: .slow, text: "NL-FREE#4 : 12 Mbit/s"),
                          SmartEvent(date: now.addingTimeInterval(-9000), kind: .wake, text: "FR#12")]
        model.leakReport = LeakReport(date: now, items: [
            LeakItem(title: String(localized: "Tunnel VPN"), detail: "utun9", ok: true),
            LeakItem(title: String(localized: "Adresse publique"), detail: "203.0.113.24 · AS64500 Exemple Hosting", ok: true),
            LeakItem(title: String(localized: "Serveurs DNS"), detail: "192.0.2.53", ok: true),
            LeakItem(title: String(localized: "Blocage hors VPN"), detail: String(localized: "Vérifié dans le pare-feu du Mac : rien ne sort si le tunnel tombe."), ok: true),
        ])
        let second = 1_000_000.0 / 8
        for index in 0..<90 {
            let wave = 40 + 30 * sin(Double(index) / 7)
            model.live.record(Sample(id: index, down: wave * second, up: wave * second / 6), oldest: 30,
                              connection: Connection(start: started, recorded: (1_840_000_000, 212_000_000),
                                                     received: 1_840_000_000, sent: 212_000_000))
        }
    }

    static func history(_ model: Model) {
        let hour = Calendar.current.dateInterval(of: .hour, for: now)!.start
        var entries: [HistoryEntry] = [], totals: [String: ServerStat] = [:]
        for step in 0..<400 {
            let index = step % 6, server = servers[index]
            let entry = HistoryEntry(hour: hour.addingTimeInterval(Double(-step) * 3600), server: server.id.uuidString, seconds: 3000,
                                     received: Int64(180_000_000 * (1 + step % 7)), sent: Int64(21_000_000 * (1 + step % 4)))
            entries.append(entry)
            var stat = totals[entry.server] ?? ServerStat(id: entry.server, name: server.name)
            stat.seconds += entry.seconds
            stat.received += entry.received
            stat.sent += entry.sent
            totals[entry.server] = stat
        }
        model.history = entries.reversed()
        model.stats = totals.values.sorted { $0.bytes > $1.bytes }
        model.statsSince = hour.addingTimeInterval(-400 * 3600)
        model.offline = (0..<20).map {
            HistoryEntry(hour: hour.addingTimeInterval(Double(-$0 * 9) * 3600), server: offlineID, seconds: 500, received: 30_000_000, sent: 4_000_000)
        }
        model.updateCountryWeek()
    }

    static func journal(_ model: Model) {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines: [String] = []
        for step in 0..<20 {
            let time = now.addingTimeInterval(Double(step - 20) * 1800)
            lines.append("\(format.string(from: time)) connecté : \(names[step % 6])")
            lines.append("\(format.string(from: time.addingTimeInterval(1))) connexion en 3,\(step % 9) s")
            if step == 14 {
                lines.append("\(format.string(from: time.addingTimeInterval(400))) sans réponse : \(names[2]), Internet ne passe plus, reconnexion demandée")
            }
        }
        model.log = lines
        model.events = Journal.events(in: lines.joined(separator: "\n"))
    }
}
