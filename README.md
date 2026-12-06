# Réseau de datacenter : migration L2 étendu + STP vers fabrique leaf-spine VXLAN / BGP EVPN

**Projet 7 · RT3 · Groupe 12, année 2026–2027**

**Équipe :** Amine Marzouki, Asma Fersi, Elyes Nouira, Ilyes Zouari, Mohamed Youssef,
Omar El Ghazi, Wassim Harrabi, Yassine Ben Ameur

**Dépôt :** https://github.com/Wassim-1/L2-STP-to-leaf-spine-VXLAN-BGP-EVPN


## Présentation

Ce projet est le laboratoire que nous avons construit pour mesurer la migration d'un
réseau de datacenter. L'architecture A reproduit l'existant : trois niveaux cœur /
agrégation / accès, VLAN étendus et STP. L'architecture B est la cible : une fabrique
leaf-spine avec un underlay eBGP et ECMP, un overlay VXLAN piloté par BGP EVPN, une
passerelle anycast, un VRF par locataire (L3VNI) et BFD. Les deux architectures
hébergent les mêmes huit serveurs de deux locataires, avec les mêmes adresses, et leurs
liens sont bridés au même débit de 1 Gbit/s. Tout tourne dans des conteneurs Docker
déployés par Containerlab sur une seule machine.

Ce guide explique comment installer le laboratoire, vérifier que la fabrique fonctionne,
la tester en direct, lancer la démonstration d'une panne sans interruption, puis
reproduire les mesures du rapport. Comptez environ 15 minutes pour une première
installation, dont 5 minutes de téléchargement des images, puis 1 minute pour la
démonstration.

Les commandes sont à taper dans un terminal, depuis le dossier du projet, sauf
indication contraire.


## Les deux architectures

Les deux labs tournent sous Containerlab : chaque commutateur, routeur ou serveur est un conteneur Linux.

### A : trois niveaux, L2 + STP

```
          core1 ──── core2            racine STP : core1 (4096), secours : core2 (8192)
           │  ╲      ╱  │
          agg1 ────── agg2            passerelles des VLAN, un VRF par locataire
         ╱ │  ╲    ╱  │ ╲
     acc1 acc2  acc3  acc4            chaque accès est relié aux deux agg
      │ │  │ │   │ │   │ │
     h11 h21 ...          h24          8 serveurs, 2 par accès
```

- 8 commutateurs = ponts Linux avec STP et VLAN (10, 11, 20, 21) en trunk sur les 13 liens inter-commutateurs.
- STP bloque 6 liens sur 13 pour couper les boucles.

### B : leaf-spine VXLAN / BGP EVPN

```
        spine1 (AS 65000)   spine2 (AS 65000)        routage IP uniquement
          │ │ │ │             │ │ │ │
        leaf1   leaf2   leaf3   leaf4                AS 65001 à 65004, VTEP
         │ │     │ │     │ │     │ │
        h11 h21 h12 h22 h13 h23 h14 h24              les mêmes serveurs qu'en A
```

- spines et leaf = conteneurs FRRouting (zebra, bgpd, bfdd).
- Chaque leaf est relié aux deux spines : 8 liens, tous actifs grâce à ECMP.
- Les leaf portent les VXLAN, les VRF et la passerelle anycast ; les spines ne voient que de l'IP.

## Plan d'adressage

Le détail est dans `conception.pdf`, sections 4.1 à 4.4.

**Serveurs** (identiques en A et en B, exigence EF5) :

| Conteneur | Serveur | Locataire | Segment | IP | A | B |
|---|---|---|---|---|---|---|
| client1 | h11 | 1 | 1a (VLAN 10) | 192.168.10.11 | acc1 | leaf1 |
| client3 | h12 | 1 | 1a (VLAN 10) | 192.168.10.12 | acc2 | leaf2 |
| client5 | h13 | 1 | 1b (VLAN 11) | 192.168.11.13 | acc3 | leaf3 |
| client7 | h14 | 1 | 1b (VLAN 11) | 192.168.11.14 | acc4 | leaf4 |
| client2 | h21 | 2 | 2a (VLAN 20) | 192.168.20.21 | acc1 | leaf1 |
| client4 | h22 | 2 | 2a (VLAN 20) | 192.168.20.22 | acc2 | leaf2 |
| client6 | h23 | 2 | 2b (VLAN 21) | 192.168.21.23 | acc3 | leaf3 |
| client8 | h24 | 2 | 2b (VLAN 21) | 192.168.21.24 | acc4 | leaf4 |

