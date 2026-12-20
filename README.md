# Linux (Debian kiosque) pour les tablettes Android RK3288 « AIO »

Ce projet remplace l'usage d'Android par un **Debian 12 (armhf)** avec un navigateur **Chromium en mode kiosque**, sur une
famille de tablettes chinoises RK3288 (carte `20180EE0018F`, Android 6.0.1, build `rk3288x-xg-z02yl185`). Le kiosque
parle aux **imprimantes de tickets** (USB, Bluetooth, réseau) et à un **port série** (kiosque à billets) à travers un
petit service local, le *bridge*.

> **Expérimental.** L'installation écrit dans des partitions de la tablette (`boot` et `recovery`).
> Une sauvegarde de chaque partition est faite **avant** d'écrire, et chaque écriture est relue et vérifiée. Mais un
> mauvais geste peut rendre une tablette inutilisable : lis ce document en entier avant de commencer.

---

## Sommaire
1. [Comprendre avant de commencer](#1-comprendre-avant-de-commencer)
2. [Ce qu'il te faut](#2-ce-quil-te-faut)
3. [Préparer la tablette (Android)](#3-préparer-la-tablette-android)
4. [Installer sur macOS](#4a-macos)  ·  [Linux](#4b-linux)  ·  [Windows](#4c-windows)
5. [Ce qui se passe sur la tablette, et ce que tu dois voir](#5-ce-qui-se-passe-sur-la-tablette-et-ce-que-tu-dois-voir)
6. [Se connecter à la tablette : les 3 types de connexion](#6-se-connecter-à-la-tablette--les-3-types-de-connexion)
7. [Changer de mode : bureau ⇄ kiosque, Linux ⇄ Android](#7-changer-de-mode--bureau--kiosque-linux--android)
8. [Régler le kiosque (adresse du site, Wi-Fi)](#8-régler-le-kiosque-adresse-du-site-wi-fi)
9. [Imprimantes et port série (le bridge)](#9-imprimantes-et-port-série-le-bridge)
10. [Accès à distance (Tailscale)](#10-accès-à-distance-tailscale)
11. [Revenir en arrière, restaurer](#11-revenir-en-arrière-restaurer)
12. [Problèmes fréquents](#12-problèmes-fréquents)
13. [Limites connues, état de validation](#13-limites-connues-état-de-validation)
14. [Pour les développeurs : fonctionnement et construction](#14-pour-les-développeurs--fonctionnement-et-construction)

---

## 1. Comprendre avant de commencer

### Principe : « double boot »
Android **reste** sur la tablette. Linux est ajouté à côté, et **la tablette démarre sous Linux par défaut** :

- Le système Debian est **un gros fichier** (`debian.img`) copié dans l'espace de stockage d'Android (`/data/linux/`).
- Le petit programme de démarrage Linux (noyau + démarreur) est écrit dans la partition **`boot`** : c'est ce que la tablette
  lance à chaque démarrage normal. Il retrouve le fichier et lance Debian.
- La partition **`recovery`** reçoit l'**image de démarrage Android d'origine** : c'est la porte de secours vers **Android**.

| Partition | Contient après l'installation | Démarre quand… |
|---|---|---|
| `boot` | **Linux** | démarrage normal (bouton d'alimentation, `reboot`) |
| `recovery` | **Android** (image d'origine) | `adb reboot recovery` lancé **depuis Android**, ou la touche « recovery » de la tablette si elle en a une |

Tout est **sauvegardé avant d'être écrit** (`backups/<numéro eMMC>/` : `boot.img` et `recovery.img` d'origine) et chaque écriture est
relue et comparée. Ancien montage, si tu préfères qu'Android reste le démarrage normal : `./scripts/deploy.sh --linux-in-recovery`
(Linux est alors lancé par `adb reboot recovery` seulement).

> **À savoir** : depuis **Linux**, il n'existe pas de commande « redémarrer en recovery ». Pour passer sous Android depuis Linux,
> on utilise `android-boot` (voir §7.2), qui remet l'image Android d'origine dans `boot`.

### Les deux « états » de la tablette
La tablette est toujours dans l'un des deux. **Cela change comment l'ordinateur lui parle** :

| La tablette tourne sous… | L'installation (déploiement) se fait… | L'ordinateur lui parle par… |
|---|---|---|
| **Android** | **oui, uniquement dans cet état** | **`adb`** (câble USB, « débogage USB » activé) |
| **Linux** | non | **console série USB**, ou **SSH/Tailscale** (réseau), ou **clavier + écran** de la tablette |

> Retiens ça : **on déploie toujours depuis Android avec `adb`**. Une fois sous Linux, `adb` n'existe plus.

### Schéma
```
   TON ORDINATEUR (Mac / Linux / Windows)
        │
        │  câble USB  (port « OTG » de la tablette)
        ▼
   ┌───────────────── TABLETTE ──────────────────┐
   │  sous ANDROID  →  adb  (installer, sauvegarder)  │
   │  sous LINUX    →  console série (terminal root)  │
   │                   + réseau Wi-Fi : SSH/Tailscale │
   └──────────────────────────────────────────────┘
```

---

## 2. Ce qu'il te faut

**Matériel**
- La tablette, **chargée ou branchée à son alimentation** (un bon adaptateur : voir §13).
- Un **câble USB de données** (pas un câble « charge seulement »), de ton ordinateur au **port OTG** de la tablette
  (le port par lequel `adb` fonctionne).
- Environ **4 Go libres** sur l'ordinateur et **au moins 3 Go libres** sur la tablette (le script le vérifie).
- Une connexion Internet (téléchargement de l'image : environ 400 Mo).
- Une seule tablette branchée à la fois (elles ont toutes le même numéro de série `adb`).

**Logiciels sur l'ordinateur** (selon ton système, détails au §4) : `adb`, `zstd`, et pour macOS/Linux `git` et `shasum`.

---

## 3. Préparer la tablette (Android)

Étape à faire **une fois par tablette**, tablette allumée sous Android.

1. **Activer le mode développeur** : *Paramètres › À propos de la tablette* → touche **7 fois** « Numéro de build »
   (un message dit « vous êtes développeur »).
2. **Activer le débogage USB** : *Paramètres › Options pour les développeurs* → active **Débogage USB**.
3. Branche le câble USB (ordinateur ⇄ **port OTG** de la tablette).
4. Sur la tablette apparaît **« Autoriser le débogage USB ? »** : coche *Toujours autoriser* puis **OK**.
5. Vérifie sur l'ordinateur :
   ```bash
   adb devices
   ```
   Tu dois voir **une seule ligne** qui finit par `device` (pas `unauthorized`, pas vide).
   - `unauthorized` → regarde l'écran de la tablette et accepte la demande.
   - liste vide → autre câble, autre port de la tablette, autre port de l'ordinateur ; sous Windows, installe le pilote (§4c).
6. Vérifie le **root adb** (obligatoire) :
   ```bash
   adb root && adb shell id
   ```
   La réponse doit contenir `uid=0(root)`. Sur ces tablettes (build « userdebug ») c'est le cas.

---

## 4. Installer

Les trois méthodes font la même chose (`--default` est encore accepté, mais n'est plus nécessaire) et affichent les mêmes étapes (§4d). Récupère d'abord le projet :

```bash
git clone https://github.com/tsiresymila1/rk3288-aio-linux
cd rk3288-aio-linux
```
(ou sur GitHub : *Code › Download ZIP*, puis décompresse.)

### 4a. macOS
Installer les outils (une fois, avec [Homebrew](https://brew.sh)) :
```bash
brew install android-platform-tools zstd gh
gh auth login          # une fois, nécessaire pour --release
```
Déployer (tablette sous Android, une seule branchée) :
```bash
./scripts/deploy.sh --release v0.1.17
```
Remplace `v0.1.17` par la version voulue, ou `latest` pour la dernière. Version sans `gh` : télécharge à la main `boot-linux.img`,
`debian.img.zst` et `SHA256SUMS` depuis la page *Releases* du dépôt, mets-les dans un dossier `dist/`, puis :
```bash
./scripts/deploy.sh
```

### 4b. Linux
```bash
sudo apt install adb zstd git        # Debian / Ubuntu ; Fedora : sudo dnf install android-tools zstd git
```
Si `adb devices` ne voit pas la tablette : une règle `udev` est souvent nécessaire (`sudo apt install android-sdk-platform-tools-common`).
Ensuite, **comme sur macOS** : mets les 3 fichiers de la Release dans `dist/` (ou installe `gh` et utilise `--release`), puis
```bash
./scripts/deploy.sh
```
Si le script répond `shasum: command not found` : `sudo apt install libdigest-sha-perl`.

### 4c. Windows
Version `.cmd` (qui lance `deploy.ps1` en PowerShell), **expérimentale : jamais exécutée sur un vrai Windows**.

| Il te faut | Pour quoi | Comment |
|---|---|---|
| Windows 10 ou 11, 64 bits | | |
| Android *platform-tools* (`adb`) | parler à la tablette | `winget install Google.PlatformTools`, ou décompresser [platform-tools](https://developer.android.com/tools/releases/platform-tools) et ajouter le dossier au `PATH` |
| Pilote USB ADB | si `adb devices` est vide | [Google USB Driver](https://developer.android.com/studio/run/win-usb) (Gestionnaire de périphériques › Mettre à jour le pilote) |
| Le projet | | `git clone` (après `winget install Git.Git`) ou *Download ZIP* |

Rien d'autre : ni `gh`, ni Python, ni WSL. `zstd` est téléchargé tout seul dans `tools\` au premier lancement.
Ouvre un **nouveau** terminal dans le dossier du projet, puis :
```bat
adb devices
scripts\deploy.cmd --release v0.1.17 --dry-run
```
`--dry-run` télécharge, vérifie et contrôle la tablette **sans rien écrire**. Si tout passe, relance la même commande sans `--dry-run`.
Si tu ajoutes `--linux-in-recovery`, c'est l'ancien montage (Linux seulement par `adb reboot recovery`). Si le `.cmd` pose problème, l'alternative est WSL2 (Ubuntu) avec `deploy.sh`, avec l'USB relié à WSL via `usbipd-win`.

### 4d. Ce que le script fait, étape par étape (ce que tu vois s'afficher)
| Message affiché | Ce qui se passe |
|---|---|
| `downloading release …` | télécharge les 3 fichiers (sauf si déjà dans `dist/`) |
| `checksum … OK` | vérifie l'intégrité (`SHA256SUMS`) : **s'arrête** si un fichier est abîmé |
| `waiting for tablet (Android, adb)` | attend la tablette, active le root adb |
| `sanity checks` | vérifie que c'est bien le bon modèle (`rk30board`), les partitions, l'espace libre, et lit le **numéro de série eMMC** |
| `backing up original recovery` | **sauvegarde** la partition `recovery` d'origine dans `backups/<numéro eMMC>/` |
| `firmware from this tablet's Android` | copie le firmware Wi-Fi/Bluetooth **depuis la tablette** (non redistribué) |
| `pushing debian.img` | envoie le système (2 Go, **quelques minutes**) |
| `Linux in boot …, original Android boot image in recovery` | sauvegarde l'image `boot` d'origine (`backups/…/boot.img`) |
| `recovery (Android) written and verified` | écrit l'image Android d'origine dans `recovery`, la **relit** et compare |
| `boot (Linux) written and verified` | écrit Linux dans `boot`, le **relit** et compare |
| `OK. Linux starts by itself` | terminé |

**Garde précieusement le dossier `backups/`** : il contient les partitions d'origine de la tablette.

Puis redémarre la tablette (ou ajoute `--boot` à la commande pour que le script le fasse) :
```bash
adb reboot            # démarre Linux
```

> Un nouveau déploiement **remplace tout le système Linux** : le Wi-Fi enregistré et l'adresse du kiosque sont à refaire (§8).

---

## 5. Ce qui se passe sur la tablette, et ce que tu dois voir

Après `adb reboot` :
1. **1 à 2 minutes** de démarrage (écran noir ou logo). Au **tout premier démarrage**, le système agrandit son fichier
   pour utiliser l'espace libre (tout moins 4 Go réservés à Android) et donne un **nom unique** à la tablette :
   `kiosk-<numéro eMMC>`. C'est normal que ce soit plus long.
2. **Par défaut, la tablette démarre sur le bureau XFCE** (mode « desktop ») : une barre en haut avec le menu
   *Applications*, un terminal, et le clavier virtuel qui apparaît quand on touche un champ de texte.
3. Pour passer en **mode kiosque**, voir §7. Alors Chromium s'ouvre en plein écran sur la page définie dans `kiosk.conf`
   (par défaut la **page « DEVICE INTERFACE »** du bridge : boutons de test, *Available Printers*, puis *Port série*).

**La page par défaut (`http://127.0.0.1:9100/`)** contient :
- des boutons de test (*Verify*, *Get Printers*…) ; seuls les boutons **imprimantes** et **série** fonctionnent (caméra,
  photo, fichier : **pas implémentés**) ;
- *Available Printers* : la liste des imprimantes détectées, qui se met à jour toute seule quand on branche/débranche ;
- *Port série* : choix du port et de la vitesse, bouton **Connecter**, envoi de texte ou d'octets, et affichage en direct
  de ce qui arrive.

---

## 6. Se connecter à la tablette : les 3 types de connexion

| Connexion | Quand | Ce que tu obtiens |
|---|---|---|
| **ADB** (câble USB) | tablette sous **Android**, débogage USB activé | `adb shell`, installer, sauvegarder/restaurer |
| **Console série USB** (même câble, port OTG) | tablette sous **Linux** | un terminal **root**, sans mot de passe, sans réseau |
| **SSH via Tailscale** (réseau) | tablette sous Linux, Wi-Fi, accès à distance activé (§10) | un terminal à distance |

Sur la tablette elle-même, il y a aussi : le **terminal XFCE** (mode bureau, avec un clavier branché ou le clavier virtuel).

### Console série USB (tablette sous Linux)
Le câble USB du port OTG fait apparaître un port série sur l'ordinateur. Vitesse **115200**.
- **macOS** : `ls /dev/cu.usbmodem*` puis
  ```bash
  screen /dev/cu.usbmodem21201 115200      # remplace par le nom affiché
  ```
  Appuie sur **Entrée**. Tu es `root`. **Quitter** : `Ctrl+A` puis `K` puis `y`. Ne ferme pas simplement la fenêtre : `screen` resterait
  ouvert et bloquerait le port.
- **Linux** : `ls /dev/ttyACM*` puis `screen /dev/ttyACM0 115200` (ton utilisateur doit être dans le groupe `dialout`).
- **Windows** : Gestionnaire de périphériques › *Ports (COM et LPT)* › note le numéro `COMx`, puis PuTTY › *Serial*, ligne
  `COMx`, vitesse `115200` (non testé sur Windows).

> **Sécurité** : cette console ouvre un **root sans mot de passe**. Quiconque touche le port USB de la tablette en a le contrôle.

### Sous Linux, le mot de passe
`root` et `kiosk` n'ont **aucun mot de passe** (comptes verrouillés). `kiosk` a `sudo` **sans** mot de passe. Pour SSH classique,
il faut définir un mot de passe ou une clé ; la méthode recommandée est Tailscale (§10).

---

## 7. Changer de mode : bureau ⇄ kiosque, Linux ⇄ Android

### 7.1 Bureau (XFCE) ⇄ kiosque (Chromium plein écran) — sous Linux
Dans un terminal **de la tablette** (XFCE), en console série, ou en SSH :
```bash
sudo mode status               # mode par défaut et service actif
sudo mode kiosk                # au PROCHAIN démarrage : kiosque
sudo mode kiosk --now          # kiosque MAINTENANT (la session XFCE se ferme)
sudo mode desktop --now        # retour au bureau MAINTENANT
```
(Dans la console série, tu es déjà root : enlève `sudo`.) Sans `--now`, le changement ne vaut qu'au prochain démarrage.

**Par un simple clic (sans terminal)**
- **Du kiosque vers le bureau** : sur la page du bridge (`http://127.0.0.1:9100/`, celle du kiosque par défaut), tout en bas, la section
  **« Mode d'affichage »** indique le mode actuel et propose **« Passer en mode bureau »**. Après confirmation, l'écran se relance.
- **Du bureau vers le kiosque** : sur le bureau XFCE, double-clique l'icône **« Mode kiosque »** (aussi dans le menu *Applications › Système*).
  La même page, ouverte dans un navigateur du bureau à l'adresse `http://127.0.0.1:9100/`, a le même bouton (ouverture non testée).
- Le choix **reste après un redémarrage** (c'est le mode par défaut qui change, comme avec `mode … --now`).
- Sécurité : seule la page du bridge elle-même peut demander ce changement ; un site distant affiché dans le kiosque ne le peut pas.

> En mode kiosque il n'y a **pas de terminal à l'écran** : utilise la console série ou SSH (§6), ou repasse en bureau.
> Pour **relancer** le kiosque sans changer de mode : `sudo systemctl restart kiosk`.

### 7.2 Linux ⇄ Android
| Tu veux… | Comment |
|---|---|
| **Linux** (cas normal) | la tablette démarre sous Linux toute seule : `reboot` suffit |
| **Android, depuis Linux** | sur la tablette (console série ou terminal) : `android-boot` (affiche le plan) puis `android-boot --yes`, puis `reboot`. Cela remet l'image Android d'origine dans `boot`. |
| **Android, depuis Android** | `adb reboot recovery` démarre Android **depuis la partition `recovery`**, sans rien réécrire : `boot` reste Linux. |
| **Redéployer une nouvelle version** | il faut être sous Android avec `adb` (§3) : fais `android-boot --yes` puis `reboot`, puis `deploy.sh` |
| **Rebasculer sur Linux après `android-boot`** | depuis Android : `./scripts/deploy.sh --dist ./dist --no-rootfs` (réécrit seulement `boot` et `recovery`, sans renvoyer les 2 Go de système) puis `adb reboot` |

`android-boot --yes` utilise la copie d'`boot.img` d'origine gardée sur la tablette (`/data/linux/android-boot.img`), **relit pour vérifier**,
et te dit de redémarrer. Tant que `boot` contient Android, **`adb reboot recovery` ne lance plus Linux** (la partition `recovery` contient
Android) : pour revenir à Linux, utilise la ligne `--no-rootfs` ci-dessus.

---

## 8. Régler le kiosque (adresse du site, Wi-Fi)

### Adresse affichée par le kiosque
Fichier `/etc/kiosk/kiosk.conf`, une ligne `URL=…` :
```bash
echo 'URL=https://ton-site.example' | sudo tee /etc/kiosk/kiosk.conf
sudo systemctl restart printer-bridge kiosk
```
Le bridge ne lit ce fichier qu'à son démarrage (c'est pour ça qu'on le redémarre aussi) : seule l'origine de cette adresse
(et celles de `BRIDGE_ORIGINS`, §9) a le droit d'utiliser les imprimantes et le port série. Par défaut : `http://127.0.0.1:9100/`.

### Wi-Fi
- **Mode bureau** : icône réseau en haut à droite, choisir le réseau, mot de passe.
- **Terminal** : `nmcli device wifi list` puis
  ```bash
  sudo nmcli device wifi connect "NOM_DU_WIFI" password "MOT_DE_PASSE"
  ```
Le réseau est mémorisé et se reconnecte seul, y compris en mode kiosque. Un **redéploiement l'efface** (le système est remplacé).

---

## 9. Imprimantes et port série (le bridge)

Le service **printer-bridge** tourne sur la tablette (`127.0.0.1:9100`, **uniquement en local**). Une extension Chromium donne à
la page web la même API JavaScript que l'application Flutter d'origine.

### Imprimantes
```js
WebThermalPrinter.getPrinters();                        // USB et Bluetooth déjà appairé
WebThermalPrinter.print(adresse, JSON.stringify(doc));  // ESC/POS ; printNetwork(host, port, doc) pour le réseau TCP
```
- Les imprimantes USB sont détectées **toutes seules** (la liste se met à jour en direct).
- **Bluetooth** : appairer une fois avec `bluetoothctl` (le bridge ne scanne pas).
- Si l'imprimante disparaît un instant (voir §13), le bridge la garde affichée 8 s et **réessaie l'impression pendant 20 s**,
  sans jamais imprimer deux fois le même ticket.

### Port série (kiosque à billets)
Branché en **USB** (adaptateur USB-série ou appareil USB-série). Les pilotes FTDI, CP210x, CH340, PL2303 et CDC-ACM sont inclus.
```js
WebSerial.list();                                        // ["/dev/ttyUSB0", ...]
WebSerial.write("COMMANDE\r\n", { baud: 9600 });         // texte ou octets ; 8N1, sans contrôle de flux
var stop = WebSerial.listen(function (octets, texte) { /* données reçues */ },
                            { baud: 9600 },
                            function (etat) { /* {open:true, port} ou {open:false, error} */ });
```
Sans `port` précisé : `/dev/kiosque` s'il existe, sinon le premier `ttyUSB*` / `ttyACM*`. La réception se rouvre toute seule
après un débranchement. Pour un **nom fixe** : repère les identifiants de l'adaptateur (`lsusb` n'est pas installé :
`cat /sys/bus/usb/devices/*/idVendor`), puis décommente et complète la ligne dans `/etc/udev/rules.d/90-kiosk-serial.rules`.
Pour essayer sans écrire de code : page **`http://127.0.0.1:9100/serial`** (ou section *Port série* de la page par défaut).

Origines supplémentaires autorisées : `BRIDGE_ORIGINS=https://autre.exemple` dans `/etc/default/printer-bridge`.
Dépannage : `systemctl status printer-bridge`, `journalctl -u printer-bridge -n 30`.

---

## 10. Accès à distance (Tailscale)

Permet d'ouvrir un terminal sur la tablette **depuis n'importe où**, sans rien ouvrir sur le routeur du client
(la tablette se connecte *vers* ton réseau privé Tailscale). **Terminal seulement** (pas de partage d'écran).

1. Sur ton ordinateur : installe Tailscale et connecte-toi à ton compte.
2. Sur la tablette (Wi-Fi + Internet), dans un terminal : `sudo remote-access`
3. Un **lien** s'affiche : ouvre-le sur ton ordinateur, connecté à ton compte Tailscale, et **approuve** la tablette. Une seule fois.
4. Depuis ton ordinateur : `ssh kiosk@kiosk-<numéro eMMC>` (nom visible avec `tailscale status`).

`sudo remote-access status` montre l'état, `sudo remote-access off` quitte le réseau. **Rien n'est rejoint tant que tu n'as pas lancé la commande.**

> **Sécurité** : quiconque peut se connecter en SSH devient **root** (`kiosk` a `sudo` sans mot de passe). Garde ton réseau Tailscale
> privé et limite l'accès SSH à ton compte dans les règles d'accès Tailscale. **Non testé de bout en bout** au moment de l'écriture.

---

## 11. Revenir en arrière, restaurer

- **Remettre Android** : voir §7.2 (`android-boot --yes` puis `reboot`).
- **Retirer Linux complètement** (remettre `boot` et la vraie partition `recovery` d'origine), depuis une tablette qui démarre sous Android,
  avec `adb` :
  ```bash
  ./scripts/restore.sh <numéro eMMC>       # le numéro est le nom du dossier dans backups/
  ```
  Il revérifie les sauvegardes (`recovery.img` et `boot.img` d'origine), les réécrit et les relit.
  Il n'existe **pas encore de version Windows** de `restore.sh`.
- **La tablette ne démarre plus du tout** : les sauvegardes de `backups/` permettent de réécrire les partitions en mode
  « Loader » Rockchip (outil `rkdeveloptool`). Cette procédure n'est **pas détaillée ici** ; ne jette jamais le dossier `backups/`.

---

## 12. Problèmes fréquents

| Symptôme | Cause probable et remède |
|---|---|
| `adb devices` est vide | mauvais port (il faut le port **OTG**), câble sans données, débogage USB coupé (§3), pilote manquant sous Windows |
| `unauthorized` | accepte la demande sur l'écran de la tablette (*toujours autoriser*) |
| `several adb devices connected` | une seule tablette, et débranche les téléphones ; ou `ANDROID_SERIAL=<série>` (macOS/Linux), `set ANDROID_SERIAL=<série>` (Windows) |
| `no adb root` | le build de la tablette ne donne pas root : ce modèle de tablette n'est pas supporté tel quel |
| `unexpected hardware` / `recovery is …, expected …` | ce n'est pas le bon modèle : **le script refuse volontairement** d'écrire |
| `not enough free space on /data` | libère de la place sous Android (il faut environ 3 Go) |
| `checksum mismatch` | téléchargement incomplet (réseau lent ou coupé) : supprime les fichiers de `dist/` et recommence |
| La tablette reste noire après le redémarrage | attends 2 minutes (premier démarrage) ; sinon voir §11 |
| Plus de console série (`screen` ouvert ailleurs) | `lsof /dev/cu.usbmodem*`, ferme l'ancien `screen` |
| `mode: command not found` | utilise `sudo /usr/local/sbin/mode …` |
| Le Wi-Fi a disparu | `sudo ip link set wlan0 up && sudo nmcli device connect wlan0` |
| La page du kiosque dit « bridge injoignable » | `sudo systemctl restart printer-bridge kiosk` ; vérifie que l'adresse de `kiosk.conf` est bien celle de la page |
| Pas de son | le codec interne est instable : brancher une **carte son USB** (elle devient la sortie automatiquement) |
| Clavier ou imprimante qui disparaît par moments | voir §13 (hub USB de la carte, alimentation) |

---

## 13. Limites connues, état de validation

**Testé sur du matériel :** noyau, écran, tactile, Wi-Fi, Bluetooth (chargement du firmware), démarrage, imprimante USB ESC/POS
(liste, impression), console série USB (avec un port **simulé**), déploiement `deploy.sh` depuis **macOS** sur **2 tablettes**.

**Montage `boot` = Linux / `recovery` = Android :** validé sur une tablette (démarrage normal → Linux ; `adb reboot recovery` depuis
Android → Android ; cycle `android-boot` puis `deploy.sh --no-rootfs` → Linux). Depuis Linux, le chargeur **ignore** une consigne
`boot-recovery` écrite dans `misc` (essayé) : il n'y a donc pas de « redémarrer en recovery » sous Linux.

**Pas encore validé :** le **kiosque à billets réel** (port série) ; `deploy.cmd`/`deploy.ps1` sur un vrai **Windows** (et sa dernière version avec le nouveau montage n'a pas été exécutée du tout) ; Tailscale ;
suspension/reprise ; stabilité sur de longues durées ; caméra, photo et fichiers dans la page.

**Limites matérielles :**
- **Hub USB de la carte** : sur certaines tablettes il coupe ses ports en boucle (`disabled by hub (EMI?)` dans `dmesg`), **aussi sous
  Android**. C'est lié à l'alimentation 5 V : l'image **plafonne le rétroéclairage à environ 40 %**, ce qui réduit fortement le
  problème. Il peut en rester ; les ordres d'impression sont réessayés. Un **bon adaptateur secteur** aide.
- **Claviers** : un clavier simple (par ex. Logitech) tient ; un clavier gourmand/rétroéclairé a disparu du bus en quelques minutes.
  En cas de doute, essaie un autre clavier ou un hub USB alimenté.
- **Audio interne (ES8323)** : instable, le bus I²C se bloque au démarrage/arrêt d'un flux. Utiliser une carte son USB.
- Seule la **console série USB** donne un accès sans réseau ; elle est volontairement sans mot de passe (accès physique).

---

## 14. Pour les développeurs : fonctionnement et construction

### Matériel
| | |
|---|---|
| SoC | Rockchip RK3288, 2 Go de RAM |
| Écran | LVDS 1366×768, rétroéclairage PWM (plafonné ~40 %) |
| GPU | Mali-T764 (Panfrost) |
| Tactile | USB HID « WingCool » (27C6:0818) et I²C ILI2511 |
| Wi-Fi / Bluetooth | AP6212 (BCM43438), SDIO/UART ; firmware pris sur chaque tablette |
| PMIC | ACT8846 + SYR827/828, RTC HYM8563 |
| Audio | ES8323 (instable, voir §13) |

### Comment ça démarre
Le chargeur du fabricant ne lance que des images Android dont l'en-tête contient une empreinte SHA-1 qu'il calcule lui-même
(noyau, ramdisk, second, puis tags_addr, page_size, hdr[40:48], name, cmdline : voir `scripts/mkboot.py`). `mkboot.py` fabrique
une telle image à partir d'un `zImage`, d'un dtb et d'un initramfs. L'initramfs lit le bloc de paramètres Rockchip (LBA 0x2000) pour
retrouver `userdata` sur n'importe quelle tablette de la famille (les décalages diffèrent), monte en boucle
`/data/linux/debian.img` et fait `switch_root` vers Debian.

### Construction (GitHub Actions)
Chaque push sur `main` construit `boot-linux.img` et `debian.img.zst` ; un **tag `v*`** les publie en *Release* (jusqu'à ~15 min).
Build local : `scripts/build-kernel.sh`, `rootfs/build-rootfs.sh <dossier>` (root, `qemu-user-static`), `scripts/assemble.sh`.
Le service d'impression vient du dépôt
[printer-bridge](https://github.com/tsiresymila1/printer-bridge) : `.github/workflows/build.yml` fixe sa version (`gh release download vX.Y.Z`).
**Ordre à respecter** : publier d'abord le bridge, puis taguer l'image (sinon le build échoue : *release not found*).

### Stockage
L'image Debian est un fichier creux sur `userdata`. `grow-rootfs` l'agrandit au démarrage à tout l'espace libre moins une marge de
4 Gio pour Android (jamais de réduction, jamais de repartitionnement).

### Fichiers utiles
| Fichier | Rôle |
|---|---|
| `scripts/deploy.sh`, `deploy.cmd`/`deploy.ps1` | installation (macOS/Linux, Windows) |
| `scripts/restore.sh` | restauration des partitions sauvegardées |
| `rootfs/overlay/usr/local/sbin/mode` | bureau ⇄ kiosque |
| `rootfs/overlay/usr/local/sbin/android-boot` | remet Android en démarrage par défaut |
| `rootfs/overlay/usr/local/sbin/remote-access` | accès Tailscale |
| `dts/rk3288-aio.dts` | arbre de périphériques (dont le plafond de rétroéclairage) |
| `kernel/aio.config` | options du noyau ; `kernel/patches/` : correctifs |
