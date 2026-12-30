import SwiftUI
import ServiceManagement

/// Partie gauche de la page Réglages : « L'essentiel », ou le réglage choisi dans « Avancé »
extension SettingsPage {
    var essentials: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("L'essentiel").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 8)
                row("Couper Internet si le VPN tombe",
                    "Votre vraie adresse ne sort jamais, même pendant un changement de serveur.",
                    isOn: $model.library.killSwitch, note: blockNote, item: .killSwitch)
                row("Se protéger sur un Wi-Fi inconnu",
                    "Le VPN démarre tout seul quand vous n'êtes ni chez vous ni sur un réseau de confiance.",
                    isOn: unknownWiFi, note: wifiNote, item: .wifi)
                row("Ne pas changer pendant un appel",
                    "Le changement de serveur attend que le micro ou la caméra soient libres.",
                    isOn: $quietCalls, note: nil, item: .quiet)
                row("Me prévenir si je reste sans VPN",
                    "Un rappel par jour au plus, jamais sur vos réseaux de confiance.",
                    isOn: Binding(get: { offReminder }, set: { offReminder = $0; if $0 { model.enableNotifications() } }),
                    note: reminderNote, item: .notifications)
                row("Ouvrir au démarrage du Mac",
                    menuBar ? "Seule l'icône de la barre des menus apparaît." : "La fenêtre s'ouvre avec votre session.",
                    isOn: Binding(get: { loginItem.requested }, set: { loginItem.set($0) }),
                    note: loginNote, item: .login, last: true,
                    // Toujours possible de désactiver, même depuis un autre dossier
                    disabled: !loginItem.inApplications && !loginItem.requested)
            }
            .padding(.horizontal, 30).padding(.vertical, 28)
        }
    }

    /// Le réglage choisi, avec toutes ses options
    func opened(_ item: SettingsItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button("L'essentiel", systemImage: "chevron.left") { navigation.setting = nil }
                    .buttonStyle(SoftStyle(height: 30))
                    .help("Revenir aux réglages essentiels")
                card(item).buttonStyle(SoftStyle(height: 30))
            }
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30).padding(.vertical, 24)
        }
        .id(item)
    }

    struct Note {
        let text: String
        var warning = false
    }

    private func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, isOn: Binding<Bool>,
                     note: Note?, item: SettingsItem, last: Bool = false, disabled: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 16, weight: .semibold))
                    Text(detail).font(.system(size: 13)).foregroundStyle(Theme.dim)
                    if let note {
                        Button { navigation.setting = item } label: {
                            Text(verbatim: note.text).font(.system(size: 13, weight: .medium))
                                .foregroundStyle(note.warning ? Theme.exposed : Theme.accent)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .help("Voir toutes les options")
                        .padding(.top, 2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(title, isOn: isOn).toggleStyle(SmallSwitch(width: 46)).labelsHidden().disabled(disabled)
            }
            .padding(.vertical, 18)
            if !last { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }

    // MARK: - Ce qui est vraiment en place

    /// Ce que le pare-feu applique, et pas seulement le réglage
    var blockNote: Note? {
        guard model.library.killSwitch else { return nil }
        guard model.installed else { return Note(text: String(localized: "Agira quand le VPN tournera")) }
        if let applied = model.applied, !applied.killSwitch {
            return Note(text: String(localized: "Pas encore appliqué"), warning: true)
        }
        if model.paused != nil { return Note(text: String(localized: "Levé pendant la pause")) }
        guard let state = model.blockState, abs(state.date.timeIntervalSinceNow) <= BlockState.maxAge else {
            return Note(text: String(localized: "Pas encore vérifié dans le pare-feu du Mac"))
        }
        return state.works ? Note(text: String(localized: "Vérifié dans le pare-feu du Mac"))
            : Note(text: String(localized: "Le pare-feu du Mac ne l'applique pas"), warning: true)
    }

    /// Démarrer le VPN hors des réseaux de confiance. L'éteindre garde l'arrêt automatique sur ces réseaux, s'il y en a.
    private var unknownWiFi: Binding<Bool> {
        Binding(get: { wifiOn && wifiStart }, set: { on in
            if on {
                wifiOn = true
                wifiStart = true
                if !location.allowed && !location.denied && WiFi.currentName() == nil { location.request() }
            } else if WiFiRules.trusted.isEmpty {
                wifiOn = false
            } else {
                wifiStart = false
            }
            model.lastSSID = nil
        })
    }

    private var wifiNote: Note? {
        guard wifiOn && wifiStart else { return nil }
        if !location.allowed && WiFi.currentName() == nil {
            return Note(text: String(localized: "Le nom du Wi-Fi n'est pas lisible : voir l'accès à la localisation"), warning: true)
        }
        let count = WiFiRules.trusted.count
        return Note(text: count == 0 ? String(localized: "Aucun réseau de confiance")
            : count == 1 ? String(localized: "1 réseau de confiance") : String(localized: "\(count) réseaux de confiance"))
    }

    private var reminderNote: Note? {
        guard offReminder else { return nil }
        if model.notificationsDenied { return Note(text: String(localized: "macOS bloque les notifications de VPN Rotate."), warning: true) }
        return Note(text: String(localized: "Après \(OffReminder.label(offMinutes))"))
    }

    private var loginNote: Note? {
        if let error = loginItem.error { return Note(text: error, warning: true) }
        if loginItem.status == .requiresApproval { return Note(text: String(localized: "macOS attend votre accord"), warning: true) }
        if !loginItem.inApplications && !loginItem.requested {
            return Note(text: String(localized: "Placez d'abord VPN Rotate dans le dossier Applications"))
        }
        return nil
    }
}