Chaque serveur passe par la passerelle `.1` de son sous-réseau pour joindre les autres sous-réseaux ; `eth0` reste le réseau de gestion de Containerlab.

**Overlay de B** :

| Locataire | VRF | L3VNI | Segments (VLAN → L2VNI) |
|---|---|---|---|
| 1 | VRF-T1 | 50001 | 10 → 10010, 11 → 10011 |
| 2 | VRF-T2 | 50002 | 20 → 10020, 21 → 10021 |

Passerelle anycast `.1` avec la MAC `02:00:00:00:00:01` sur tous les leaf. Route targets `65000:<VNI>`.

**Underlay de B** : loopbacks `10.0.0.1-2` (spines) et `10.0.0.11-14` (leaf), liens /31 `10.1.1.0/24` (spine1) et `10.1.2.0/24` (spine2), MTU 9000.


## 1. Ce qu'il faut

- Un PC sous Linux x86-64 : Arch Linux ou Ubuntu 22.04 / 24.04.
  Sous Windows, Docker Desktop avec Git Bash convient aussi pour l'architecture B
  (voir la section 2).
- 4 cœurs, 8 Go de RAM et 10 Go de disque libre au minimum.
- Docker, Containerlab et git.
- Les modules noyau `bridge`, `8021q`, `vxlan` et `vrf`.
- Un accès à Internet pour télécharger les images. Les mesures, elles, se font hors
  ligne.
- Facultatif : un navigateur pour Grafana.


## 2. Installer Docker, Containerlab et les outils

### Arch Linux

```bash
sudo pacman -S --needed docker git curl
sudo systemctl enable --now docker
sudo usermod -aG docker $USER
bash -c "$(curl -sL https://get.containerlab.dev)"
```

### Ubuntu 22.04 / 24.04

```bash
sudo apt update
sudo apt install -y docker.io git curl
sudo usermod -aG docker $USER
bash -c "$(curl -sL https://get.containerlab.dev)"
```

Après `usermod`, fermez la session et reconnectez-vous pour que le groupe docker soit
pris en compte. Selon l'installation, les commandes `containerlab` demandent `sudo`.

### Windows (Docker Desktop + Git Bash)

Containerlab n'existe pas pour Windows : on le lance dans un conteneur. Installez
Docker Desktop (Settings → Resources : au moins 6 Go de mémoire) et Git for Windows.
Toutes les commandes qui suivent se tapent dans Git Bash, pas dans PowerShell. Une fois
le dépôt cloné (section 3), collez ce bloc dans chaque nouvelle fenêtre Git Bash,
depuis la racine du dépôt :

```bash
export MSYS_NO_PATHCONV=1
clab() {
  local H=/run/desktop/mnt/host/$(pwd -W | sed -E 's|^([A-Za-z]):|\L\1|')
  docker run --rm --privileged --network host --pid host \
    -v /var/run/docker.sock:/var/run/docker.sock -v /var/run/netns:/var/run/netns \
    -v /var/lib/docker/containers:/var/lib/docker/containers \
    -v "$(pwd -W):$H" -w "$H" ghcr.io/srl-labs/clab containerlab "$@"
}
```

Sous Windows, remplacez ensuite `containerlab` par `clab` dans toutes les commandes. Cette
méthode a été testée pour l'architecture B.

### Vérification, quel que soit le système

```bash
docker run --rm hello-world
containerlab version
sudo modprobe -a bridge 8021q vxlan vrf && echo modules-ok
```

