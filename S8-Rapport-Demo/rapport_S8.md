# Projet 7 — S8 : rapport final et démonstration d'une panne sans interruption notable

Groupe 12, RT3. Migration d'un datacenter L2 étendu + STP (architecture A) vers une fabrique leaf-spine
VXLAN / BGP EVPN (architecture B).

## 1. Objectif de S8

Cahier des charges : « rapport et démonstration d'une panne sans interruption notable ». Livrables :

| Livrable | Fichier |
|---|---|
| Script de démonstration en direct (panne de spine sous trafic, verdict automatique) | `scripts/demo_s8.sh` |
| Guide de pitch et de démonstration (Windows et Linux) | `S8-Rapport-Demo/guide_demo.md` |
| Supervision Prometheus / Grafana (complément, **non testé**) | `monitoring/` |
| Ce rapport | `S8-Rapport-Demo/rapport_S8.md` |

## 2. Rappel du travail S1 à S7

| Semaine | Réalisé |
|---|---|
| S1 | Conception des deux architectures, plans d'adressage underlay / overlay et VNI (`conception.pdf`) |
| S2 | Architecture A : 8 ponts Linux avec STP, 4 VLAN, passerelles par VRF, 8 serveurs |
| S3 | Mesures de référence de A : débit, utilisation des liens, convergence STP |
| S4 | Tempête de diffusion dans A |
| S5 | Architecture B : underlay eBGP + ECMP, VXLAN / EVPN, L3VNI, passerelle anycast, BFD ; 15 / 15 vérifications |
| S6 | Mobilité d'un serveur, pannes de lien, de spine et de leaf avec et sans BFD, comparaison A / B |
| S7 | Analyse Wireshark : en-têtes VXLAN (VNI 10010, surcoût de 50 octets), routes EVPN de types 2, 3 et 5, MTU |

## 3. Comparaison finale A / B

| Indicateur | A : 3 niveaux, L2 + STP | B : leaf-spine VXLAN / EVPN |
|---|---|---|
| Liens inter-commutateurs actifs | 7 sur 13 (6 bloqués par STP) | 8 sur 8 (ECMP) |
| Débit entre deux serveurs éloignés, 4 flux | 956 Mbit/s | 1,85 Gbit/s |
| Coupure à la panne d'un lien | 30,3 à 30,9 s | 0,12 à 0,14 s |
| Coupure au rétablissement de ce lien | 29,0 à 30,8 s | 0 |
| Panne silencieuse d'un spine | — | 0,09 à 0,93 s avec BFD, 6,0 à 9,5 s sans BFD |
| MAC apprises sur le cœur / les spines | 6 | 0 |
| Mobilité d'un serveur | — | 0,13 s, IP et passerelle inchangées |
| Tempête de diffusion | 100 % de perte dans tout le domaine L2 | non mesurée |

Sources : `mesures/run_*`, `tempete_*`, `ls_*`, `pannes_*`, `mobilite_*`, `mac_l2_*` (S3 à S6) et rapport S7.

## 4. Démonstration S8 : `scripts/demo_s8.sh`

### 4.1 Scénario

1. **Etat initial vérifié** : 8 sessions eBGP leaf-spine établies, et 2 chemins ECMP de leaf1 vers leaf4.
2. **Trafic** :
   - une application TCP h11 → h14 (4 flux iperf3 de 100 Mbit/s, routés en L3VNI entre leaf1 et leaf4) ;
   - 5 flux de ping, un paquet toutes les 10 ms : L2VNI et L3VNI, des deux locataires.
3. **Panne à t = 10 s** : spine1 devient muet. Ses 4 interfaces restent up, mais il jette tout ce qu'il reçoit et
   tout ce qu'il émet (filtres `tc` en entrée et en sortie, posés en une seule commande). Le noyau ne voit rien : seul
   BFD (100 ms × 3) peut détecter la panne. C'est le cas le plus défavorable : carte bloquée ou logiciel figé.
4. **Rétablissement à t = 30 s**, fin à t = 50 s.
5. **Affichage** : une ligne par seconde avec l'état des sessions BGP de leaf1, le nombre de chemins ECMP, le débit
   TCP et les réponses par seconde de chaque flux.
6. **Bilan** : coupure de chaque flux, mesurée avec la même méthode que `pannes_ls.sh` (écart de plus de 50 ms entre
   deux réponses horodatées), puis verdict par rapport à un seuil de 1 s.

Options :

| Variable | Effet |
|---|---|
| `BFD=off` | BFD désactivé pendant la démonstration, puis remis : contraste |
| `PANNE=lien` | panne du seul lien leaf1-spine1 |
| `PANNE=franche` | spine1 coupe ses interfaces (`ip link down`) |
| `T_PANNE`, `T_RETAB`, `DUREE`, `SEUIL` | réglage du déroulé et du seuil de verdict |

Ctrl-C remet la fabrique dans son état normal : filtres retirés et BFD réactivé.

### 4.2 Résultats (PC Windows 11, Docker Desktop, 6 décembre 2026)

