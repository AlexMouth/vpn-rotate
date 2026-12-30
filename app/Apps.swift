import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Apps choisies par l'utilisateur : rotation reportée (Quiet.swift) ou VPN en pause tant qu'elles
// sont ouvertes. Et nouveau serveur au réveil du Mac après une longue veille.

enum AppRules {
    /// Identifiants des apps (com.exemple.app)
    static let holdKey = "holdApps"
    static let pauseKey = "pauseApps"
    static let holdOnKey = "holdDuringApps"
    static let pauseOnKey = "pauseForApps"
    static let limit = 30

    static var holdOn: Bool { UserDefaults.standard.object(forKey: holdOnKey) as? Bool ?? true }
    static var pauseOn: Bool { UserDefaults.standard.object(forKey: pauseOnKey) as? Bool ?? true }
    static var holdApps: [String] { list(holdKey) }
    static var pauseApps: [String] { list(pauseKey) }

    static func list(_ key: String) -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    /// Seuls des identifiants plausibles sont gardés (restauration d'une sauvegarde)
    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 200 && id.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
    }

    /// Nom de la première app de la liste en cours d'exécution
    static func runningName(_ ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        let wanted = Set(ids)
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && wanted.contains($0.bundleIdentifier ?? "")
        }) else { return nil }
        return app.localizedName ?? name(app.bundleIdentifier ?? "")
    }

    static func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }

    static func name(_ id: String) -> String {
        guard let url = url(id) else { return id }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(_ id: String) -> NSImage {
        url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }
}

enum WakeRotation {
    static let key = "rotateOnWake"
    static let minutesKey = "rotateOnWakeMinutes"
    static let choices = [30, 60, 180, 480]
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static var minutes: Int {
        let value = UserDefaults.standard.integer(forKey: minutesKey)
        return choices.contains(value) ? value : 60
    }

    static func label(_ minutes: Int) -> String { minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h" }
}

extension Model {
    /// Ouverture ou fermeture d'une app : vérification tout de suite, sans attendre le prochain relevé
    func watchApps() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !AppRules.holdApps.isEmpty || !AppRules.pauseApps.isEmpty else { return }
                    self.automationCheck = .distantPast
                    self.automate()
                }
            }
        }
    }

    // MARK: Pause pour certaines apps

    /// Appelé régulièrement (voir automate)
    func followAppPause(_ now: Date) {
        guard !appPauseRenewing else { return }
        let name = AppRules.pauseOn ? AppRules.runningName(AppRules.pauseApps) : nil
        if let ours = appPause {
            // Fichier de pause vidé : reprise en cours, demandée par l'utilisateur
            guard let paused, paused != .over else {
                // Reprise demandée par l'utilisateur (ou VPN arrêté) : pas de nouvelle pause pour cette app
                if !busy {
                    appPause = nil
                    appPauseDeclined = name != nil
                }
                return
            }
            if name == nil {
                guard !busy else { return }
                appPause = nil
                changeNow()
                log(.app, String(localized: "VPN repris : \(ours) est fermée."))
                if notifier.alerts { notifier.post(String(localized: "VPN repris"), String(localized: "\(ours) est fermée."), id: "apps") }
            } else if paused.end.timeIntervalSince(now) < 300 {
                renewAppPause()
            }
            return
        }
        guard let name else { appPauseDeclined = false; return }
        // Pause déjà en cours (demandée à la main) ou réglages pas en place : rien à faire
        guard !appPauseDeclined, installed, applied != nil, !busy, paused == nil, !scriptsOutdated,
              speedTask == nil else { return }
        appPause = name
        pause(minutes: 15)
        log(.app, String(localized: "VPN en pause : \(name) est ouverte."))
        if notifier.alerts {
            notifier.post(String(localized: "VPN en pause"), String(localized: "\(name) est ouverte : le VPN reprendra à sa fermeture."), id: "apps")
        }
    }

    /// Prolonge la pause de 15 minutes, discrètement. Si l'app VPN Rotate est quittée, le VPN reprend tout seul.
    private func renewAppPause() {
        appPauseRenewing = true
        Task { @MainActor in
            _ = await execute("/usr/bin/sudo", ["-n", helperPath + "/control.sh", "pause", "15"])
            refresh()
            appPauseRenewing = false
        }
    }

    // MARK: Réveil

    func wentToSleep() { sleptAt = Date() }

    /// Après une veille assez longue, nouveau serveur (et nouvelle adresse) dès que le réseau est revenu
    func wokeUp() {
        guard let start = sleptAt else { return }
        sleptAt = nil
        let slept = Date().timeIntervalSince(start)
        guard WakeRotation.on, slept >= TimeInterval(WakeRotation.minutes * 60) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            refresh()
            guard installed, !busy, paused == nil, !scriptsOutdated, let applied, !applied.single,
                  holdReason == nil, appPause == nil, speedTask == nil else { return }
            // Déjà changé depuis la mise en veille (rotation prévue rattrapée au réveil)
            if let last = lastChange, last > start { return }
            changeNow()
            let hours = Int(slept / 3600)
            log(.wake, hours >= 1 ? String(localized: "Nouveau serveur au réveil, après \(hours) h de veille.")
                : String(localized: "Nouveau serveur au réveil, après \(Int(slept / 60)) min de veille."))
        }
    }
}