La dernière commande doit afficher `modules-ok` (sous Windows, elle est inutile : les
modules sont dans la machine virtuelle de Docker Desktop). Sans ces modules, les ponts,
les VLAN, les tunnels VXLAN et les VRF ne peuvent pas être créés.


## 3. Récupérer le projet

Le dépôt est public. Sous Windows, clonez-le dans un chemin sans espace, par exemple
`C:\lab` :

```bash
git clone https://github.com/Wassim-1/L2-STP-to-leaf-spine-VXLAN-BGP-EVPN.git
cd L2-STP-to-leaf-spine-VXLAN-BGP-EVPN
git switch main
```


## 4. Télécharger les images

Aucune compilation n'est nécessaire : les commutateurs de A et les serveurs utilisent
l'image `network-multitool` (ponts Linux, iperf3, tcpdump), les spines et les leaf de B
l'image FRRouting 10.2.1 (zebra, bgpd, bfdd).

```bash
docker pull quay.io/frrouting/frr:10.2.1
docker pull ghcr.io/srl-labs/network-multitool:latest
```

Sous Windows, ajoutez l'image de Containerlab :

```bash
docker pull ghcr.io/srl-labs/clab:latest
```

Les trois téléchargements prennent environ 5 minutes. La configuration FRR de chaque
spine et de chaque leaf est déjà dans `configs/` et sera montée au démarrage.


## 5. Démarrer et vérifier la fabrique

```bash
containerlab deploy -t leaf_spine.clab.yml
bash leaf_spine.sh
bash scripts/verif_evpn.sh
```

`containerlab deploy` affiche un tableau de 14 conteneurs « running » : spine1, spine2,
leaf1 à leaf4 et les serveurs client1 à client8, tous préfixés par `clab-dc-ls-`.

`leaf_spine.sh` crée ce que FRR ne crée pas : la MTU de 9000 octets de l'underlay, les
ponts, les tunnels VXLAN, les VRF, les passerelles anycast et les adresses des serveurs.
Il dure 3 à 4 minutes sous Windows, moins sous Linux. Il faut le relancer
après chaque nouveau déploiement.

`verif_evpn.sh` contrôle l'underlay (sessions eBGP, BFD, ECMP), la connectivité dans un
même sous-réseau (L2VNI) et entre sous-réseaux (L3VNI), l'isolation des deux
locataires, le passage d'un paquet de 1 500 octets et la présence des routes EVPN de
type 5 sur chaque leaf. La dernière ligne doit être « tests OK : 15 / 15 ».

Les deux architectures utilisent les mêmes serveurs : ne déployez qu'un lab à la fois.


## 6. Premier test : ECMP, VXLAN et isolation des locataires

Ce test d'une minute montre ce que la fabrique apporte, sans lancer de mesure. On
regarde d'abord les chemins de leaf1 vers leaf4, puis on fait parler les serveurs :

```bash
docker exec clab-dc-ls-leaf1 ip route show 10.0.0.14

docker exec clab-dc-ls-client1 ping -c 3 192.168.10.12
docker exec clab-dc-ls-client1 ping -c 3 192.168.11.14
docker exec clab-dc-ls-client1 ping -c 3 -W 1 192.168.20.21
docker exec clab-dc-ls-client1 ping -M do -s 1472 -c 3 192.168.11.14
```

