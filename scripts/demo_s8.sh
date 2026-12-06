#!/bin/bash
# S8 : démonstration en direct d'une panne sans interruption notable sur l'architecture B.
# A lancer depuis la racine du dépôt, la fabrique déployée et configurée :
#   containerlab deploy -t leaf_spine.clab.yml && bash leaf_spine.sh
#
#   bash scripts/demo_s8.sh                  spine1 tombe en panne silencieuse, BFD actif (démonstration principale)
#   BFD=off bash scripts/demo_s8.sh          même panne sans BFD : contraste, coupure de 6 à 9 s (hold timer BGP)
#   PANNE=lien bash scripts/demo_s8.sh       seul le lien leaf1-spine1 devient silencieux
#   PANNE=franche bash scripts/demo_s8.sh    spine1 coupe ses 4 interfaces (ip link down)
#
# Panne silencieuse : l'équipement jette tout ce qu'il reçoit et tout ce qu'il émet (filtres tc en entrée et en
# sortie), mais ses interfaces restent up. Le noyau ne voit rien : seuls BFD (~0,3 s) ou le hold timer BGP (9 s)
# la détectent. C'est le cas le plus défavorable (carte bloquée, logiciel figé, câble à moitié défaillant).
#
# Déroulé : trafic seul jusqu'à T_PANNE, panne jusqu'à T_RETAB, puis rétablissement. Une ligne par seconde :
#   - sessions BGP de leaf1 vers les spines et chemins ECMP de leaf1 vers leaf4 (plan de contrôle) ;
#   - débit d'une application TCP h11 -> h14 (4 flux iperf3 de 100 Mbit/s, routés en L3VNI) ;
#   - réponses reçues par seconde sur 5 flux de ping à 100 paquets/s (L2VNI et L3VNI, deux locataires).
# A la fin : coupure de chaque flux (même méthode que pannes_ls.sh) et verdict par rapport à SEUIL.
P=clab-dc-ls
BFD=${BFD:-on}
PANNE=${PANNE:-spine}
T_PANNE=${T_PANNE:-10}; T_RETAB=${T_RETAB:-30}; DUREE=${DUREE:-50}   # secondes
SEUIL=${SEUIL:-1}        # pire coupure tolérée (s) pour parler d'une panne « sans interruption notable »
OUT=mesures/demo_$(date +%Y%m%d_%H%M%S)
D() { n=$1; shift; docker exec "$P-$n" "$@"; }
V() { n=$1; shift; docker exec "$P-$n" vtysh "$@"; }

FLUX="client1:192.168.10.12 client1:192.168.11.14 client2:192.168.20.22 client2:192.168.21.24 client3:192.168.11.13"
NOMS=("h11->h12 L2VNI T1" "h11->h14 L3VNI T1" "h21->h22 L2VNI T2" "h21->h24 L3VNI T2" "h12->h13 L3VNI T1")

if [ -t 1 ]; then R=$'\e[1;31m'; G=$'\e[1;32m'; Y=$'\e[1;33m'; B=$'\e[1m'; N=$'\e[0m'; else R=; G=; Y=; B=; N=; fi

docker inspect "$P-leaf1" > /dev/null 2>&1 || {
  echo "Fabrique non déployée : containerlab deploy -t leaf_spine.clab.yml && bash leaf_spine.sh"; exit 1; }
case $PANNE in spine|lien|franche) ;; *) echo "PANNE doit valoir spine, lien ou franche"; exit 1;; esac
case $BFD in on|off) ;; *) echo "BFD doit valoir on ou off"; exit 1;; esac
[ $T_PANNE -ge 2 ] && [ $T_RETAB -gt $T_PANNE ] && [ $DUREE -gt $T_RETAB ] || {
  echo "Il faut 2 <= T_PANNE < T_RETAB < DUREE"; exit 1; }
t_panne=; t_retab=

mkdir -p "$OUT"
# tout l'affichage est aussi enregistré, sans les couleurs, dans $OUT/demo.log
exec > >(tee >(sed 's/\x1b\[[0-9;]*m//g' > "$OUT/demo.log")) 2>&1

