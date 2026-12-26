import Foundation
import UserNotifications

/// Notifications du Centre de notifications. Elles ne partent que pendant que
/// l'application est ouverte : la rotation, elle, tourne sans elle.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let alertsKey = "notifyAlerts"
    static let changesKey = "notifyChanges"
    /// Prévenir juste avant un changement prévu, avec un bouton pour le reporter
    static let upcomingKey = "notifyUpcoming"
    static let upcomingCategory = "upcoming"
    static let snoozeAction = "snooze"
    static let snoozeMinutes = 30
    /// Rappel « VPN arrêté » (voir Reminder.swift)
    static let offCategory = "off"
    static let startAction = "start"

    /// Bouton « Reporter » touché dans la notification
    var onSnooze: (() -> Void)?
    /// Bouton « Démarrer » touché dans le rappel
    var onStart: (() -> Void)?

    /// Hors d'un paquet .app (tests), le centre de notifications n'existe pas
    private let center: UNUserNotificationCenter? =
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()

    override init() {
        super.init()
        UserDefaults.standard.register(defaults: [Self.alertsKey: true, Self.changesKey: false, Self.upcomingKey: false])
        center?.delegate = self
        let snooze = UNNotificationAction(identifier: Self.snoozeAction,
                                          title: String(localized: "Reporter de \(Self.snoozeMinutes) min"))
        let start = UNNotificationAction(identifier: Self.startAction, title: String(localized: "Démarrer"))
        center?.setNotificationCategories([UNNotificationCategory(identifier: Self.upcomingCategory,
                                                                  actions: [snooze], intentIdentifiers: []),
                                           UNNotificationCategory(identifier: Self.offCategory,
                                                                  actions: [start], intentIdentifiers: [])])
    }

    var alerts: Bool { UserDefaults.standard.bool(forKey: Self.alertsKey) }
    var changes: Bool { UserDefaults.standard.bool(forKey: Self.changesKey) }
    var upcoming: Bool { UserDefaults.standard.bool(forKey: Self.upcomingKey) }

    /// Demande l'autorisation (macOS ne la montre qu'une fois) ; rend vrai si refusée
    func authorize(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let center else { return }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            center.getNotificationSettings { settings in
                let denied = settings.authorizationStatus == .denied
                DispatchQueue.main.async { MainActor.assumeIsolated { done(denied) } }
            }
        }
    }

    /// Un même `id` remplace la notification précédente au lieu de s'empiler
    func post(_ title: String, _ body: String, id: String, sound: Bool = false, category: String? = nil) {
        // Copie de test : écrit la notification au lieu de l'afficher
        if ProcessInfo.processInfo.environment["VPNROTATE_TEST_ROOT"] != nil {
            FileHandle.standardError.write(Data("NOTIF [\(id)] \(title) — \(body)\n".utf8))
            return
        }
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        if let category { content.categoryIdentifier = category }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Retire une notification déjà affichée
    func withdraw(id: String) {
        center?.removeDeliveredNotifications(withIdentifiers: [id])
    }

    /// Bouton d'une notification
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == Self.snoozeAction {
            DispatchQueue.main.async { self.onSnooze?() }
        } else if response.actionIdentifier == Self.startAction {
            DispatchQueue.main.async { self.onStart?() }
        }
        completionHandler()
    }

    /// Affichées aussi quand l'application est au premier plan
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