La première commande affiche deux lignes nexthop, l'une via 10.1.1.0 dev eth1 (spine1),
l'autre via 10.1.2.0 dev eth2 (spine2) : les deux liens montants servent en même temps.
On obtient ensuite 0 % de perte de h11 vers h12 (même sous-réseau, transporté dans le
L2VNI 10010), 0 % de h11 vers h14 (autre sous-réseau, routé dans le L3VNI 50001), 100 %
de h11 vers h21 (l'autre locataire, isolé par son VRF) et 0 % pour le paquet de
1 500 octets non fragmentable : la MTU de 9000 absorbe les 50 octets d'en-tête VXLAN.
Copiez chaque commande sur une seule ligne.


## 7. Lancer la démonstration d'une panne

La démonstration S8 fait circuler du trafic réel sur les deux locataires : une
application TCP de h11 vers h14 (4 flux de 100 Mbit/s) et 5 flux de ping à 100 paquets
par seconde, en L2VNI et en L3VNI. À t = 10 s, spine1 tombe en panne silencieuse : ses
interfaces restent allumées mais il ne transmet plus rien, une panne que seul BFD peut
détecter. Il revient à t = 30 s, et le script s'arrête à t = 50 s.

```bash
bash scripts/demo_s8.sh
```

Une ligne s'affiche chaque seconde : sessions BGP de leaf1 (2 / 2 puis 1 / 2), nombre
de chemins ECMP vers leaf4, débit TCP et réponses par seconde de chaque flux de ping.
Le script se termine sur un bilan : 3 ou 4 flux sur 5 sont touchés (ceux qui
passaient par spine1), pendant 0,3 à 0,4 s, le débit TCP reste proche de 400 Mbit/s,
puis le verdict en vert « panne absorbée sans interruption notable ».

Pour le contraste, la même panne sans BFD :

```bash
BFD=off bash scripts/demo_s8.sh
```

Les colonnes de ping tombent à 0 pendant environ 7 s : BGP attend son hold timer de
9 s. D'autres pannes sont disponibles : `PANNE=lien` (seul le lien leaf1–spine1 devient
silencieux) et `PANNE=franche` (spine1 coupe ses quatre interfaces). Ctrl+C arrête
proprement le script : la panne est retirée et BFD est réactivé. Les résultats sont
enregistrés dans `mesures/demo_<date>_<heure>/`.


## 8. Lire les résultats

Chaque script écrit dans un nouveau dossier horodaté :

```bash
ls mesures/
column -t -s, mesures/pannes_*/resume.csv
```

Le dossier `mesures/` contient les fichiers CSV de synthèse (`debit.csv`, `liens.csv`,
`convergence.csv`, `mac.csv`, `mobilite.csv`, `pannes.csv`, `resume.csv`) et, à côté, les sorties
brutes d'iperf3, de ping et de bridge fdb. Les mesures du rapport sont déjà versionnées
et donnent la comparaison finale :

| Indicateur                              | A : 3 niveaux + STP   | B : leaf-spine EVPN          |
|-----------------------------------------|-----------------------|------------------------------|
| Liens inter-commutateurs actifs         | 7 sur 13              | 8 sur 8                      |
| Débit entre deux serveurs, 4 flux       | 956 Mbit/s            | 1,85 Gbit/s                  |
| Coupure à la panne d'un lien            | 30,3 à 30,9 s         | 0,12 à 0,14 s                |
| Coupure au rétablissement de ce lien    | 29,0 à 30,8 s         | 0                            |
| Panne silencieuse d'un spine            | —                     | 0,09 à 0,93 s avec BFD       |
| MAC apprises sur le cœur / les spines   | 6                     | 0                            |
| Mobilité d'un serveur                   | —                     | 0,13 s, IP et passerelle gardées |
| Tempête de diffusion                    | 100 % de perte        | —                            |

La synthèse et la démonstration sont dans `S8-Rapport-Demo/rapport_S8.md`.

### Détail des mesures

#### A : référence (S3, S4)

| Indicateur | Valeur |
|---|---|
| Liens bloqués par STP | 6 sur 13 |
| Liens traversés par un flux acc1 → acc4 | 2 sur 13 (acc1–agg1, agg1–acc4 ; cœurs inutilisés) |
| Débit acc1 → acc4, 1 flux / 4 flux | 957 / 956 Mbit/s |
| Coupure à la panne du lien actif de acc1 | 30,4 / 30,3 / 30,9 s |
| Coupure au rétablissement de ce lien | 29,0 / 30,5 / 30,8 s |
| Tempête (STP coupé) : paquets/s sur un lien du cœur | ~27 500 |
| Tempête : CPU de l'hôte en traitement de paquets (softirq) | 6,3 % (≈ 1 cœur sur 16) |
| Tempête : perte ping / débit iperf | 70 à 100 % / 0 |
| Tempête : ports où la MAC de h11 est vue sur core1 | 3 (table MAC instable) |

