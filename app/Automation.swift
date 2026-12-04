import AppKit
import CoreLocation
import CoreWLAN
import SystemConfiguration

// Automatisations : rotation selon l'heure, règles par réseau Wi-Fi,
// commandes AppleScript (pour l'app Raccourcis) et vérification des fuites.
// Tout passe par les actions déjà utilisées par l'app (apply, now, pause, stop) :
// les scripts installés avec les droits administrateur ne changent pas.

// MARK: Rotation selon l'heure

/// Plage horaire (par exemple la nuit) avec un autre rythme de rotation
enum NightSchedule {
    static let onKey = "nightOn", startKey = "nightStart", endKey = "nightEnd", minutesKey = "nightMinutes"
    /// 0 : aucun changement pendant la plage
    static let choices = [60, 120, 240, 0]

    static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }
    static var start: Int { UserDefaults.standard.object(forKey: startKey) as? Int ?? 23 }
    static var end: Int { UserDefaults.standard.object(forKey: endKey) as? Int ?? 7 }
    static var minutes: Int { UserDefaults.standard.object(forKey: minutesKey) as? Int ?? 0 }

    /// Vrai si l'heure tombe dans la plage ; la plage peut passer minuit
    static func contains(_ date: Date, start: Int = start, end: Int = end, calendar: Calendar = .current) -> Bool {
        guard start != end else { return false }
        let hour = calendar.component(.hour, from: date)
        return start < end ? (hour >= start && hour < end) : (hour >= start || hour < end)
    }

    /// Prochain début ou fin de plage après cette date
    static func nextBoundary(after date: Date, start: Int = start, end: Int = end,
                             calendar: Calendar = .current) -> Date? {
        guard start != end else { return nil }
        return [start, end].compactMap {
            calendar.nextDate(after: date, matching: DateComponents(hour: $0, minute: 0, second: 0),
                              matchingPolicy: .nextTime)
        }.min()
    }

    /// Secondes entre deux changements à cette heure-là, pour un intervalle de jour donné
    static func seconds(dayMinutes: Int, at date: Date = Date()) -> Int {
        guard on, contains(date) else { return dayMinutes * 60 }
        // « Aucun changement » : un intervalle plus long que la plage, elle se termine avant
        return minutes == 0 ? 86_400 : minutes * 60
    }
}

extension Model {
    /// Heure du prochain changement de serveur, en tenant compte des horaires
    var nextChange: Date? {
        guard interval > 0, let last = lastChange else { return nil }
        let regular = last.addingTimeInterval(interval)
        guard NightSchedule.on, let boundary = NightSchedule.nextBoundary(after: Date()) else { return regular }
        return min(regular, boundary)
    }

    /// Appelé régulièrement : horaires et règles Wi-Fi
    func automate(now: Date = Date()) {
        guard now.timeIntervalSince(automationCheck) >= 5 else { return }
        automationCheck = now
        followWiFiRules()
        followSchedule(now)
    }

    /// Réapplique les réglages déjà en place quand le rythme voulu change (début ou fin de plage)
    private func followSchedule(_ now: Date) {
        // Pas pendant une pause (appliquer la terminerait) ni avec des changements non appliqués
        guard installed, !busy, paused == nil, !pending, !scriptsOutdated,
              let applied, !applied.single, interval > 0 else { return }
        let wanted = NightSchedule.seconds(dayMinutes: applied.minutes, at: now)
        guard Int(interval) != wanted, now.timeIntervalSince(scheduleRetry) >= 600 else { return }
        scheduleRetry = now
        apply()
    }

    // MARK: Règles par réseau Wi-Fi

    private func followWiFiRules() {
        let ssid = WiFi.currentName()
        guard ssid != lastSSID else { return }
        guard WiFiRules.on, let ssid else { lastSSID = ssid; return }
        // Action impossible pour l'instant : on réessaie au prochain passage
        guard !busy else { return }
        lastSSID = ssid
        // Après une mise à jour, l'action demanderait le mot de passe : jamais sans l'utilisateur
        guard !scriptsOutdated else { return }
        if WiFiRules.trusted.contains(ssid) {
            guard installed else { return }
            stop()
            // busy : l'action est vraiment partie
            if busy, notifier.alerts {
                notifier.post("VPN arrêté", "« \(ssid) » est un réseau de confiance.", id: "wifi")
            }
        } else if WiFiRules.startElsewhere, !installed, canStart {
            apply()
            if busy, notifier.alerts {
                notifier.post("VPN démarré", "Connexion au réseau « \(ssid) ».", id: "wifi")
            }
        }
    }
}

