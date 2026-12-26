import CoreAudio
import CoreMediaIO
import Foundation
import SwiftUI

// Moments à ne pas couper : appel en cours (micro ou caméra utilisés) ou gros téléchargement.
// Le changement de serveur prévu est alors reporté par le service (control.sh hold),
// puis fait dès la fin de l'appel ou du téléchargement.

enum QuietTimes {
    static let callsKey = "holdDuringCalls"
    static let downloadsKey = "holdDuringDownloads"
    static var calls: Bool { UserDefaults.standard.object(forKey: callsKey) as? Bool ?? true }
    static var downloads: Bool { UserDefaults.standard.object(forKey: downloadsKey) as? Bool ?? true }

    /// Au-dessus de 1,5 Mo/s reçus en moyenne sur 30 s : gros téléchargement (ou vidéo en haute qualité)
    static let downloadBytesPerSecond = 1_500_000.0
    static let trafficWindow: TimeInterval = 30
    /// Chaque report dure 3 minutes et se renouvelle tant que l'appel ou le téléchargement continue :
    /// si l'app est quittée, le changement se fait quand même peu après
    static let holdMinutes = 3
    /// Au-delà, le changement se fait quand même (micro resté ouvert, téléchargement sans fin)
    static let maxCall: TimeInterval = 3 * 3600
    static let maxDownload: TimeInterval = 30 * 60
    static let maxApp: TimeInterval = 12 * 3600
    /// Le report n'est posé qu'à l'approche du changement prévu
    static let lead: TimeInterval = 240
}

/// « Garder ce serveur » pendant un moment, puis la rotation reprend
enum KeepServer {
    static let key = "keepServerUntil"
    /// Au plus jusqu'au lendemain soir
    static let maxDuration: TimeInterval = 36 * 3600

    static func load() -> Date? {
        guard let date = UserDefaults.standard.object(forKey: key) as? Date, date > Date() else { return nil }
        return min(date, Date().addingTimeInterval(maxDuration))
    }
    static func save(_ date: Date?) {
        if let date { UserDefaults.standard.set(date, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// Choix proposés : 1 h, 3 h, jusqu'à demain 8 h
    static func tomorrowMorning(from now: Date = Date()) -> Date {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow) ?? now.addingTimeInterval(12 * 3600)
    }

    /// « à 15:30 » aujourd'hui, « à demain 08:00 » sinon
    static func untilText(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? String(localized: "à \(time)") : String(localized: "à demain \(time)")
    }
}

/// Menu « Garder ce serveur » (barre des menus et fenêtre)
struct KeepChoices: View {
    @ObservedObject var model: Model

    var body: some View {
        if let until = model.keepUntil {
            Text("Gardé jusqu'\(KeepServer.untilText(until))")
            Button("Reprendre la rotation") { model.stopKeeping() }
            Divider()
        }
        Button("1 heure") { model.keepServer(until: Date().addingTimeInterval(3600)) }
        Button("3 heures") { model.keepServer(until: Date().addingTimeInterval(3 * 3600)) }
        Button("Jusqu'à demain matin") { model.keepServer(until: KeepServer.tomorrowMorning()) }
    }
}

enum QuietReason: Equatable {
    case call, download, app(String), snoozed, kept(Date)
    /// Demandé par l'utilisateur : pas de limite de durée, pas d'attente de l'approche du changement
    var asked: Bool {
        switch self {
        case .snoozed, .kept: true
        default: false
        }
    }
    var text: String {
        switch self {
        case .kept(let until): String(localized: "serveur gardé jusqu'\(KeepServer.untilText(until))")
        case .snoozed: String(localized: "à votre demande")
        case .call: String(localized: "appel en cours")
        case .download: String(localized: "téléchargement en cours")
        case .app(let name): String(localized: "\(name) ouverte")
        }
    }
    /// Au-delà, le changement se fait quand même
    var limit: TimeInterval {
        switch self {
        case .snoozed: TimeInterval(Notifier.snoozeMinutes * 60 + 120)
        case .kept: KeepServer.maxDuration
        case .call: QuietTimes.maxCall
        case .download: QuietTimes.maxDownload
        case .app: QuietTimes.maxApp
        }
    }
}

/// Micro ou caméra utilisés par une app (rien n'est écouté ni filmé : on lit seulement l'état)
enum CallDetector {
    /// Processus de macOS qui gardent parfois le micro ouvert sans qu'il y ait d'appel
    private static let ignored = ["com.apple.corespeech", "com.apple.assistant", "com.apple.siri",
                                  "com.apple.SpeechRecognitionCore", "com.apple.accessibility"]

    static var inCall: Bool { microphoneInUse() || cameraInUse() }

    static func microphoneInUse() -> Bool {
        let me = getpid()
        return audioList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList,
                         AudioObjectID.self).contains { process in
            guard audioList(process, kAudioProcessPropertyIsRunningInput, UInt32.self).first ?? 0 != 0,
                  audioList(process, kAudioProcessPropertyPID, pid_t.self).first != me else { return false }
            let bundle = bundleID(process) ?? ""
            return !ignored.contains { bundle.hasPrefix($0) }
        }
    }

    static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return false }
        return devices.contains { device in
            var running = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var value: UInt32 = 0
            var read: UInt32 = 0
            return CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size),
                                             &read, &value) == 0 && value != 0
        }
    }

    private static func audioList<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                     _ type: T.Type) -> [T] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer) == noErr else { return [] }
        return (0..<Int(size) / MemoryLayout<T>.stride).map {
            buffer.load(fromByteOffset: $0 * MemoryLayout<T>.stride, as: T.self)
        }
    }

    private static func bundleID(_ process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
}