Les deux coupures valent 2 × forward delay (2 × 15 s) : en STP 802.1D, le port qui prend le relais passe par les états listening puis learning avant de transmettre. Rebrancher le lien coupe donc aussi le trafic.

#### B : vérification (S5)

| Exigence | Test | Résultat |
|---|---|---|
| Underlay | 2 sessions eBGP + BFD par leaf, 2 next-hops vers chaque loopback | OK (ECMP) |
| EF1 | h11→h12, h21→h22, h13→h14 (même sous-réseau, leaf différents, L2VNI) | 0 % de perte |
| EF3 | h11→h13, h12→h14, h21→h24 (sous-réseaux différents, L3VNI) | 0 % de perte |
| EF2 | h11→h21, h11→h23, h22→h12 (locataires différents) | 100 % de perte : isolés |
| ENF5 | paquet de 1500 o non fragmentable, en L2VNI et en L3VNI | 0 % de perte |
| EF3 | chaque leaf reçoit les 16 routes type 5 | OK sur les 4 leaf |

Vu de leaf1 : 16 routes type 2 (MAC et MAC+IP des 8 serveurs), 16 type 3 (4 VTEP × 4 L2VNI), 16 type 5 (4 leaf × 2 VRF × 2 sous-réseaux). Le routage entre sous-réseaux est symétrique : un paquet de h11 vers h13 est routé sur leaf1, transporté dans le L3VNI 50001, puis routé de nouveau sur leaf3.

#### B : mobilité (S6, EF4)

h11 passe de leaf1 à leaf3 par un second câble, puis revient, en gardant sa MAC et son IP.

| Étape | VTEP qui annonce h11 | Séquence MAC mobility | Passerelle vue par h11 |
|---|---|---|---|
| h11 sur leaf1 | 10.0.0.11 | 0 | 02:00:00:00:00:01 |
| h11 déplacé sur leaf3 | 10.0.0.13 | 1 | 02:00:00:00:00:01 |
| h11 revenu sur leaf1 | 10.0.0.11 | 2 | 02:00:00:00:00:01 |

Coupure de 0,13 s pour h12 (même sous-réseau), 0 pour h13 (routé), dans les deux sens.

#### B : pannes (S6)

Chaque panne dure 15 s, 3 essais par scénario, 5 flux mesurés en même temps. ECMP les répartit sur des chemins différents : un flux qui ne passe pas par l'élément en panne ne voit rien.

| Scénario | BFD | Flux touchés | Coupure | Au rétablissement |
|---|---|---|---|---|
| Lien leaf1–spine1 coupé (interface down) | oui | 6 / 15 | 0,12 à 0,14 s | 0 |
| Lien leaf1–spine1 silencieux (reste up, ne transmet plus) | oui | 8 / 15 | 0,09 à 0,65 s | 0 |
| idem | **non** | 9 / 15 | 6,7 à 9,1 s | 0 |
| spine1 entièrement silencieux | oui | 11 / 15 | 0,09 à 0,93 s | 0 |
| idem | **non** | 12 / 15 | 6,0 à 9,5 s | 0 |
| leaf4 silencieux : flux des autres leaf | oui | 0 / 9 | 0 | 0 |
| leaf4 silencieux : serveurs de leaf4 | oui | 6 / 6 | 17,4 à 18,3 s (15 s de panne + 2,4 à 3,3 s de reconvergence) | — |

- BFD (100 ms × 3) détecte une panne invisible pour l'interface en ~0,3 s : la coupure reste sous la seconde, contre 6 à 9,5 s sans BFD (hold timer BGP de 9 s).
- La panne de spine est provoquée lien par lien, en ~0,1 s par commande : elle s'installe sur près d'une seconde, d'où la dispersion des valeurs.
- Rétablir un lien ou un spine ne coupe rien : la session BGP revient et ECMP rajoute le chemin.