/// Réglages des règles Wi-Fi
enum WiFiRules {
    static let onKey = "wifiRules", trustedKey = "trustedNetworks", startKey = "wifiStartElsewhere"

    static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }
    static var trusted: [String] { UserDefaults.standard.stringArray(forKey: trustedKey) ?? [] }
    static var startElsewhere: Bool { UserDefaults.standard.object(forKey: startKey) as? Bool ?? true }

    static func setTrusted(_ names: [String]) {
        UserDefaults.standard.set(names, forKey: trustedKey)
    }
}

enum WiFi {
    /// Nom du Wi-Fi utilisé, ou nil (câble, Wi-Fi coupé, localisation non autorisée)
    static func currentName() -> String? {
        if let test = ProcessInfo.processInfo.environment["VPNROTATE_TEST_SSID"] { return test.isEmpty ? nil : test }
        return CWWiFiClient.shared().interface()?.ssid()
    }
}

/// macOS ne donne le nom du Wi-Fi qu'aux apps autorisées à utiliser la localisation.
/// L'app ne lit jamais la position elle-même.
@MainActor
final class LocationAccess: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus
    private let manager = CLLocationManager()

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    var allowed: Bool { status == .authorizedAlways || status == .authorized }
    var denied: Bool { status == .denied || status == .restricted }

    func request() { manager.requestWhenInUseAuthorization() }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let value = manager.authorizationStatus
        Task { @MainActor in self.status = value }
    }
}

// MARK: Vérification des fuites

struct LeakItem: Identifiable, Equatable {
    var id: String { title }
    let title: String
    let detail: String
    /// nil : information, ni bonne ni mauvaise
    let ok: Bool?
}

struct LeakReport: Equatable {
    let date: Date
    let items: [LeakItem]
    var problems: Int { items.filter { $0.ok == false }.count }

    /// Texte pour AppleScript et Raccourcis
    var text: String {
        let lines = items.map { item in
            "\(item.ok == true ? "OK" : item.ok == false ? "PROBLÈME" : "INFO") – \(item.title) : \(item.detail)"
        }
        let summary = problems == 0 ? "Aucune fuite détectée." : "\(problems) problème\(problems > 1 ? "s" : "") détecté\(problems > 1 ? "s" : "")."
        return ([summary] + lines).joined(separator: "\n")
    }
}

enum LeakProbe {
    /// Serveurs DNS utilisés par macOS
    static func dnsServers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "VPNRotate" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        else { return [] }
        return value["ServerAddresses"] as? [String] ?? []
    }

    /// Carte réseau par laquelle part une adresse (nil : aucune route)
    static func route(to address: String) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get"] + (address.contains(":") ? ["-inet6"] : []) + [address]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "interface" { return parts[1] }
        }
        return nil
    }

    /// Une adresse IPv6 publique quelconque, seulement pour savoir par où elle partirait
    static let ipv6Probe = "2606:4700:4700::1111"
}

