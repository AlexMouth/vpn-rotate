import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// Cartes des Réglages sur l'application : notifications, barre des menus, raccourci, sauvegarde, mises à jour…
extension SettingsPage {
    private func notifyToggle(_ isOn: Binding<Bool>, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        Toggle(isOn: Binding(get: { isOn.wrappedValue },
                             set: { isOn.wrappedValue = $0; if $0 { model.enableNotifications() } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.setting)
    }

    var notifications: some View {
        SettingsCard(symbol: "bell.badge.fill", title: "Notifications",
                     subtitle: "Envoyées tant que VPN Rotate est ouverte, même en arrière-plan.") {
            notifyToggle($notifyAlerts, "Alertes",
                         "Serveur injoignable, aucun serveur qui répond, tunnel tombé, VPN rétabli.")
            Divider()
            notifyToggle($notifyChanges, "Changements de serveur",
                         "À chaque rotation, quand la fenêtre n'est pas au premier plan.")
            Divider()
            notifyToggle($notifyUpcoming, "Juste avant un changement",
                         "Deux minutes avant, avec un bouton pour le reporter de 30 minutes.")
            Divider()
            notifyToggle($offReminder, "VPN resté arrêté",
                         "Un rappel avec un bouton « Démarrer », une fois par jour au plus. Jamais sur vos réseaux Wi-Fi de confiance.")
            if offReminder {
                Picker("Après", selection: $offMinutes) {
                    ForEach(OffReminder.choices, id: \.self) { Text(OffReminder.label($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Divider()
            notifyToggle($weeklySummary, "Résumé de la semaine",
                         "Le dimanche soir : données passées par le VPN, serveur le plus rapide, actions automatiques.")
            Divider()
            notifyToggle($monthlyReport, "Bilan du mois",
                         "Au début du mois : données, temps connecté, pays les plus utilisés, meilleur serveur selon la note.")
            if model.notificationsDenied && (notifyAlerts || notifyChanges || notifyUpcoming || offReminder || weeklySummary || monthlyReport) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.exposed)
                    Text("macOS bloque les notifications de VPN Rotate.").font(.callout)
                    Spacer()
                    Button("Ouvrir les réglages") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    var menuBarCard: some View {
        SettingsCard(symbol: "menubar.rectangle", title: "Barre des menus",
                     subtitle: "État du VPN et changement de serveur sans ouvrir la fenêtre.") {
            Toggle(isOn: $menuBar) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Afficher dans la barre des menus")
                    Text(menuBar
                         ? "Fermer la fenêtre garde VPN Rotate ouverte, et ses notifications. Quittez-la depuis ce menu."
                         : "Fermer la fenêtre quitte VPN Rotate. Le VPN, lui, continue.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if menuBar {
                Divider()
                Toggle(isOn: $menuBarColor) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Icône en couleur")
                        Text(menuBarColor
                             ? "Verte quand le VPN est connecté, orange dès que votre vraie adresse est visible : VPN arrêté, en pause ou interrompu."
                             : "En couleur, orange, seulement quand votre vraie adresse est visible : VPN arrêté, en pause ou interrompu.")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.setting)
                Divider()
                Toggle(isOn: $menuBarCountdown) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Compte à rebours")
                        Text("Affiche à côté de l'icône le temps avant le prochain changement de serveur, par exemple « 12 min ».")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.setting)
            }
        }
    }

    var hotkeyCard: some View {
        SettingsCard(symbol: "keyboard.fill", title: "Raccourci clavier",
                     subtitle: "Depuis n'importe quelle app, tant que VPN Rotate est ouverte, même fenêtre fermée.") {
            Toggle(isOn: $hotkeyOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer de serveur avec \(hotkey.label)")
                    Text(model.library.single ? "En mode serveur unique, reconnecte le même serveur. Un bip signale que ce n'est pas possible."
                         : "Passe au serveur suivant, ou reprend après une pause. Un bip signale que ce n'est pas possible.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            .onChange(of: hotkeyOn) { hotkey.update() }
            HStack(spacing: 8) {
                if hotkey.recording {
                    Label("Appuyez sur la combinaison…", systemImage: "keyboard")
                        .font(.callout).foregroundStyle(Theme.dim)
                    Button("Annuler") { hotkey.stopRecording() }.controlSize(.small)
                } else {
                    Text(hotkey.label)
                        .font(.callout.monospaced().weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Raccourci actuel : \(hotkey.label)")
                    Button("Modifier…") { hotkey.startRecording() }.controlSize(.small)
                    if !hotkey.isDefault {
                        Button("Par défaut") { hotkey.reset() }.controlSize(.small)
                    }
                }
                Spacer()
            }
            if hotkey.recording {
                Text("Avec au moins ⌘, ⌥ ou ⌃. Échap pour annuler.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            if hotkey.failed {
                Label("Ce raccourci est déjà utilisé par une autre app.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Theme.exposed)
            }
        }
    }

    var backupCard: some View {
        SettingsCard(symbol: "externaldrive.fill", title: "Sauvegarde",
                     subtitle: "Serveurs, favoris et réglages dans un seul fichier, pour un autre Mac ou après une réinstallation.") {
            HStack(spacing: 10) {
                Button("Sauvegarder…") { saveBackup() }
                Button("Restaurer…") { chooseBackup() }
                if !model.automaticBackups.isEmpty {
                    Menu("Revenir à une date") {
                        ForEach(model.automaticBackups, id: \.self) { url in
                            if let day = LibraryStore.day(of: url) {
                                Button(day.formatted(date: .complete, time: .omitted)) {
                                    backupNote.value = nil
                                    restoreFile.value = url
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
            }
            Text("Une sauvegarde automatique est faite chaque jour sur ce Mac ; les 7 dernières sont gardées.")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Label("Le fichier contient les clés de vos serveurs VPN : gardez-le en lieu sûr.", systemImage: "key.fill")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            if let note = backupNote.value {
                Label(note, systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(Theme.connectedLine)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = String(localized: "Sauvegarde VPN Rotate.json")
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                if model.exportBackup(to: url) { backupNote.value = String(localized: "Sauvegarde enregistrée : \(url.lastPathComponent)") }
            }
        }
    }

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                backupNote.value = nil
                restoreFile.value = url
            }
        }
    }

    var loginCard: some View {
        SettingsCard(symbol: "power", title: "Ouverture automatique",
                     subtitle: "Les notifications et les relevés hors VPN commencent dès l'ouverture de votre session.") {
            Toggle(isOn: Binding(get: { loginItem.requested }, set: { loginItem.set($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ouvrir VPN Rotate à la connexion au Mac")
                    Text(!loginItem.inApplications && !loginItem.requested
                         ? "Placez d'abord VPN Rotate dans le dossier Applications, puis ouvrez-la de là."
                         : menuBar ? "Seule l'icône de la barre des menus apparaît, sans la fenêtre."
                         : "La fenêtre s'ouvre, car l'icône de la barre des menus est désactivée.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            // Toujours possible de désactiver, même depuis un autre dossier
            .disabled(!loginItem.inApplications && !loginItem.requested)
            if loginItem.status == .requiresApproval {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.exposed)
                    Text("macOS attend votre accord pour ouvrir VPN Rotate.").font(.callout)
                    Spacer()
                    Button("Ouvrir les réglages") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if let error = loginItem.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Theme.exposed)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var updates: some View {
        let release: Release? = switch updater.phase {
        case .available(let r), .installing(let r, _): r
        default: nil
        }
        return SettingsCard(symbol: "arrow.down.circle.fill", title: "Mises à jour",
                            subtitle: "Version installée : \(updater.current). Les nouvelles versions viennent des Releases GitHub du projet.") {
            HStack(spacing: 8) {
                updateStatus
                Spacer()
                if updater.busy { ProgressView().controlSize(.small) }
                Button("Rechercher") { Task { await updater.check() } }
                    .disabled(updater.busy)
            }
            if let release {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nouveautés de la version \(release.version)").font(.callout.weight(.semibold))
                    if !release.notes.isEmpty {
                        ScrollView {
                            Text(release.notes).font(.system(size: 12)).foregroundStyle(Theme.dim)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 120)
                    }
                    HStack {
                        Link("Voir sur GitHub", destination: release.page).font(.callout)
                        Spacer()
                        Button("Installer et relancer") { Task { await updater.install(release) } }
                            .buttonStyle(SoftStyle(prominent: true, height: 30))
                            .disabled(updater.busy)
                    }
                    Text("Le VPN continue pendant la mise à jour. Le mot de passe administrateur peut être demandé à son prochain démarrage.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Toggle(isOn: $autoUpdate) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rechercher automatiquement")
                    Text("Une fois par jour, tant que VPN Rotate est ouverte. Rien n'est installé sans votre accord.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
        }
    }

    @ViewBuilder private var updateStatus: some View {
        switch updater.phase {
        case .idle:
            Text("Pas encore vérifié").foregroundStyle(Theme.dim)
        case .checking:
            Text("Recherche…").foregroundStyle(Theme.dim)
        case .upToDate:
            Label("VPN Rotate est à jour", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.connectedLine)
        case .available(let r):
            Label("Version \(r.version) disponible", systemImage: "sparkles")
                .foregroundStyle(Theme.accent)
        case .installing(_, let step):
            Text(step).foregroundStyle(Theme.dim)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.exposed)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var wireGuard: some View {
        SettingsCard(symbol: "lock.shield.fill",
                     title: "WireGuard",
                     subtitle: model.hasWireGuard ? "Inclus dans l'application, rien d'autre à installer."
                         : "Absent de cette copie de l'application.") {
            EmptyView()
        }
    }

    var uninstall: some View {
        SettingsCard(symbol: "trash.fill", title: "Désinstaller le service",
                     subtitle: "Supprime le service, l'autorisation sans mot de passe, la copie des serveurs et le journal. Vos serveurs ajoutés et vos statistiques sont conservés.") {
            HStack {
                Spacer()
                Button("Désinstaller…", role: .destructive) { confirmUninstall.value = true }
                    .controlSize(.large)
                    .disabled(model.busy)
            }
        }
    }
}

/// Un réglage : le texte à gauche, l'interrupteur toujours au bord droit de la carte
struct SettingToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(SmallSwitch(width: 40)).labelsHidden()
        }
    }
}

extension ToggleStyle where Self == SettingToggleStyle {
    static var setting: SettingToggleStyle { SettingToggleStyle() }
}
