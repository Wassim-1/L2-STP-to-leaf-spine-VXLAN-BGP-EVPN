# S8 : guide de pitch et de démonstration

## 1. Préparer le PC (Windows, une seule fois)

- Docker Desktop installé et lancé (*Settings → Resources* : au moins 6 Go de mémoire), et **5 Go libres** sur le
  disque.
- Git for Windows : toutes les commandes se tapent dans **Git Bash**.
- Dépôt cloné dans un chemin **sans espace** :

```bash
cd /c/lab
git clone https://github.com/Wassim-1/L2-STP-to-leaf-spine-VXLAN-BGP-EVPN.git
cd L2-STP-to-leaf-spine-VXLAN-BGP-EVPN
git checkout s8
docker pull quay.io/frrouting/frr:10.2.1
docker pull ghcr.io/srl-labs/network-multitool:latest
docker pull ghcr.io/srl-labs/clab:latest
```

Containerlab n'existe pas pour Windows : on le lance dans un conteneur. A coller dans **chaque nouvelle fenêtre** Git
Bash, depuis la racine du dépôt :

```bash
export MSYS_NO_PATHCONV=1   # empêche Git Bash de réécrire les chemins /... passés à docker
clab() {
  # le disque C: vu par Docker Desktop : C:/lab/... -> /run/desktop/mnt/host/c/lab/...
  local H=/run/desktop/mnt/host/$(pwd -W | sed -E 's|^([A-Za-z]):|\L\1|')
  docker run --rm --privileged --network host --pid host \
    -v /var/run/docker.sock:/var/run/docker.sock -v /var/run/netns:/var/run/netns \
    -v /var/lib/docker/containers:/var/lib/docker/containers \
    -v "$(pwd -W):$H" -w "$H" ghcr.io/srl-labs/clab containerlab "$@"
}
```

Sous Linux : pas de fonction, utiliser `containerlab` directement.

## 2. Avant l'arrivée du jury (~5 min)

```bash
clab deploy -t leaf_spine.clab.yml
bash leaf_spine.sh                 # 3 à 4 min sous Windows : normal
bash scripts/verif_evpn.sh         # doit finir par « tests OK : 15 / 15 »
bash scripts/demo_s8.sh            # répétition à blanc : vérifier le VERDICT vert
```

Optionnel (non testé) : `bash monitoring/start.sh`, puis ouvrir http://localhost:3000. Si le script n'affiche pas
« 6 / 6 », ne pas l'utiliser : la démonstration n'en dépend pas.

## 3. Le pitch (~6 min)

1. **Le problème : architecture A (3 niveaux + STP).**
   « STP bloque 6 liens sur 13 : on paie des liens qui ne servent pas. Une panne de lien coupe le trafic 30 secondes,
   et le rebrancher le coupe encore 30 secondes. Une boucle sans STP provoque une tempête : 100 % de perte. »
2. **La solution : architecture B (leaf-spine).**
   « Underlay eBGP avec ECMP : les 8 liens servent tous. Overlay VXLAN piloté par BGP EVPN : les MAC sont apprises par
   BGP et non par inondation. Passerelle anycast sur chaque leaf. Un VRF par locataire. BFD pour détecter une panne en
   0,3 s. »
3. **La preuve que ça marche.**
   « 15 vérifications sur 15 en S5. En S7, Wireshark montre le VNI 10010 et les 50 octets d'en-tête VXLAN, et les routes
   EVPN de types 2, 3 et 5 sont conformes. »
4. **Les chiffres**, à montrer en tableau :

| | A (STP) | B (EVPN) |
|---|---|---|
| Liens actifs | 7 / 13 | 8 / 8 |
| Débit, 4 flux | 956 Mbit/s | 1,85 Gbit/s |
| Coupure à une panne de lien | 30 s | 0,12 à 0,14 s |
| Coupure au rétablissement | 30 s | 0 |
| MAC sur le cœur | 6 | 0 |

5. **La démonstration** (partie 4).
6. **Les limites, dites avant qu'on les demande.**
   « Pas de VRRP dans A. Un leaf en panne isole ses serveurs, faute de double raccordement (ESI). La tempête n'a pas
   été mesurée dans B. La supervision Grafana est préparée mais pas finalisée. »

