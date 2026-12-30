import SwiftUI

/// Actions qui passent par le service : appliquer, changer, mettre en pause, installer, désinstaller
extension Model {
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

    static let scripts = ["control.sh", "rotate.sh", "net.sh", "stats.sh"]
    private static let tools = ["bash", "wg", "wg-quick", "wireguard-go"]

    /// Vrai si le fichier installé est identique à celui de l'application
    func upToDate(_ installedName: String, _ bundledName: String) -> Bool {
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
        action = arguments.first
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
            action = nil
        }
    }
}