extension Model {
    /// Octets reçus par le tunnel depuis le relevé précédent, gardés 30 s pour la moyenne
    func noteTraffic(_ received: UInt64, seconds: TimeInterval, at now: Date) {
        guard seconds > 0, seconds <= 120 else { trafficSamples = []; return }
        trafficSamples.append((now, seconds, received))
        trafficSamples.removeAll { now.timeIntervalSince($0.0) >= QuietTimes.trafficWindow }
    }

    /// Débit reçu moyen (octets par seconde) ; nil tant que les relevés ne couvrent pas 20 s
    var downloadRate: Double? {
        let seconds = trafficSamples.reduce(0) { $0 + $1.1 }
        guard seconds >= 20 else { return nil }
        return trafficSamples.reduce(0.0) { $0 + Double($1.2) } / seconds
    }

    /// La rotation tourne et pourrait changer de serveur toute seule
    private var holdable: Bool {
        guard let applied else { return false }
        return installed && paused == nil && !applied.single && interval > 0 && !scriptsOutdated && currentID != nil
    }

    /// Appelé régulièrement (voir automate)
    func followQuietTimes(_ now: Date) {
        guard !holdRequesting else { return }
        let holdFile = sharePath + "/hold"
        // Report retiré par le service (changement demandé, pause, arrêt) : on repart de zéro
        if holdUntil != nil, !FileManager.default.fileExists(atPath: holdFile) {
            clearHold()
        }
        guard holdable else {
            if holdUntil != nil { clearHold() }
            return
        }
        var reason: QuietReason?
        if let until = snoozeUntil, now >= until { snoozeUntil = nil }
        if let until = keepUntil, now >= until { keepUntil = nil }
        if let until = keepUntil {
            reason = .kept(until)
        } else if snoozeUntil != nil {
            reason = .snoozed
        } else if QuietTimes.calls, CallDetector.inCall {
            reason = .call
        } else if AppRules.holdOn, let name = AppRules.runningName(AppRules.holdApps) {
            reason = .app(name)
        } else if QuietTimes.downloads, let rate = downloadRate, rate >= QuietTimes.downloadBytesPerSecond {
            reason = .download
        }
        // Report trop long : le changement se fait, puis plus de report tant que ça continue
        if let reason, !reason.asked, let started = holdStarted,
           now.timeIntervalSince(started) >= reason.limit {
            holdExhausted = true
        }
        if reason == nil { holdExhausted = false }
        if holdExhausted, reason?.asked != true { reason = nil }

        guard let reason else {
            if holdUntil != nil { releaseHold() }
            return
        }
        if holdUntil == nil {
            // Rien à reporter tant que le changement prévu est loin
            guard reason.asked || nextChange.map({ $0.timeIntervalSince(now) <= QuietTimes.lead }) == true
            else { return }
            holdStarted = now
        }
        assign(\.holdReason, reason)
        // Renouvelé une minute et demie avant la fin (relevés espacés de 60 s au plus)
        if let until = holdUntil, until.timeIntervalSince(now) > 90 { return }
        requestHold(QuietTimes.holdMinutes)
        if FileManager.default.fileExists(atPath: sharePath + "/held"), !holdLogged {
            holdLogged = true
            log(.hold, String(localized: "Changement de serveur reporté : \(reason.text)."))
        }
    }