extension Model {
    /// Vérifie l'adresse publique, les DNS, l'IPv6 et le blocage. Lecture seule : rien n'est modifié.
    @discardableResult
    func checkLeaks() async -> LeakReport {
        checkingLeaks = true
        defer { checkingLeaks = false }
        let tunnel = tunnelInterface
        let connected = tunnel != nil && currentID != nil && paused == nil
        var items: [LeakItem] = []

        items.append(LeakItem(title: "Tunnel VPN",
                              detail: connected ? "Connecté à \(currentName ?? "un serveur") (\(tunnel ?? "?"))."
                                  : paused != nil ? "En pause : votre vraie adresse est visible."
                                  : "VPN arrêté : votre vraie adresse est visible.",
                              ok: connected))

        await fetchIP()
        let home = UserDefaults.standard.string(forKey: "homeIP")
        if let ip {
            let org = ip.org.map { " (\($0))" } ?? ""
            if connected {
                let same = home == ip.ip
                items.append(LeakItem(title: "Adresse publique",
                                      detail: same ? "\(ip.ip)\(org) : c'est votre adresse sans VPN."
                                          : home == nil ? "\(ip.ip)\(org). Adresse sans VPN pas encore connue pour comparer."
                                          : "\(ip.ip)\(org), différente de votre adresse sans VPN.",
                                      ok: home == nil ? nil : !same))
            } else {
                items.append(LeakItem(title: "Adresse publique", detail: "\(ip.ip)\(org).", ok: nil))
            }
        } else {
            items.append(LeakItem(title: "Adresse publique", detail: "Impossible de la lire pour l'instant.", ok: nil))
        }

        let (dns, ipv6) = await Task.detached {
            let servers = LeakProbe.dnsServers().map { ($0, LeakProbe.route(to: $0)) }
            return (servers, LeakProbe.route(to: LeakProbe.ipv6Probe))
        }.value
        if dns.isEmpty {
            items.append(LeakItem(title: "Serveurs DNS", detail: "Aucun serveur DNS trouvé.", ok: nil))
        } else {
            let outside = dns.filter { !($0.1?.hasPrefix("utun") ?? false) }
            let list = dns.map { "\($0.0) via \($0.1.map { $0.hasPrefix("utun") ? "le tunnel" : $0 } ?? "aucune route")" }
                .joined(separator: ", ")
            items.append(LeakItem(title: "Serveurs DNS",
                                  detail: connected && outside.isEmpty ? "Tous passent par le tunnel : \(list)."
                                      : connected ? "Certains passent hors du tunnel : \(list)." : list + ".",
                                  ok: connected ? outside.isEmpty : nil))
        }

        let v6ok = ipv6 == nil || ipv6?.hasPrefix("utun") == true
        items.append(LeakItem(title: "IPv6",
                              detail: ipv6 == nil ? "Aucune route IPv6 vers Internet : rien ne peut sortir par là."
                                  : v6ok ? "Passe par le tunnel."
                                  : "Peut sortir par \(ipv6!), hors du tunnel.",
                              ok: connected ? v6ok : nil))

        let blocking = (applied ?? library).killSwitch
        items.append(LeakItem(title: "Blocage hors VPN",
                              detail: !installed ? (blocking ? "Activé dans les réglages : il agira quand le VPN tournera."
                                                             : "Désactivé dans les réglages.")
                                  : blocking ? "Activé : rien ne sort si le tunnel tombe."
                                  : "Désactivé : votre vraie adresse peut sortir si le tunnel tombe.",
                              ok: installed ? blocking : nil))

        let report = LeakReport(date: Date(), items: items)
        leakReport = report
        return report
    }

    /// Résumé de l'état, pour AppleScript et Raccourcis
    var statusText: String {
        if let pause = paused, pause.end > Date() {
            return "En pause jusqu'à \(pause.end.formatted(date: .omitted, time: .shortened))."
        }
        if let name = currentName {
            let address = ip.map { " – IP \($0.ip)" + ($0.country.map { " (\($0))" } ?? "") } ?? ""
            return "Connecté à \(name)\(address)."
        }
        if installed { return "VPN en cours de connexion." }
        return "VPN arrêté."
    }
}

// MARK: Commandes AppleScript (utilisables dans l'app Raccourcis)

@MainActor
private func scriptModel() -> Model? { Model.shared }

@objc(VRNextCommand)
final class VRNextCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let model = scriptModel() else { return nil }
            if model.installed { model.changeNow() } else { model.apply() }
            return nil
        }
    }
}

@objc(VRStartCommand)
final class VRStartCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let model = scriptModel() else { return nil }
            // Déjà en marche : on termine seulement une pause
            if model.paused != nil { model.changeNow() } else if !model.installed { model.apply() }
            return nil
        }
    }
}

@objc(VRStopCommand)
final class VRStopCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            if let model = scriptModel(), model.installed { model.stop() }
            return nil
        }
    }
}

@objc(VRPauseCommand)
final class VRPauseCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let asked = (evaluatedArguments?["minutes"] as? Int) ?? 15
        // Mêmes durées que dans l'app
        let minutes = [5, 15, 60].min { abs($0 - asked) < abs($1 - asked) } ?? 15
        return MainActor.assumeIsolated {
            guard let model = scriptModel(), model.installed else { return nil }
            model.pause(minutes: minutes)
            return nil
        }
    }
}

@objc(VRStatusCommand)
final class VRStatusCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated { scriptModel()?.statusText ?? "VPN Rotate n'est pas prêt." }
    }
}

@objc(VRLeaksCommand)
final class VRLeaksCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        MainActor.assumeIsolated {
            guard let model = scriptModel() else { return "VPN Rotate n'est pas prêt." }
            // Réponse quand la vérification est finie
            suspendExecution()
            Task { @MainActor in
                let report = await model.checkLeaks()
                self.resumeExecution(withResult: report.text)
            }
            return nil
        }
    }
}
