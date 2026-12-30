// Tests de la logique de l'application : compilés avec ses fichiers par tests/app.sh, sans jamais l'ouvrir
import CryptoKit
import Foundation

@main
struct AppTests {
    static var failures = 0

    static func check(_ name: String, _ result: Bool) {
        print(result ? "  ok     \(name)" : "  ÉCHEC  \(name)")
        if !result { failures += 1 }
    }

    static let conf = "[Interface]\nPrivateKey = essai\n[Peer]\nEndpoint = 192.0.2.1:51820\n"

    /// Dossier temporaire neuf avec les fichiers de deux serveurs (macOS vide lui-même ses dossiers temporaires)
    static func store() -> (LibraryStore, Library) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vpnrotate-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var library = Library()
        library.servers = [Server(name: "Suisse"), Server(name: "Japon")]
        for server in library.servers {
            try! PrivateFile.write(Data(conf.utf8), to: folder.appendingPathComponent(server.file))
        }
        return (LibraryStore(folder: folder), library)
    }

    static func backup(_ library: Library) -> Backup {
        Backup(library: library, configs: Dictionary(uniqueKeysWithValues: library.servers.map { ($0.id.uuidString, conf) }),
               preferences: [:])
    }

    static func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? 0
    }

    static func name(_ loaded: LibraryStore.Loaded) -> String {
        switch loaded {
        case .ready: "ready"
        case .new: "new"
        case .recovered: "recovered"
        case .lost: "lost"
        case .locked: "locked"
        }
    }

    static func library(_ loaded: LibraryStore.Loaded) -> Library? {
        switch loaded {
        case .ready(let library), .recovered(let library, _): library
        default: nil
        }
    }

    static func main() async throws {
        let fm = FileManager.default

        print("Liste de serveurs")
        do {
            let (store, list) = store()
            check("première ouverture : liste neuve", name(store.load()) == "new")
            try JSONEncoder().encode(list).write(to: store.file)
            check("liste intacte relue", name(store.load()) == "ready" && library(store.load()) == list)

            let broken = Data("{\"servers\": [{\"na".utf8)
            try broken.write(to: store.file)
            if case .lost(let copy) = store.load() {
                let kept = store.folder.appendingPathComponent(copy)
                check("liste abîmée sans sauvegarde : gardée à côté", (try? Data(contentsOf: kept)) == broken && mode(kept) == 0o600)
            } else { check("liste abîmée sans sauvegarde : gardée à côté", false) }

            try store.save(backup(list))
            // Un .conf disparu est repris de la sauvegarde, un .conf présent n'est pas touché
            let gone = store.folder.appendingPathComponent(list.servers[0].file)
            let present = store.folder.appendingPathComponent(list.servers[1].file)
            try fm.moveItem(at: gone, to: store.folder.appendingPathComponent("ailleurs"))
            try Data("plus récent".utf8).write(to: present)
            let loaded = store.load()
            check("liste abîmée : reprise de la sauvegarde", name(loaded) == "recovered" && library(loaded) == list)
            check("fichier .conf manquant recréé", (try? String(contentsOf: gone, encoding: .utf8)) == conf && mode(gone) == 0o600)
            check("fichier .conf présent gardé", (try? String(contentsOf: present, encoding: .utf8)) == "plus récent")

            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: store.file.path)
            check("liste impossible à lire : verrouillée", name(store.load()) == "locked")
        }
        let future = #"{"servers":[{"id":"\#(UUID().uuidString)","name":"A","kinds":["typeInconnu"]}],"nouveau":1}"#
        check("liste d'une version plus récente lisible",
              (try? JSONDecoder().decode(Library.self, from: Data(future.utf8)))?.servers.count == 1)

        print("Sauvegarde automatique")
        do {
            let (store, list) = store()
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            for day in 0..<10 { try store.save(backup(list), now: start.addingTimeInterval(Double(day) * 86_400)) }
            let all = store.backups()
            check("les 7 dernières gardées, la plus récente d'abord", all.count == 7
                  && all.first?.lastPathComponent == store.backupURL(for: start.addingTimeInterval(9 * 86_400)).lastPathComponent)
            check("contient les clés : lisible par soi seul", mode(all[0]) == 0o600 && mode(store.backupFolder) == 0o700)
            check("relue à l'identique", Backup.read(all[0])?.library == list && Backup.read(all[0])?.configs.count == 2)
            try Data().write(to: store.backupFolder.appendingPathComponent("mes notes.json"))
            check("autre fichier ignoré", store.backups().count == 7)
            try Data("abîmée".utf8).write(to: all[0])
            check("sauvegarde abîmée : la précédente est prise", library(store.load()) == list)
            check("aucun brouillon oublié", try fm.contentsOfDirectory(atPath: store.backupFolder.path).allSatisfy { !$0.hasPrefix(".") })
        }

        print("Temps protégé et temps sans VPN")
        do {
            let hour = 3600.0
            func texts(_ total: Double, _ stopped: Double) -> [String] {
                let time = TimeSplit(total: total, stopped: stopped)
                return [time.connected, time.stopped, time.total].map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
            }
            /// Minutes lues dans le texte affiché
            func minutes(_ text: String) -> Int {
                if text.hasPrefix("<") { return 0 }
                let digits = text.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
                guard text.contains("h") else { return Int(digits.joined()) ?? -1 }
                let short = text.hasSuffix("min") ? Int(digits.last ?? "") ?? -1 : 0
                return (Int((text.hasSuffix("min") ? Array(digits.dropLast()) : digits).joined()) ?? -1) * 60 + short
            }
            check("333,3 h et 2,8 h : 333 + 3 = 336", texts(336.1 * hour, 2.8 * hour) == ["333 h", "3 h", "336 h"])
            check("courte période sans VPN : en minutes", texts(336 * hour, 95 * 60) == ["334 h 25 min", "1 h 35 min", "336 h"])
            check("quelques secondes sans VPN : jamais « 0 »", texts(600.5, 20) == ["9 min", "1 min", "10 min"]
                  && texts(650, 20) == ["10 min", "< 1 min", "10 min"])
            check("toujours ou jamais protégé", texts(48 * hour, 0) == ["48 h", "0 min", "48 h"]
                  && texts(48 * hour, 48 * hour) == ["0 min", "48 h", "48 h"])
            check("reste de calcul ignoré", texts(48 * hour, 0.000001) == ["48 h", "0 min", "48 h"])
            var exact = true, honest = true
            for total in stride(from: 60.0, through: 2000 * hour, by: 9973) {
                for share in [0, 0.0001, 0.003, 0.01, 0.2, 0.5, 0.99, 0.9999, 1] {
                    let shown = texts(total, total * share), on = minutes(shown[0]), off = minutes(shown[1])
                    if on + off != minutes(shown[2]) { exact = false }
                    if Double(on) * 60 > total * (1 - share) + 1 || (total * share >= 1 && shown[1] == "0 min") { honest = false }
                }
            }
            check("les deux parts font toujours le total affiché", exact)
            check("protection jamais exagérée, période sans VPN jamais cachée", honest)
        }

        print("Données perdues")
        do {
            check("part perdue", Pinger.lossShare(sent: 100, received: 95) == 0.05 && Pinger.lossShare(sent: 100, received: 100) == 0)
            check("sans réponse ou presque : inconnu", Pinger.lossShare(sent: 100, received: 0) == nil
                  && Pinger.lossShare(sent: 100, received: 49) == nil && Pinger.lossShare(sent: 0, received: 0) == nil)
            check("ping réel vers ce Mac : aucune perte", Pinger.loss(to: "127.0.0.1", pings: 10) { false } == 0)
            check("mesure annulée", Pinger.loss(to: "127.0.0.1", pings: 10) { true } == nil)

            let (_, list) = store()
            let a = list.servers[0].id, b = list.servers[1].id
            func scores(_ first: Double?, _ second: Double?) -> (Double, Double) {
                let speeds = [a: SpeedResult(mbps: 100, date: Date(), ms: 20, loss: first),
                              b: SpeedResult(mbps: 100, date: Date(), ms: 20, loss: second)]
                let all = ServerScore.compute(servers: list.servers, speeds: speeds, latencies: [:], failures: [:])
                return (all[a] ?? -1, all[b] ?? -1)
            }
            func near(_ value: Double, _ wanted: Double) -> Bool { abs(value - wanted) < 0.001 }
            check("sans mesure de pertes : note inchangée", near(scores(nil, nil).0, 5) && near(scores(nil, 0.05).0, 5))
            check("5 % de pertes : note baissée d'un quart", near(scores(0, 0.05).0, 5) && near(scores(0, 0.05).1, 3.75))
            check("pertes communes à tous : pas comptées", near(scores(0.05, 0.05).0, 5) && near(scores(0.05, 0.05).1, 5))
            check("au plus la moitié", near(scores(0, 0.4).1, 2.5))

            let old = Data(#"{"mbps":50,"date":0,"ms":12}"#.utf8)
            let read = try? JSONDecoder().decode(SpeedResult.self, from: old)
            check("ancienne mesure toujours lisible", read?.mbps == 50 && read?.loss == nil)
        }

        print("Mises à jour")
        do {
            let author = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
            let key = author.publicKey.rawRepresentation.base64EncodedString()
            let zip = Data("archive".utf8)
            let good = Data((try author.signature(for: zip).base64EncodedString() + "\n").utf8)
            let foreign = Data(try other.signature(for: zip).base64EncodedString().utf8)
            check("signature de l'auteur acceptée", Updater.signed(zip, signature: good, key: key))
            check("archive modifiée refusée", !Updater.signed(zip + [0], signature: good, key: key))
            check("signature d'un autre refusée", !Updater.signed(zip, signature: foreign, key: key))
            check("signature vide ou illisible refusée", !Updater.signed(zip, signature: Data(), key: key)
                  && !Updater.signed(zip, signature: Data("??".utf8), key: key))
            check("clé publique de l'application valide", Data(base64Encoded: Updater.authorKey)?.count == 32)
            check("2.10 plus récente que 2.9", Updater.isNewer("2.10", than: "2.9") && !Updater.isNewer("2.9", than: "2.10")
                  && !Updater.isNewer("2.9", than: "2.9"))
        }

        print("Journal lisible")
        do {
            let text = """
            2026-12-20 01:50:00 installation terminée
            [#] wg setconf utun4 /dev/fd/63
            2026-12-20 01:50:01 DNS restaurés : Wi-Fi
            2026-12-20 01:50:02 connecté : wg-US-FL-49
            2026-12-20 01:50:02 IPv6 hors tunnel bloqué : ::/1
            2026-12-20 01:50:02 connexion en 4,5 s
            2026-12-20 01:50:05 vérification : DNS OK, accès IP OK, résolution OK, interface en12
            2026-12-20 01:55:00 sans réponse : wg-US-FL-49, Internet ne passe plus, reconnexion demandée
            2026-12-20 01:55:05 vérification : DNS OK, accès IP OK, résolution KO, interface en12
            2026-12-20 01:55:06 événement nouveau
            2026-12-20 01:56:29 VPN arrêté
            2026-12-20 01:56:30 IPv6 rétabli : ::/1
            2026-12-20 01:57:00 VPN arrêté
            """
            let events = Journal.events(in: text)
            let country = countryName("US"), time = 4.5.formatted(.number.precision(.fractionLength(1)).locale(french))
            check("phrases simples, sans détail technique", events.map(\.text) == [
                "Réglages appliqués", "Connecté à wg-US-FL-49 (\(country)) en \(time) s", "wg-US-FL-49 (\(country)) ne répond plus",
                "Problème de connexion : noms des sites", "Événement nouveau", "VPN arrêté"])
            check("heure et ligne d'origine gardées", events[1].entry.time == "01:50:02" && events[1].entry.line.hasSuffix("connecté : wg-US-FL-49"))
            check("les plus récents d'abord gardés", Journal.events(in: text, limit: 1).map(\.text) == ["VPN arrêté"])
            check("journal vide", Journal.events(in: "").isEmpty)
        }

        print("Temps de changement")
        do {
            let text = """
            2026-12-20 01:00:00 connecté : A
            2026-12-20 01:00:01 connexion en 4,2 s
            2026-12-20 01:15:00 connecté : B
            2026-12-20 01:15:01 changement de serveur en 8,0 s
            détail sans date
            2026-12-20 01:30:00 connecté : A
            2026-12-20 01:30:01 changement de serveur en 6,5 s
            """
            let points = SwitchHistory.read(log: text, after: nil)
            check("changements lus, démarrages laissés de côté", points.map(\.server) == ["B", "A"] && points.map(\.seconds) == [8, 6.5])
            let now = points[1].date.addingTimeInterval(60)
            check("journal relu sans doublon", SwitchHistory.merge(points, log: text, cleared: nil, now: now) == points)
            check("seuls les nouveaux ajoutés", SwitchHistory.merge([points[0]], log: text, cleared: nil, now: now) == points)
            check("gardés quand le journal est raccourci", SwitchHistory.merge(points, log: "", cleared: nil, now: now) == points)
            check("rien ne revient après une remise à zéro", SwitchHistory.merge([], log: text, cleared: now, now: now).isEmpty)
            let future = SwitchPoint(date: now.addingTimeInterval(1e6), server: "A", seconds: 1)
            check("date dans le futur écartée", SwitchHistory.merge([future], log: text, cleared: nil, now: now) == points)
            func series(_ values: [Double]) -> [SwitchPoint] {
                values.enumerated().map { SwitchPoint(date: now.addingTimeInterval(Double($0) * 60), server: $0 % 2 == 0 ? "A" : "B", seconds: $1) }
            }
            check("pas de comparaison trop tôt", SwitchHistory.comparison(series(Array(repeating: 8, count: 19))) == nil)
            let compared = SwitchHistory.comparison(series(Array(repeating: 8, count: 10) + Array(repeating: 5, count: 10)))
            check("10 derniers comparés aux précédents", compared?.recent == 5 && compared?.before == 8)
            check("nombre limité", SwitchHistory.merge(series(Array(repeating: 1, count: 400)), log: "", cleared: nil,
                                                      now: now.addingTimeInterval(1e6)).count == SwitchHistory.limit)
            let servers = SwitchHistory.byServer(series([4, 9, 6, 7]))
            check("moyenne par serveur, plus lent d'abord", servers.map(\.name) == ["B", "A"] && servers.map(\.seconds) == [8, 5])
        }

        print("Annuler un retrait")
        do {
            let list = ["A", "B", "C", "D"].map { Server(name: $0) }
            func removal(_ indexes: [Int]) -> Removal { Removal(items: indexes.map { Removal.Item(server: list[$0], index: $0) }) }
            check("un serveur revient à sa place", removal([1]).restored(in: [list[0], list[2], list[3]]) == list)
            check("plusieurs reviennent à leur place", removal([0, 2, 3]).restored(in: [list[1]]) == list)
            check("liste raccourcie entre-temps", removal([3]).restored(in: [list[0]]).map(\.name) == ["A", "D"])
            check("jamais deux fois le même", removal([1]).restored(in: list) == list)
        }

        print("Rappel VPN arrêté")
        do {
            let start = Date(timeIntervalSince1970: 1_000_000)
            func due(_ hours: Double, last: Double? = nil) -> Bool {
                OffReminder.due(since: start, last: last.map { start.addingTimeInterval($0 * 3600) }, minutes: 120,
                                now: start.addingTimeInterval(hours * 3600))
            }
            check("pas avant le délai", !due(1.9))
            check("au bout du délai", due(2))
            check("une seule fois par jour", !due(20, last: 2) && due(26, last: 2))
            // VPN arrêté, l'app ne contrôle que toutes les 60 s, avec 10 s de tolérance
            check("rythme normal non pris pour une veille", OffReminder.sleepGap > 70)
        }

        print("Blocage hors VPN")
        do {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            func ok(_ file: String, wanted: Bool = true, installed: Bool = true, paused: Bool = false) -> Bool? {
                BlockState.item(wanted: wanted, installed: installed, paused: paused, state: BlockState(file: file), now: now).ok
            }
            check("relevé récent : bon ou mauvais", ok("ok 1799999940\n") == true && ok("ko 1799999940\n") == false)
            check("relevé absent, ancien ou illisible : jamais « bon »", ok("") == nil && ok("ok 1799999000") == nil && ok("oui 1799999940") == nil)
            check("réglage coupé : signalé", ok("ok 1799999940", wanted: false) == false)
            check("VPN en pause ou arrêté : simple information", ok("ok 1799999940", paused: true) == nil && ok("", installed: false) == nil)
        }

        print("Comparaison des statistiques")
        do {
            let start = Date(timeIntervalSince1970: 1_800_000_000)
            func entry(_ days: Double) -> HistoryEntry {
                HistoryEntry(hour: start.addingTimeInterval(days * 86_400), server: "a", seconds: 60, received: 1, sent: 1)
            }
            check("période d'avant relevée en entier", Report.comparable([[entry(-1), entry(3)], [entry(0)]], from: start))
            check("relevés commencés au milieu : pas de comparaison", !Report.comparable([[entry(5)]], from: start))
            check("une des deux sources commencée plus tard", !Report.comparable([[entry(-9)], [entry(5)]], from: start))
            check("source vide ignorée, aucune donnée refusée", Report.comparable([[entry(-1)], []], from: start) && !Report.comparable([[], []], from: start))
            check("détail par heure trop récent", !Report.comparable([[entry(-9)]], from: start, hourlyStart: start.addingTimeInterval(3600)))
        }

        print("Adresse IP")
        do {
            let reply = #"{"ip":"192.0.2.7","success":true,"city":"Zurich","country":"Switzerland","country_code":"CH","latitude":47.37,"longitude":8.54,"connection":{"asn":64500,"org":"Essai SA"}}"#
            let info = try IPService.spare.decode(Data(reply.utf8))
            check("service de secours présenté comme le premier",
                  info == IPInfo(ip: "192.0.2.7", city: "Zurich", country: "CH", org: "AS64500 Essai SA", loc: "47.37,8.54"))
            check("refus du service de secours reconnu",
                  (try? IPService.spare.decode(Data(#"{"success":false,"ip":"x"}"#.utf8))) == nil)
        }

        print("Pays NordVPN")
        do {
            let known = ["fr1146-nordvpn": "FR", "uk2045.nordvpn.com": "GB", "li4-nordvpn-com": "LI", "nl1309": "NL",
                         "us9591.nordvpn.com.udp": "US", "lt16-nordvpn-TV": "LT", "se123_NordLynx": "SE"]
            for (name, code) in known.sorted(by: { $0.key < $1.key }) { check("\(name) → \(code)", countryCode(in: name) == code) }
            for name in ["vpn02", "no1", "is3", "xx1234", "fr1146abc", "mon-fr1146", "wg0"] {
                check("\(name) : pas de pays inventé", countryCode(in: name) == nil)
            }
            check("les autres noms ne changent pas", countryCode(in: "FR#12") == "FR" && countryCode(in: "CH-DE-9") == "DE"
                  && route(in: "CH-DE-9").entry == "CH" && countryCode(in: "UK-FREE#4") == "GB")
        }

        print("Filtres")
        do {
            func server(_ name: String, favorite: Bool = false, enabled: Bool = true, provider: String = "A", _ kinds: [ServerKind] = []) -> Server {
                Server(id: UUID(), name: name, enabled: enabled, favorite: favorite, provider: provider, kinds: kinds)
            }
            let fr = server("FR#1", favorite: true, [.p2p]), fr2 = server("FR#2", enabled: false), de = server("DE#1", provider: "B", [.p2p]),
                jp = server("JP#1", favorite: true, enabled: false), odd = server("maison")
            let all = [fr, fr2, de, jp, odd]
            let list = ServerList(name: "Travail", servers: [fr2.id, jp.id])
            let groups = ServerGroups(all, lists: [list])
            let data = FilterData(groups, latencies: [fr.id: .time(12), fr2.id: .time(90), de.id: .silent, jp.id: .time(240)],
                                  dead: [jp.id], duplicates: [fr2.id])
            func found(_ edit: (inout ServerFilters) -> Void) -> [String] {
                var filters = ServerFilters()
                edit(&filters)
                return filters.members(data).map(\.name)
            }
            check("sans filtre : tout, dans l'ordre", found { _ in } == all.map(\.name) && !ServerFilters().active)
            check("même groupe : l'un OU l'autre", found { $0.chosen = [.country("FR"), .country("JP")] } == ["FR#1", "FR#2", "JP#1"])
            check("groupes différents : l'un ET l'autre", found { $0.chosen = [.country("FR"), .country("JP")]; $0.favorites = true } == ["FR#1", "JP#1"])
            check("pays ET type", found { $0.chosen = [.country("FR"), .kind(.p2p)] } == ["FR#1"])
            check("sans type particulier", found { $0.chosen = [.kinds([])] } == ["FR#2", "JP#1", "maison"])
            let europe = ServerGroup.continent(continentCode("DE") ?? "")
            check("continent ET fournisseur", found { $0.chosen = [europe] } == ["FR#1", "FR#2", "DE#1"]
                  && found { $0.chosen = [europe, .provider("B")] } == ["DE#1"])
            check("dans la rotation", found { $0.inRotation = true } == ["FR#1", "DE#1", "maison"])
            check("répondent : mesurés et pas en panne", found { $0.responding = true } == ["FR#1", "FR#2"])
            check("temps maximal : limite comprise, muets exclus", found { $0.maxTime = 90 } == ["FR#1", "FR#2"] && found { $0.maxTime = 89 } == ["FR#1"])
            check("liste", found { $0.chosen = [.list(list.id, "Travail")] } == ["FR#2", "JP#1"])
            check("pays inconnu", found { $0.chosen = [.unknown] } == ["maison"])
            check("recherche en français, en anglais, sans accent", found { $0.search = "allemagne" } == ["DE#1"]
                  && found { $0.search = "germany" } == ["DE#1"] && found { $0.search = "  JAPON " } == ["JP#1"])
            check("recherche : tous les mots", found { $0.search = "france p2p" } == ["FR#1"] && found { $0.search = "france tor" }.isEmpty)
            check("recherche ET filtre", found { $0.search = "fr"; $0.favorites = true } == ["FR#1"])

            var filters = ServerFilters(favorites: true, chosen: [.country("FR")])
            check("nombres : un groupe s'ignore lui-même", filters.members(data, except: .country).map(\.name) == ["FR#1", "JP#1"]
                  && filters.members(data, except: .favorites).map(\.name) == ["FR#1", "FR#2"])
            filters.toggle(.country("JP"))
            filters.toggle(.country("FR"))
            check("cocher puis décocher", filters.chosen == [.country("JP")])

            let gone = ServerFilters(favorites: true, responding: true, maxTime: 50,
                                     chosen: [.country("BR"), .country("FR"), .list(list.id, "Ancien nom"), .list(UUID(), "Supprimée")])
            let left = gone.valid(in: FilterData(ServerGroups([fr2, de], lists: [list])))
            check("choix disparus oubliés, liste renommée gardée", left == ServerFilters(chosen: [.country("FR"), .list(list.id, "Travail")]))

            let same = FilterData(ServerGroups([fr, fr2]))
            check("groupe d'un seul choix caché", ServerFilters().choices(.country, same).isEmpty && ServerFilters().choices(.provider, same).isEmpty
                  && !ServerFilters(chosen: [.country("FR")]).choices(.country, same).isEmpty)
            check("un seul type parmi d'autres serveurs reste proposé", ServerFilters().choices(.kind, same).count == 2)
        }

        print("Fichiers WireGuard")
        check("fichier normal accepté", Model.validConfig(conf))
        check("commande cachée refusée", !Model.validConfig(conf + "postup = touch /tmp/x\n"))

        if CommandLine.arguments.count == 3 {
            print("Archive à publier")
            let zip = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let signature = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
            check("signature reconnue par l'application", Updater.signed(zip, signature: signature))
        }
        exit(failures == 0 ? 0 : 1)
    }
}