    /// Deux minutes avant le changement prévu : notification avec un bouton « Reporter »
    func warnBeforeChange(_ now: Date) {
        guard notifier.upcoming, holdable, holdReason == nil, !holdRequesting,
              let last = lastChange, upcomingWarned != last, let next = nextChange else { return }
        let left = next.timeIntervalSince(now)
        // Avant le choix du serveur rapide (95 s avant) ; relevés espacés de 60 s au plus
        guard left > 95, left <= 180 else { return }
        // Un changement de plage horaire ne se reporte pas
        if NightSchedule.on, let boundary = NightSchedule.nextBoundary(after: now), boundary <= next { return }
        upcomingWarned = last
        let minutes = max(1, Int((left / 60).rounded()))
        notifier.post(String(localized: "Changement de serveur dans \(minutes) min"),
                      String(localized: "La connexion sera coupée quelques secondes."),
                      id: Notifier.upcomingCategory, category: Notifier.upcomingCategory)
    }

    /// Bouton « Reporter » de la notification : le changement prévu attend
    func snooze() {
        guard holdable else { return }
        snoozeUntil = Date().addingTimeInterval(TimeInterval(Notifier.snoozeMinutes * 60))
        notifier.withdraw(id: Notifier.upcomingCategory)
        log(.hold, String(localized: "Changement de serveur reporté de \(Notifier.snoozeMinutes) minutes."))
        holdLogged = true
        followQuietTimes(Date())
    }

    /// « Garder ce serveur » : aucun changement prévu ni automatique avant cette heure
    func keepServer(until: Date) {
        guard holdable else { return }
        keepUntil = until
        snoozeUntil = nil
        log(.hold, String(localized: "Serveur gardé jusqu'\(KeepServer.untilText(until))."))
        holdLogged = true
        // Un report déjà posé pour une autre raison prend la nouvelle
        if holdUntil != nil { holdUntil = .distantPast }
        followQuietTimes(Date())
    }

    /// La rotation reprend : le changement prévu se fait s'il est déjà dépassé
    func stopKeeping() {
        guard keepUntil != nil else { return }
        keepUntil = nil
        followQuietTimes(Date())
    }

    /// La rotation peut être gardée sur le serveur actuel
    var canKeep: Bool { holdable && !busy }

    /// Fin de l'appel ou du téléchargement : le changement reporté se fait tout de suite
    private func releaseHold() {
        let held = FileManager.default.fileExists(atPath: sharePath + "/held")
        clearHold()
        requestHold(0)
        if held, !holdLogged { log(.hold, String(localized: "Changement de serveur reporté puis fait à la fin.")) }
    }

    private func clearHold() {
        holdUntil = nil
        holdStarted = nil
        holdLogged = false
        assign(\.holdReason, nil)
    }

    /// Discret : pas de « busy », pas d'attente du résultat, l'interface ne bouge pas
    private func requestHold(_ minutes: Int) {
        holdRequesting = true
        if minutes > 0 { holdUntil = Date().addingTimeInterval(TimeInterval(minutes * 60)) }
        Task { @MainActor in
            let failure = await execute("/usr/bin/sudo", ["-n", helperPath + "/control.sh", "hold", String(minutes)])
            holdRequesting = false
            // Échec (service arrêté entre-temps…) : pas de report affiché
            if failure != nil, minutes > 0 { clearHold() }
        }
    }
}

/// Réglages : ne pas couper un appel ni un téléchargement
struct QuietCard: View {
    @AppStorage(QuietTimes.callsKey) private var calls = true
    @AppStorage(QuietTimes.downloadsKey) private var downloads = true
    @AppStorage(AppRules.holdOnKey) private var apps = true

    var body: some View {
        SettingsCard(symbol: "phone.badge.waveform.fill", color: .teal, title: "Ne pas déranger",
                     subtitle: "Le changement de serveur coupe la connexion quelques secondes : il attend la fin d'un appel, d'un téléchargement ou la fermeture des apps choisies.") {
            toggle($calls, "Pendant un appel",
                   "Micro ou caméra utilisés (Zoom, Teams, FaceTime, Meet…). Rien n'est écouté : l'app voit seulement s'ils sont allumés. Au plus 3 heures.")
            Divider()
            toggle($downloads, "Pendant un gros téléchargement",
                   "Plus de 1,5 Mo/s reçus pendant 30 secondes. Au plus 30 minutes.")
            Divider()
            toggle($apps, "Quand certaines apps sont ouvertes",
                   "Banque, streaming, jeu… La rotation attend leur fermeture. Au plus 12 heures.")
            if apps { AppListEditor(key: AppRules.holdKey) }
        }
    }

    private func toggle(_ value: Binding<Bool>, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.setting)
    }
}