/// Liste d'apps modifiable (icône, nom, bouton pour retirer)
struct AppListEditor: View {
    let key: String
    @StateObject private var ids = Box<[String]>([])

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ids.value, id: \.self) { id in
                HStack(spacing: 8) {
                    Image(nsImage: AppRules.icon(id)).resizable().frame(width: 18, height: 18)
                    Text(AppRules.name(id)).lineLimit(1)
                    Spacer()
                    Button { save(ids.value.filter { $0 != id }) } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.borderless).foregroundStyle(Theme.dim)
                    .help("Retirer de la liste")
                    .accessibilityLabel("Retirer \(AppRules.name(id))")
                }
            }
            if ids.value.isEmpty {
                Text("Aucune app choisie.").font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            if ids.value.count < AppRules.limit {
                Button("Ajouter une app…") { choose() }.controlSize(.small)
            }
        }
        .padding(.leading, 4)
        .onAppear { ids.value = AppRules.list(key) }
    }

    private func save(_ list: [String]) {
        ids.value = list
        UserDefaults.standard.set(list, forKey: key)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Ajouter"
        guard panel.runModal() == .OK else { return }
        var list = ids.value
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, AppRules.valid(id),
                  id != Bundle.main.bundleIdentifier, !list.contains(id) else { continue }
            list.append(id)
        }
        save(Array(list.prefix(AppRules.limit)))
    }
}

/// Réglages : VPN en pause pour certaines apps, nouveau serveur au réveil
struct AppsCard: View {
    @EnvironmentObject var model: Model
    @AppStorage(AppRules.pauseOnKey) private var pauseOn = true
    @AppStorage(WakeRotation.key) private var wakeOn = true
    @AppStorage(WakeRotation.minutesKey) private var wakeMinutes = 60

    var body: some View {
        SettingsCard(symbol: "app.badge.checkmark.fill", title: "Apps et réveil",
                     subtitle: "Certaines apps refusent les VPN, et une longue veille est un bon moment pour changer d'adresse.") {
            Toggle(isOn: $pauseOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mettre le VPN en pause pour certaines apps")
                    Text("Banque, impôts… Tant qu'une de ces apps est ouverte, le VPN et le blocage sont coupés. Il reprend à sa fermeture, avec une notification. Si vous reprenez vous-même, l'app n'insiste pas.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if pauseOn { AppListEditor(key: AppRules.pauseKey) }
            if let name = model.appPause {
                Label("En pause : \(name) est ouverte.", systemImage: "pause.circle.fill")
                    .font(.callout).foregroundStyle(Theme.exposed)
            }
            Divider()
            Toggle(isOn: $wakeOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nouveau serveur au réveil du Mac")
                    Text("Après une longue veille, l'app passe au serveur suivant dès que le réseau revient. Seulement en rotation.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if wakeOn {
                Picker("Après une veille d'au moins", selection: $wakeMinutes) {
                    ForEach(WakeRotation.choices, id: \.self) { Text(WakeRotation.label($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }
}