#### Méthode de mesure

- Coupures : pings horodatés (`ping -D`), 100 par seconde en B et 5 par seconde en A. Une coupure est l'écart entre deux réponses consécutives (plus de 50 ms en B, plus de 0,5 s en A). Compter les pings perdus et les multiplier par l'intervalle sous-estime les coupures, car ping ne tient pas son rythme dans un conteneur ; la durée est bornée par `timeout`, car `ping -w` s'arrête à la première erreur ICMP.
- Débit : `iperf3` entre serveurs, 1, 4 ou 8 flux.
- Utilisation des liens : octets émis par chaque interface pendant 20 s de trafic.
- Panne silencieuse : un filtre `tc` jette tout le trafic entrant, des deux côtés du lien, alors que l'interface reste up.
- CPU de la tempête : lu dans `/proc/stat` de l'hôte, car le pont Linux commute dans le noyau, hors des conteneurs (`docker stats` affiche 0 %).


## 9. Suivre la fabrique dans Grafana (facultatif)

```bash
bash monitoring/start.sh
```

Le script lance un exporteur dans chacun des six commutateurs, Prometheus et Grafana,
puis attend les cibles : il doit afficher « cibles joignables : 6 / 6 ». Ouvrez
`http://localhost:3000` : le tableau de bord « Fabrique leaf-spine » s'ouvre directement,
sans mot de passe. Les panneaux se mettent à jour chaque seconde : trafic émis par
chaque spine (on y voit ECMP répartir le trafic), liens montants de leaf1 et les huit
liens spine vers leaf. Lancé pendant `demo_s8.sh`, il montre spine1 tomber à zéro puis
reprendre sa part. Prometheus est sur `http://localhost:9090/targets`.


## 10. Reproduire les mesures du rapport

Les résultats du rapport proviennent des scripts suivants, lancés sur le lab
correspondant. Chacun écrit son dossier dans `mesures/`.

| Script                    | Semaine | Ce qui est mesuré                                      | Durée   |
|---------------------------|---------|--------------------------------------------------------|---------|
| `scripts/mesures_l2.sh`   | S3      | A : ports bloqués, débit, liens utilisés, panne STP    | ~8 min  |
| `scripts/tempete_l2.sh`   | S4      | A : boucle sans STP, tempête de diffusion, CPU         | ~2 min  |
| `scripts/mac_l2.sh`       | S6      | A : MAC apprises par commutateur                       | < 1 min |
| `scripts/verif_evpn.sh`   | S5      | B : underlay, L2VNI, L3VNI, isolation, MTU, routes     | < 1 min |
| `scripts/mobilite_ls.sh`  | S6      | B : déplacement de h11 de leaf1 à leaf3, puis retour   | ~1 min  |
| `scripts/mesures_ls.sh`   | S6      | B : débit, liens utilisés, MAC, mêmes flux qu'en S3    | ~2 min  |
| `scripts/pannes_ls.sh`    | S6      | B : pannes de lien, de spine, de leaf, avec / sans BFD | ~15 min |
| `scripts/demo_s8.sh`      | S8      | B : panne de spine sous trafic, verdict automatique    | ~1 min  |

Architecture A :

```bash
containerlab deploy -t l2.clab.yml
bash l2.sh
bash scripts/mesures_l2.sh
bash scripts/tempete_l2.sh
bash scripts/mac_l2.sh
containerlab destroy -t l2.clab.yml
```

La première étape de `mesures_l2.sh` affiche les 6 ports bloqués par STP : sur 13 liens
inter-commutateurs, 6 ne transportent rien.

`l2.sh` attend 35 secondes à la fin, le temps que STP converge. Pour ne pas brider les
liens à 1 Gbit/s : `RATE= bash l2.sh` (même chose pour `leaf_spine.sh`).

Architecture B :

```bash
containerlab deploy -t leaf_spine.clab.yml
bash leaf_spine.sh
bash scripts/verif_evpn.sh
bash scripts/mobilite_ls.sh
bash scripts/mesures_ls.sh
bash scripts/pannes_ls.sh
containerlab destroy -t leaf_spine.clab.yml
```

