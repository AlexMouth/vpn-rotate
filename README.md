# VPN Rotate

Application macOS qui change automatiquement de serveur VPN (WireGuard, avec les fichiers `.conf` de votre fournisseur) à intervalle régulier.

- Import de vos fichiers `.conf` et choix des serveurs de la rotation
- Page Serveurs : filtres qui se combinent (région et pays, type de serveur, fournisseur, temps de réponse, favoris, dans la rotation, listes), recherche, tri, et carte des serveurs trouvés. En un clic, la rotation est limitée aux serveurs trouvés ou aux favoris (2 serveurs au minimum, puis changements à appliquer), et les filtres peuvent être gardés comme liste. Le pays vient du nom du serveur, fichiers NordVPN compris (`fr1234.nordvpn.com`). Les favoris passent en premier dans les menus, sans changer l'ordre de la rotation
- Mode « Serveur unique » : le VPN reste sur le serveur choisi, sans rotation, et s'y reconnecte si le tunnel tombe ou si le serveur ne répond plus
- Recherche du serveur le plus rapide à répondre : l'application mesure le temps de réponse (ping) de chaque serveur, VPN arrêté. Ce n'est pas une mesure du débit, et certains serveurs ne répondent pas au ping alors qu'ils fonctionnent
- Serveur qui ne répond plus, ou qui ne laisse plus passer Internet : détecté en quelques minutes, puis passage au suivant sans attendre la prochaine rotation. Si aucun ne répond (Internet coupé par exemple), le tunnel reste en place et le VPN reprend tout seul
- Serveurs souvent en panne mis de côté : un serveur qui n'a pas répondu 2 fois en 24 h, alors qu'un autre répondait, est essayé en dernier pendant 24 h. L'application l'indique dans la liste des serveurs
- Adresse vérifiée après chaque changement de serveur : si le nouveau serveur sort avec la même adresse IP que le précédent, l'application le signale (« Inchangée ») et envoie une notification
- Passage du Wi-Fi au câble (et inversement) : le VPN suit la connexion principale du Mac, vérifiée chaque minute. « Câble » ou « Wi-Fi » s'affiche pour la connexion utilisée par le VPN
- Pause de 5, 15 ou 60 minutes : le VPN est coupé puis reprend automatiquement, en général dans la minute qui suit la fin. Pendant la pause, et jusqu'à la reprise, votre vraie adresse est visible et le blocage hors VPN est levé
- Quatre pages : Carte, Serveurs, Activité et Réglages. L'état du VPN se voit partout : vert quand il est connecté, orange quand votre vraie adresse est visible. La carte du monde montre la position actuelle et le circuit des serveurs visités ; ⌘K ouvre la recherche d'un pays
- Page Réglages : l'essentiel d'un côté, tout le reste rangé dans « Avancé », avec une recherche
- Débit en direct, statistiques par serveur et hors VPN, avec export CSV. Le détail heure par heure couvre environ les 90 derniers jours enregistrés ; les jours plus anciens sont gardés sous forme de totaux par jour
- Blocage hors VPN (kill switch, pare-feu pf de macOS) : rien ne sort en clair pendant un changement de serveur ou si le tunnel tombe (sauf pendant une pause). Les adresses des serveurs désignés par un nom sont gardées pour pouvoir se reconnecter. Contrôlé chaque minute dans le pare-feu et remis en place s'il a disparu
- Notifications : serveur injoignable, aucun serveur qui répond, tunnel tombé, VPN rétabli, adresse IP inchangée, rappel quand le VPN est resté arrêté longtemps (2 h par défaut, réglable, jamais sur les Wi-Fi de confiance), et en option chaque changement de serveur (tant que l'application est ouverte)
- Icône dans la barre des menus : état du VPN (en couleur quand l'adresse réelle est visible), IP, changement de serveur, pause et arrêt ; l'application y reste quand sa fenêtre est fermée
- Raccourci clavier (en option, dans les réglages, ⌃⌥⌘N par défaut, modifiable) : change de serveur depuis n'importe quelle app, tant que l'application est ouverte, sans autorisation d'accessibilité
- Horaires (en option, dans les réglages) : un autre rythme de rotation sur une plage horaire, par exemple aucun changement de serveur la nuit
- Réseaux Wi-Fi (en option) : le VPN s'arrête sur vos réseaux de confiance et, si vous le voulez, démarre sur les autres. macOS ne donne le nom du Wi-Fi qu'avec l'accès à la localisation ; l'application ne lit jamais votre position. Un réseau par câble ne change rien
- Raccourcis et AppleScript : changer de serveur, se connecter à un pays, démarrer, arrêter, mettre en pause, lire l'état, vérifier les fuites ou mesurer le débit depuis l'app Raccourcis (action « Exécuter un script AppleScript »), par exemple `tell application "VPN Rotate" to change server`. Les lignes à copier sont dans les réglages
- Vérification des fuites (dans les réglages) : tunnel actif, adresse visible comparée à votre adresse sans VPN, serveurs DNS et IPv6 qui passent par le tunnel, blocage hors VPN. Tout est vérifié sur le Mac, sans nouveau service extérieur. En option, vérification automatique après chaque changement de serveur, avec une notification seulement en cas de problème
- Débit des serveurs (dans les réglages) : mesure le serveur actuel ou chaque serveur de la rotation, puis propose de décocher ceux deux fois plus lents que le plus rapide. Compte aussi les données perdues en route (100 petits messages vers Cloudflare), qui font sauter les appels et les jeux : un serveur qui en perd plus que les autres est moins bien noté et moins choisi. Utilise le test de vitesse public de Cloudflare (environ 40 Mo téléchargés par serveur)
- Changement automatique si la connexion rame (dans la carte Débit, activé par défaut) : petit contrôle toutes les 5 minutes (100 Ko, environ 30 Mo par jour). Sous 3 Mbit/s, l'application passe au serveur suivant et vous prévient. Au plus 3 changements par heure
- Rotation qui privilégie les serveurs rapides (dans la carte Débit, activé par défaut) : une fois au moins 2 serveurs mesurés, le serveur suivant est tiré au sort, avec plus de chances pour les plus rapides. Fonctionne tant que l'application est ouverte
- Nouvelle mesure du débit chaque semaine (dans la carte Débit, activée par défaut) : la nuit, entre 1 h et 6 h, quand le Mac n'est pas utilisé depuis 15 minutes. Elle s'arrête dès que vous revenez. Si le Mac est éteint toutes les nuits, elle se fait après 10 jours, lors d'une absence de 30 minutes
- Historique dans la carte Débit : ce que l'application a fait toute seule (serveur quitté parce qu'il était lent, pause des changements automatiques, mesure de la semaine)
- Ne pas déranger (dans les réglages, activé par défaut) : le changement de serveur attend la fin d'un appel (micro ou caméra utilisés par Zoom, Teams, FaceTime, Meet…, au plus 3 heures) ou d'un gros téléchargement (plus de 1,5 Mo/s pendant 30 secondes, au plus 30 minutes). Rien n'est écouté : l'application voit seulement si le micro ou la caméra sont allumés. Si l'application est quittée, le changement se fait quelques minutes plus tard
- Apps choisies (dans les réglages) : la rotation attend la fermeture de certaines apps (au plus 12 heures), ou le VPN se met en pause tant qu'une app est ouverte (banque, impôts…) et reprend à sa fermeture, avec une notification
- Nouveau serveur au réveil du Mac (activé par défaut) : après une veille d'au moins 1 heure (30 min à 8 h, au choix), l'application passe au serveur suivant dès que le réseau revient. Seulement en rotation
- Courbe du débit et du temps de réponse dans le temps (carte Débit) : chaque mesure est gardée 120 jours, avec la moyenne et la tendance (mieux, moins bien ou stable) pour chaque serveur
- Temps de changement (dans la page Activité) : durée de chaque changement de serveur, comparaison des 10 derniers avec ceux d'avant et moyenne par serveur
- Retrait de serveurs annulable pendant 5 minutes : le serveur revient à sa place, avec ses mesures
- Résumé de la semaine (dans les notifications, activé par défaut) : le dimanche soir, données passées par le VPN, serveur le plus rapide et actions automatiques
- Moins d'activité au repos : relevés espacés à 60 secondes en mode économie d'énergie, ou sans VPN quand aucune règle Wi-Fi n'est active
- Sauvegarde et restauration (dans les réglages) : serveurs, favoris et réglages (horaires, réseaux Wi-Fi, débit, ne pas déranger…) dans un seul fichier, pour un autre Mac ou après une réinstallation. Le fichier contient les clés des serveurs : à garder en lieu sûr. Une sauvegarde automatique est faite chaque jour sur le Mac (les 7 dernières sont gardées)
- Ouverture à la connexion au Mac (en option, depuis le dossier Applications) : seule l'icône apparaît, sans la fenêtre
- Mises à jour depuis l'application : recherche quotidienne des nouvelles versions publiées ici, installation et relance en un clic. Chaque version est signée par l'auteur : l'application refuse une archive modifiée
- En français ou en anglais : l'application suit la langue du Mac
- Réglages et journal : phrases simples par défaut, détail technique au choix

## Télécharger

Prenez `VPN-Rotate.zip` dans la page **Releases** de ce dépôt.

Configuration requise : Mac Apple Silicon (arm64) sous **macOS 27 ou plus récent** (version minimale des outils WireGuard embarqués).

## Installer

1. Décompressez le zip et glissez **VPN Rotate** dans le dossier Applications.
2. Ouvrez-la. L'application n'est pas notariée par Apple : macOS la bloque la première fois. Allez dans **Réglages Système → Confidentialité et sécurité**, puis cliquez sur **Ouvrir quand même**.
3. À l'installation, le mot de passe administrateur est demandé une fois (il peut l'être à nouveau après une mise à jour).
4. Ajoutez au moins deux fichiers `.conf`, puis démarrez la rotation. Pour rester sur un seul serveur, choisissez **Serveur unique** (un fichier suffit). Quittez d'abord toute autre application VPN.

Le VPN continue quand l'application est fermée : utilisez **Arrêter** pour couper le VPN.

Ne publiez jamais vos fichiers `.conf` : ils contiennent vos clés privées.

## Compiler

Il faut les outils en ligne de commande Xcode et Homebrew :

```bash
brew install wireguard-tools bash
./app/build.sh
```

Les tests (`tests/all.sh`) ne touchent ni au VPN, ni au réseau du Mac.

## Composants tiers

L'archive téléchargeable embarque [wireguard-tools](https://git.zx2c4.com/wireguard-tools/) (GPL-2.0), [wireguard-go](https://git.zx2c4.com/wireguard-go/) (MIT), [GNU bash](https://www.gnu.org/software/bash/) et readline (GPL-3.0), ncurses (MIT) et gettext/libintl (LGPL-2.1), tels que distribués par Homebrew. Leurs sources sont disponibles aux adresses des projets.

Les contours des pays de la carte viennent de [Natural Earth](https://www.naturalearthdata.com/) (domaine public), simplifiés par `app/countries.py`.