# --- panne ----------------------------------------------------------------------------------------------------
# Chaque panne est appliquée par une seule commande dans un seul conteneur (panne simultanée sur tous les ports),
# qui affiche ensuite l'heure du conteneur : les instants de panne et de rétablissement sont ainsi pris sur la même
# horloge que l'horodatage des pings (ping -D), même si l'horloge de la machine qui lance le script en diffère.
silence() {  # noeud "ports" on|off : tout est jeté en entrée et en sortie, interfaces up
  if [ $3 = on ]; then
    D $1 sh -c "for p in $2; do tc qdisc del dev \$p clsact 2>/dev/null; tc qdisc add dev \$p clsact &&
      tc filter add dev \$p ingress matchall action drop && tc filter add dev \$p egress matchall action drop; done
      date +%s.%N"
  else
    D $1 sh -c "for p in $2; do tc qdisc del dev \$p clsact 2>/dev/null; done; date +%s.%N"
  fi
}
panne() {  # on|off -> heure du conteneur
  case $PANNE in
    spine)   silence spine1 "eth1 eth2 eth3 eth4" $1 ;;
    lien)    silence leaf1 eth1 $1 ;;
    franche) [ $1 = on ] && e=down || e=up
             D spine1 sh -c "for p in eth1 eth2 eth3 eth4; do ip link set \$p $e; done; date +%s.%N" ;;
  esac
}
case $PANNE in
  spine)   DESC="spine1 devient muet : interfaces up, plus rien ne passe" ;;
  lien)    DESC="le lien leaf1-spine1 devient muet : interfaces up, plus rien ne passe" ;;
  franche) DESC="spine1 coupe ses 4 interfaces (ip link down)" ;;
esac

bfd() {  # on|off, sur toutes les sessions leaf-spine (comme pannes_ls.sh)
  for n in 1 2 3 4; do
    [ $1 = on ] && c="neighbor SPINES bfd profile rapide" || c="no neighbor SPINES bfd"
    V leaf$n -c "conf t" -c "router bgp 6500$n" -c "$c" -c end
  done
  for s in spine1 spine2; do
    [ $1 = on ] && c="neighbor LEAFS bfd profile rapide" || c="no neighbor LEAFS bfd"
    V $s -c "conf t" -c "router bgp 65000" -c "$c" -c end
  done
}

# sessions BGP établies de leaf1 vers les spines, et nombre de chemins de leaf1 vers le VTEP de leaf4.
# (L'état est lu en JSON : dans l'affichage texte, la colonne Desc garde « FRRouting » même session tombée.)
etat_leaf1() {
  D leaf1 sh -c 'echo $(vtysh -c "show bgp ipv4 unicast summary json" | grep -c "\"state\":\"Established\"") $(ip route show 10.0.0.14 | grep -c via)'
}

fabrique_ok() {  # 8 sessions eBGP établies et ECMP en place, max ~90 s
  for t in $(seq 1 90); do
    n=0
    for l in leaf1 leaf2 leaf3 leaf4; do
      n=$((n + $(V $l -c "show bgp ipv4 unicast summary json" 2>/dev/null | grep -c '"state":"Established"')))
    done
    [ $n = 8 ] && [ "$(etat_leaf1)" = "2 2" ] && return 0
    sleep 1
  done
  return 1
}