| Essai | Flux touchés | Coupure par flux touché | Débit TCP (400 demandés) | Rétablissement | Verdict |
|---|---|---|---|---|---|
| spine1 muet, BFD actif, essai 1 | 3 / 5 | 0,32 / 0,34 / 0,40 s | 400 moyen, 382 au pire | 0 coupure, ECMP revenu en ~3 s | sans interruption notable |
| spine1 muet, BFD actif, essai 2 | 3 / 5 | 0,32 / 0,32 / 0,38 s | 400 moyen, 324 au pire | 0 coupure | sans interruption notable |
| spine1 muet, **BFD désactivé** | 3 / 5 | 6,34 / 6,77 / 7,59 s | tombe à ~100 pendant 7 s | 0 coupure | interruption visible |

Lecture :
- **Avec BFD**, les sessions BGP vers spine1 tombent en ~0,3 s et ECMP retire le chemin. Les flux hachés vers spine1
  sont coupés 0,3 à 0,4 s ; les autres ne voient rien. L'application TCP garde son débit.
- **Sans BFD**, BGP attend son hold timer (9 s). Pendant 6 à 8 s, la route ECMP garde le chemin mort (les colonnes de
  ping tombent à 0) et le débit TCP s'effondre.
- **Rétablir** spine1 ne coupe rien : les sessions reviennent et ECMP rajoute le chemin.
- Ces chiffres concordent avec ceux de S6 (`pannes_ls.sh` : 0,09 à 0,93 s avec BFD, 6,0 à 9,5 s sans) et sont à
  comparer aux **30 s** de STP pour un simple lien dans l'architecture A.

### 4.3 Points de méthode

- **Une seule horloge.** Les instants de panne et de rétablissement sont lus dans le conteneur qui applique la panne,
  donc sur la même horloge que l'horodatage des pings. Sous Windows, l'horloge de Git Bash et celle de la VM Docker
  diffèrent de plusieurs centaines de millisecondes.
- **Sessions BGP lues en JSON.** Dans l'affichage texte de FRR, la colonne `Desc` garde « FRRouting » même quand la
  session est tombée. Le test de `pannes_ls.sh` (`grep FRRouting`) compte donc aussi les sessions tombées ; il reste
  correct parce qu'il vérifie aussi ECMP.
- **Retransmissions TCP non retenues.** iperf3 en compte une centaine par seconde même sans panne, à cause des liens
  émulés.
- **Rythme des pings.** Dans un conteneur, ping n'envoie pas 100 paquets/s mais 50 à 100 : l'affichage donne les
  réponses par seconde, et 0 signifie un flux coupé.

## 5. Supervision Prometheus / Grafana

Prometheus / Grafana figure dans les outils du cahier des charges. `monitoring/start.sh` l'ajoute sans modifier la
topologie :

- un `node_exporter` par commutateur, lancé dans l'espace réseau du commutateur (`--network container:...`), qui
  publie les compteurs de ses interfaces ;
- Prometheus, qui interroge les exporteurs toutes les secondes ;
- Grafana, avec un tableau de bord déjà chargé : trafic par spine, liens montants de leaf1, les 8 liens spine → leaf.

Usage prévu en démonstration : on voit le trafic réparti sur les deux spines, puis la courbe de spine1 tomber à 0 et
spine2 tout prendre.

**Etat : écrit mais non testé** (disque plein sur la machine de test). Avant la démonstration, `bash monitoring/start.sh`
doit afficher « cibles joignables : 6 / 6 ». Limite : avec un échantillonnage d'au mieux 1 s, Grafana montre la
bascule mais ne peut pas mesurer une coupure de 0,3 s ; ce sont les scripts de ping qui la mesurent.

## 6. Limites et suites

- **A** : pas de démon VRRP, donc la passerelle `.1` ne bascule pas automatiquement vers agg2. Le pont Linux ne fait
  que du STP 802.1D, pas RSTP.
- **B** :
  - un leaf en panne isole ses serveurs, car chaque serveur n'a qu'un raccordement (pas de multihoming EVPN / ESI) ;
  - la tempête de diffusion n'a pas été mesurée dans B ;
  - chaque leaf porte les 4 VNI, donc EVPN ne réduit pas le nombre de MAC sur les leaf dans ce petit lab.
- **Supervision** : valider `monitoring/`, puis ajouter les mêmes exporteurs dans A, où les ports bloqués par STP
  resteraient à 0.

## 7. Conclusion

La fabrique leaf-spine VXLAN / BGP EVPN atteint les objectifs de la migration :
- tous les liens servent (ECMP), et le débit double par rapport à A ;
- les locataires sont isolés (VRF / L3VNI) ;
- un serveur se déplace en 0,13 s sans changer d'IP ;
- surtout, la panne d'un spine, même silencieuse, coûte 0,3 à 0,4 s à une partie des flux contre 30 s avec STP, et le
  rétablissement ne coupe rien.

La démonstration S8 le montre en direct. Le contraste avec BFD désactivé (6 à 8 s) montre que BFD est l'élément qui
rend la panne imperceptible.