## 4. La démonstration en direct (~3 min)

```bash
bash scripts/demo_s8.sh
```

Ce qu'il faut dire pendant que les lignes défilent (une par seconde) :

- **t = 1 à 10, état « normal »** : « Du trafic réel circule : une application à 400 Mbit/s et 5 flux de ping, sur les
  deux locataires. leaf1 joint leaf4 par 2 chemins : BGP 2 / 2, chemins 2. »
- **t = 10, « >>> PANNE »** : « spine1 tombe en panne silencieuse : ses interfaces restent allumées, il ne transmet
  plus rien. C'est la pire panne, invisible pour le câble. »
  - Montrer **BGP 1 / 2** et **chemins 1** : BFD a détecté la panne en 0,3 s.
  - Montrer que **le débit TCP reste à ~400** et que **les pings continuent**.
- **t = 30, « >>> RETABLISSEMENT »** : « spine1 revient : les sessions BGP se rétablissent en quelques secondes et
  ECMP repasse à 2 chemins, sans aucune coupure. »
- **Bilan à l'écran** : « 3 flux sur 5 touchés, seulement ceux qui passaient par spine1, pendant 0,3 à 0,4 s. Verdict :
  panne absorbée sans interruption notable. Avec STP, c'était 30 secondes. »

**Puis le contraste** (~1 min) :

```bash
BFD=off bash scripts/demo_s8.sh
```

« Même panne, sans BFD. » Les colonnes de ping passent à **0 en rouge** pendant ~7 s et le débit TCP tombe à
~100 Mbit/s. « Sans BFD, BGP attend son hold timer de 9 s. C'est BFD qui rend la panne invisible. »

**Remarques pour l'écran :**
- Sous Windows, l'affichage saute parfois une seconde (12 puis 14) : `docker exec` y est lent. Les mesures ne sont pas
  affectées.
- Les colonnes p1 à p5 valent 50 à 100 en temps normal : ping ne tient pas 100 paquets/s dans un conteneur.
- Ctrl-C arrête proprement : la panne est retirée et BFD est réactivé.

**Plan B si le direct échoue** : montrer les résultats déjà mesurés, dans `S8-Rapport-Demo/rapport_S8.md`
(section 4.2).

## 5. Questions probables du jury

- **Pourquoi eBGP plutôt qu'OSPF dans l'underlay ?**
  Un seul protocole pour l'underlay et pour EVPN, des politiques simples, ECMP natif. C'est le design de référence des
  datacenters (RFC 7938).
- **Pourquoi les spines n'apprennent-ils aucune MAC ?**
  Ils ne routent que de l'IP entre VTEP. Les MAC des serveurs sont connues des leaf et diffusées par EVPN (routes de
  type 2).
- **Pourquoi une MTU de 9000 dans l'underlay ?**
  VXLAN ajoute 50 octets : un paquet de 1500 octets de l'hôte devient un paquet de 1550 octets dans la fabrique.
- **Pourquoi 0,3 s avec BFD ?**
  Un paquet BFD toutes les 100 ms, la panne est déclarée après 3 manqués. BGP retire alors la route et ECMP enlève le
  chemin.
- **Pourquoi seulement 3 flux sur 5 touchés ?**
  ECMP répartit les flux par hachage. Seuls ceux qui passaient par spine1 perdent leur chemin.
- **Que signifie IRB symétrique ?**
  Le trafic entre sous-réseaux est routé sur le leaf d'entrée, transporté dans le L3VNI du locataire, puis routé de
  nouveau sur le leaf de sortie.
- **Et si un leaf tombe ?**
  Ses serveurs sont isolés, car ils n'ont qu'un raccordement ; le reste de la fabrique n'est pas touché (mesuré en S6).
  La solution serait un double raccordement en EVPN multihoming (ESI).

## 6. Après

```bash
bash monitoring/stop.sh               # si la supervision a été lancée
clab destroy -t leaf_spine.clab.yml
```