`pannes_ls.sh` répète chaque scénario 3 fois ; `ESSAIS=5 bash scripts/pannes_ls.sh` en
fait 5.


## 11. Choix de mise en œuvre et écarts à la conception

**Écarts à la conception**
- **STP et non RSTP** : le pont du noyau Linux ne fait que du 802.1D. RSTP convergerait en quelques secondes, toujours loin de BFD.
- **Passerelle de type VRRP sans protocole VRRP** : agg1 porte l'IP virtuelle `.1` (et `.2`), agg2 porte `.3`. L'image n'a pas de démon VRRP, donc `.1` ne bascule pas automatiquement vers agg2.
- **Liens bridés à 1 Gbit/s** (`tc tbf`) entre commutateurs, en A comme en B : sans plafond, un seul lien virtuel dépasse 20 Gbit/s et l'apport d'ECMP n'apparaît pas dans le débit.
- **Plan de ports de B complété** par un câble `client1:eth2 – leaf3:eth5` (VLAN 10), inactif côté serveur, pour déplacer h11 sans changer sa MAC ni son IP.

**Choix pour B, non détaillés dans la conception**
- Un seul pont `br0` par leaf, avec VLAN, et un périphérique VXLAN par VNI rattaché à son VLAN.
- Chaque L3VNI utilise un VLAN interne (4001 pour VRF-T1, 4002 pour VRF-T2) ; son interface, rangée dans le VRF, porte la router-MAC EVPN propre au leaf.
- Sur les spines, `attribute-unchanged next-hop` en EVPN : le next-hop reste le VTEP du leaf d'origine.
- Hachage ECMP sur les ports (`fib_multipath_hash_policy=1`) : le port UDP source VXLAN varie selon le flux transporté.

**Problèmes rencontrés et corrigés dans B**
- **Routes type 5 manquantes** : le profil FRR `datacenter` active `deterministic-med`, et un leaf configuré après les autres préférait une route importée à son propre sous-réseau. Corrigé par `no bgp deterministic-med` dans les VRF.
- **ECMP inopérant sur le trafic routé** : le pilote VXLAN de Linux met en cache, par CPU, la route vers chaque VTEP, et tous les flux d'un même CPU prenaient le même spine (923 Mbit/s avec 8 flux). Les paquets sont marqués à la sortie des interfaces VXLAN (`tc ... skbedit mark 1`), ce qui contourne ce cache (1,85 Gbit/s).
- **Trafic routé coupé après la mobilité** : l'ancien leaf gardait une entrée ARP locale vers le serveur déplacé. Corrigé par `arp_accept=1` sur les passerelles : l'ARP gratuit du serveur crée tout de suite son entrée sur le nouveau leaf.
- **Mobilité limitée par FRR** : une MAC qui change de leaf plus de 5 fois en 180 s est gelée (détection de doublon). `mobilite_ls.sh` fait 2 déplacements : ne pas le relancer plus de 2 fois en 3 minutes.

**Limites connues**
- **Pas de bascule de passerelle dans A** : si agg1 tombe, l'adresse `.1` ne passe pas sur agg2 (voir les écarts ci-dessus).
- **Un leaf en panne isole ses serveurs** : chaque serveur n'a qu'un raccordement. Le reste de la fabrique n'est pas touché (mesuré en S6). La solution serait un double raccordement en EVPN multihoming (ESI).
- **Tempête de diffusion mesurée dans A seulement** : la comparaison A / B ne porte pas sur ce point.


## 12. En cas de problème

**Un script répond « Fabrique non déployée ».**
Le lab B n'est pas lancé : `containerlab deploy -t leaf_spine.clab.yml`, puis `bash leaf_spine.sh`.

**`demo_s8.sh` répond « Fabrique incomplète (8 sessions eBGP et 2 chemins ECMP attendus) ».**
Les sessions BGP ne sont pas encore établies, ou `leaf_spine.sh` n'a pas été relancé après le déploiement : relancez `bash leaf_spine.sh`, attendez 10 secondes et recommencez.