nettoyage() {  # aussi sur Ctrl-C : la fabrique est rendue dans son état normal
  trap - EXIT INT TERM
  panne off > /dev/null 2>&1
  for c in client1 client2 client3; do D $c pkill -INT ping 2>/dev/null; done
  D client1 pkill iperf3 2>/dev/null; D client7 pkill iperf3 2>/dev/null
  [ $BFD = off ] && bfd on
  [ ${#pids[@]} -gt 0 ] && wait "${pids[@]}" 2>/dev/null
}
trap nettoyage EXIT
trap 'echo; echo "Interrompu : fabrique rétablie."; exit 130' INT TERM

# coupures d'un flux d'après l'horodatage des réponses (ping -D), comme pannes_ls.sh : tout intervalle de plus de
# 50 ms entre deux réponses est une coupure, comptée « panne » ou « rétablissement » selon qu'elle commence avant
# ou après le rétablissement. Un flux qui ne répond plus jusqu'à la fin est coupé jusqu'à sa propre fin (première
# réponse + DUREE, à 0,2 s près) : les 5 pings ne démarrent pas exactement au même instant.
coupures() {  # fichier t_retab -> "panne,retablissement" en secondes
  grep 'bytes from' "$1" | sed -E 's/^\[([0-9.]+)\].*/\1/' |
    awk -v r=$2 -v dur=$DUREE 'NR==1 { fin=$1+dur-0.2 } NR>1 && $1-p>0.05 { g=$1-p; if (p<r) a+=g; else b+=g }
      { p=$1 }
      END { if (NR==0) a=dur; else if (fin-p>0.05) { g=fin-p; if (p<r) a+=g; else b+=g }
            printf "%.2f,%.2f", a, b }'
}
maintenant() { date +%s.%N; }

# --- préparation ----------------------------------------------------------------------------------------------
echo "${B}== S8 : panne sans interruption notable — fabrique leaf-spine VXLAN / BGP EVPN${N}"
echo "   Panne : $DESC"
echo "   BFD : $BFD    déroulé : panne à t = ${T_PANNE} s, rétablissement à t = ${T_RETAB} s, fin à t = ${DUREE} s"
echo "   Résultats : $OUT"
echo
echo "${B}== 1. Etat initial de la fabrique${N}"
[ $BFD = off ] && { echo "   BFD désactivé sur les 12 sessions leaf-spine (rétabli à la fin)"; bfd off; }
if ! fabrique_ok; then echo "${R}Fabrique incomplète (8 sessions eBGP et 2 chemins ECMP attendus) : relancer leaf_spine.sh${N}"; exit 1; fi
read bgp ch <<< "$(etat_leaf1)"
echo "   8 / 8 sessions eBGP leaf-spine établies ; leaf1 joint leaf4 par $ch chemins (ECMP via spine1 et spine2)"
D leaf1 ip route show 10.0.0.14 | sed 's/^/   /'

# préchauffage : ARP et routes EVPN de type 2 des serveurs, pour que la mesure ne compte que la panne
for f in $FLUX; do D ${f%%:*} ping -c 2 -i 0.2 -W 1 ${f##*:} > /dev/null 2>&1; done
D client7 pkill iperf3 2>/dev/null
docker exec -d $P-client7 iperf3 -s
sleep 1

echo
echo "${B}== 2. Trafic en cours, puis panne${N}"
echo "   TCP  : h11 -> h14, 4 flux de 100 Mbit/s (application)"
echo "   ping : 5 flux, un paquet toutes les 10 ms ; colonnes p1 à p5 = réponses reçues par seconde"
echo "          (ping ne tient pas 100/s dans un conteneur : ~60 à 100 selon la machine ; 0 = flux coupé)"
for i in 0 1 2 3 4; do echo "          p$((i+1)) = ${NOMS[$i]}"; done
echo
printf "%s\n" "${B}   t   état            BGP leaf1  chemins->leaf4   TCP Mbit/s    p1   p2   p3   p4   p5${N}"

t0=$(maintenant)
pids=()
i=0
for f in $FLUX; do
  i=$((i+1))
  # 3 s de marge : les mesures durent un peu plus que l'affichage, pour que la fin de l'affichage soit propre
  D ${f%%:*} timeout -s INT $((DUREE+3)) ping -D -i 0.01 -W 1 ${f##*:} > "$OUT/ping_f$i.txt" 2>&1 &
  pids+=($!)
done
D client1 iperf3 -c 192.168.11.14 -P 4 -b 100M -t $((DUREE+2)) -i 1 --forceflush > "$OUT/iperf.txt" 2>&1 &
pids+=($!)
FICHIERS=("$OUT"/ping_f1.txt "$OUT"/ping_f2.txt "$OUT"/ping_f3.txt "$OUT"/ping_f4.txt "$OUT"/ping_f5.txt "$OUT/iperf.txt")

etat="normal"; s=0; prec=$t0; vu="0 0 0 0 0"; ref=(0 0 0 0 0)
while [ $s -lt $DUREE ]; do
  # une ligne par seconde ; t est le temps réellement écoulé (si la machine est lente, une seconde peut être sautée)
  sleep "$(awk -v t=$t0 -v n=$(maintenant) 'BEGIN { e = n - t; printf "%.3f", int(e) + 1 - e }')"
  now=$(maintenant)
  s=$(awk -v t=$t0 -v n=$now 'BEGIN { printf "%d", n - t + 0.5 }')
  read bgp ch <<< "$(etat_leaf1)"
  # réponses par seconde de chaque flux depuis la ligne précédente, et dernier débit TCP mesuré par iperf3
  read n1 n2 n3 n4 n5 q1 q2 q3 q4 q5 tcp <<< "$(awk -v vu="$vu" -v dt=$(awk -v a=$prec -v b=$now 'BEGIN { print b - a }') '
      /bytes from/ { c[FILENAME]++ }
      FILENAME ~ /iperf/ && /^\[SUM\]/ && !/sender|receiver/ { r = $6 }
      END { split(vu, v, " ")
            for (j = 1; j <= 5; j++) printf "%d ", c[ARGV[j]]
            for (j = 1; j <= 5; j++) printf "%d ", (c[ARGV[j]] - v[j]) / dt + 0.5
            print (r == "" ? "-" : r) }' "${FICHIERS[@]}")"
  vu="$n1 $n2 $n3 $n4 $n5"; prec=$now
  pings=""; k=0
  for q in $q1 $q2 $q3 $q4 $q5; do
    [ $s -ge 2 ] && [ $s -le $T_PANNE ] && [ $q -gt ${ref[$k]} ] && ref[$k]=$q
    if [ $q = 0 ]; then c=$R; elif [ $((2 * q)) -lt ${ref[$k]} ]; then c=$Y; else c=; fi
    pings+=$(printf "%s%5d%s" "$c" $q "${c:+$N}")
    k=$((k+1))
  done
  case $etat in normal) ce=$G;; PANNE*) ce=$R;; *) ce=$Y;; esac
  [ "$bgp" = 2 ] && cb=$G || cb=$R
  [ "$ch" = 2 ] && cc=$G || cc=$Y
  printf "%4d   %s%-14s%s  %s%s / 2%s      %s%s%s             %6s     %s\n" \
    $s "$ce" "$etat" "$N" "$cb" "$bgp" "$N" "$cc" "$ch" "$N" "$tcp" "$pings"
  # événements
  if [ -z "$t_panne" ] && [ $s -ge $T_PANNE ]; then
    t_panne=$(panne on | tail -1); etat="PANNE"
    echo "   ${R}>>> PANNE : $DESC${N}"
  elif [ -z "$t_retab" ] && [ $s -ge $T_RETAB ]; then
    t_retab=$(panne off | tail -1); etat="rétablissement"
    echo "   ${Y}>>> RETABLISSEMENT : fin de la panne, les sessions BGP se rétablissent${N}"
  elif [ "$etat" = "rétablissement" ] && [ "$bgp" = 2 ] && [ "$ch" = 2 ]; then
    etat="normal"
  fi
done
# attente des mesures par leur PID : un « wait » sans argument attendrait aussi le tee de l'enregistrement (bash >= 5.1)
wait "${pids[@]}"

# --- bilan ----------------------------------------------------------------------------------------------------
echo
echo "${B}== 3. Bilan${N}"
echo "flux,coupure_panne_s,coupure_retablissement_s" > "$OUT/coupures.csv"
i=0
for f in $FLUX; do
  c=$(coupures "$OUT/ping_f$((i+1)).txt" $t_retab)
  echo "${NOMS[$i]},$c" >> "$OUT/coupures.csv"
  i=$((i+1))
done
# débit TCP : moyenne et pire seconde pendant la panne. (Les retransmissions ne sont pas retenues : dans ce lab, iperf3
# en compte une centaine par seconde même sans panne, à cause des liens émulés.)
tcp_min=$(awk -v a=$T_PANNE -v b=$T_RETAB '/^\[SUM\]/ && !/sender|receiver/ { split($2, t, "-"); if (t[1] >= a && t[1] < b && (m == "" || $6 < m)) m = $6 }
               END { print m }' "$OUT/iperf.txt")
tcp_moy=$(grep -E '^\[SUM\].*receiver' "$OUT/iperf.txt" | awk '{ print $6 }')
pire=$(awk -F, 'NR > 1 { if ($2 > m) m = $2; if ($3 > m) m = $3 } END { printf "%.2f", m }' "$OUT/coupures.csv")
touches=$(awk -F, 'NR > 1 && $2 > 0 { n++ } END { print n + 0 }' "$OUT/coupures.csv")

echo "   Coupure de chaque flux (s) :"
column -t -s, "$OUT/coupures.csv" | sed 's/^/     /'
echo "   Flux touchés : $touches / 5 (ECMP : seuls ceux qui passaient par l'élément en panne)"
echo "   TCP h11 -> h14 : ${tcp_moy:-?} Mbit/s en moyenne, ${tcp_min:-?} Mbit/s au pire pendant la panne (400 demandés)"
{
  echo "panne,bfd,pire_coupure_s,flux_touches,tcp_moyen_mbits,tcp_min_panne_mbits"
  echo "$PANNE,$BFD,$pire,$touches,$tcp_moy,$tcp_min"
} > "$OUT/resume.csv"
echo
if awk -v p=$pire -v s=$SEUIL 'BEGIN { exit !(p < s) }'; then
  echo "   ${G}VERDICT : pire coupure $pire s < $SEUIL s : panne absorbée sans interruption notable.${N}"
else
  echo "   ${R}VERDICT : pire coupure $pire s >= $SEUIL s : interruption visible.${N}"
fi
echo "   Rappel, architecture A (STP, S3) : 30,3 à 30,9 s de coupure pour un seul lien, et autant au rétablissement."
