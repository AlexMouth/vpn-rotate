import Foundation

/// Rappel quand le VPN est resté arrêté longtemps, avec un bouton pour le démarrer
enum OffReminder {
    static let key = "offReminder"
    static let minutesKey = "offReminderMinutes"
    static let choices = [30, 60, 120, 240, 480]
    static let defaultMinutes = 120
    static let id = "off"
    /// Un VPN laissé arrêté n'est rappelé qu'une fois par jour
    static let pause: TimeInterval = 86_400
    /// Après l'ouverture de l'app ou une veille, le temps que le Wi-Fi soit reconnu
    static let settle: TimeInterval = 60
    /// Écart entre deux contrôles qui trahit une veille : VPN arrêté, l'app ne contrôle que toutes les 60 à 70 s
    static let sleepGap: TimeInterval = 180
    private static let sinceKey = "offReminderSince", lastKey = "offReminderLast"

    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static var minutes: Int {
        let value = UserDefaults.standard.integer(forKey: minutesKey)
        return choices.contains(value) ? value : defaultMinutes
    }

    static func label(_ minutes: Int) -> String { WakeRotation.label(minutes) }

    /// Gardé d'une ouverture de l'app à l'autre
    static var since: Date? {
        get { UserDefaults.standard.object(forKey: sinceKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: sinceKey) }
    }
    static var last: Date? {
        get { UserDefaults.standard.object(forKey: lastKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastKey) }
    }

    static func due(since: Date, last: Date?, minutes: Int, now: Date) -> Bool {
        guard now.timeIntervalSince(since) >= TimeInterval(minutes * 60) else { return false }
        return last.map { now.timeIntervalSince($0) >= pause } ?? true
    }
}

extension Model {
    /// Appelé régulièrement (voir automate)
    func followOffReminder(_ now: Date) {
        if now.timeIntervalSince(offReminderCheck) > OffReminder.sleepGap { offReminderReady = now.addingTimeInterval(OffReminder.settle) }
        offReminderCheck = now
        // Une pause ou une panne garde le service en place : seul un vrai arrêt compte.
        // applied est vide si le VPN n'a jamais servi ou a été désinstallé.
        guard !installed, applied != nil else {
            if OffReminder.since != nil {
                OffReminder.since = nil
                OffReminder.last = nil
                notifier.withdraw(id: OffReminder.id)
            }
            return
        }
        guard now >= offReminderReady, !busy else { return }
        // Réseau de confiance : l'arrêt est voulu, le temps ne compte pas
        if let ssid = WiFi.currentName(), WiFiRules.trusted.contains(ssid) {
            OffReminder.since = now
            return
        }
        guard let since = OffReminder.since else { OffReminder.since = now; return }
        guard OffReminder.on, canStart,
              OffReminder.due(since: since, last: OffReminder.last, minutes: OffReminder.minutes, now: now) else { return }
        OffReminder.last = now
        notifier.post(String(localized: "VPN arrêté"),
                      String(localized: "Le VPN est arrêté depuis plus de \(OffReminder.label(OffReminder.minutes))."),
                      id: OffReminder.id, category: Notifier.offCategory)
    }

    /// Bouton « Démarrer » du rappel, touché parfois longtemps après
    func startFromReminder() {
        guard !installed, !busy, canStart else { return }
        apply()
    }
}