**`verif_evpn.sh` affiche moins de 15 / 15.**
Relancez `bash leaf_spine.sh`, puis le script. Le détail de chaque test est dans `mesures/evpn_<date>_<heure>/verifications.csv`.

**`sudo modprobe` échoue.**
Le noyau n'a pas l'un des modules : installez le paquet des modules du noyau en cours (sous Ubuntu, `linux-modules-extra-$(uname -r)`), puis redémarrez.

**« permission denied » sur `/var/run/docker.sock`.**
L'utilisateur n'est pas encore dans le groupe docker : `sudo usermod -aG docker $USER`, puis reconnectez-vous (ou `newgrp docker`).

**Après plusieurs lancements de `mobilite_ls.sh`, h11 n'est plus joignable.**
FRR gèle une MAC qui change de leaf plus de 5 fois en 180 s (détection de doublon). Attendez 3 minutes, ou débloquez-la sur chaque leaf : `docker exec clab-dc-ls-leaf1 vtysh -c "clear evpn dup-addr vni all"`.

**Sous Windows, « clab: command not found ».**
La fonction `clab` ne vit que dans la fenêtre où elle a été collée : recollez le bloc de la section 2 dans chaque nouvelle fenêtre Git Bash.

**Sous Windows, Docker ne trouve pas les fichiers de configuration.**
Le dépôt est dans un chemin avec des espaces, ou `MSYS_NO_PATHCONV` n'est pas positionné : clonez dans `C:\lab` et recollez le bloc de la section 2.

**« bash\r: No such file or directory ».**
Les scripts ont reçu des fins de ligne Windows : `git add --renormalize .`, ou clonez de nouveau le dépôt.

**La tempête a été interrompue brutalement.**
`tempete_l2.sh` réactive STP à la sortie, même sur Ctrl+C. Si la machine a été coupée, redéployez le lab A : `containerlab destroy -t l2.clab.yml`, puis `containerlab deploy -t l2.clab.yml` et `bash l2.sh`.

**`monitoring/start.sh` affiche moins de 6 / 6.**
Les exporteurs vivent dans les commutateurs : après un redéploiement de la fabrique, relancez `bash monitoring/start.sh`.

**Les ports 3000 ou 9090 sont déjà occupés.**
Modifiez l'option `-p` de `mon-grafana` ou de `mon-prometheus` dans `monitoring/start.sh`.


## 13. Arrêter le laboratoire

```bash
bash monitoring/stop.sh
containerlab destroy -t leaf_spine.clab.yml
```

Si c'est le lab A qui tourne :

```bash
containerlab destroy -t l2.clab.yml
```

Les résultats restent dans `mesures/`. Évitez `docker system prune -a`, qui supprimerait
aussi les images et imposerait un nouveau téléchargement.


## 14. Organisation du dépôt

| Fichier ou dossier                 | Contenu                                                    |
|------------------------------------|------------------------------------------------------------|
| `conception.pdf` | Exigences, architectures A et B, adressage, flux, pannes   |
| `RapportFinal_Projet7.pdf` | Rapport final : réalisation, résultats des mesures, analyse |
| `l2.clab.yml`, `l2.sh` | Architecture A : topologie, ponts STP, VLAN, passerelles   |
| `leaf_spine.clab.yml`, `leaf_spine.sh` | Architecture B : topologie, VXLAN, VRF, passerelle anycast |
| `configs/` | Configuration FRR de chaque spine et leaf (eBGP, EVPN, BFD) |
| `scripts/` | Mesures, vérification, mobilité, pannes, démonstration     |
| `mesures/` | Résultats des scripts, un dossier horodaté par lancement   |
| `S7-Wireshark-Analysis/` | Analyse de l'encapsulation VXLAN et des routes EVPN, MTU   |
| `S8-Rapport-Demo/` | Rapport final, guide de pitch et de démonstration          |
| `monitoring/` | Supervision Prometheus / Grafana de l'architecture B       |
