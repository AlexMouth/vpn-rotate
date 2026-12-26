import SwiftUI

/// Sauvegarde et restauration de la liste et des réglages
extension Model {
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
    func backUpDaily(now: Date) {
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
}
