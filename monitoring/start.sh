#!/bin/bash
# S8 : supervision Prometheus / Grafana de l'architecture B. A lancer depuis la racine du dépôt, la fabrique déployée
# (containerlab deploy -t leaf_spine.clab.yml && bash leaf_spine.sh). Arrêt : bash monitoring/stop.sh
#
# - un node_exporter par commutateur, lancé DANS l'espace réseau du commutateur (--network container:...) : il voit
#   ses interfaces eth* et publie leurs compteurs sur le port 9100 de l'adresse de gestion du commutateur ;
#   les images FRR ne sont pas modifiées et la topologie leaf_spine.clab.yml reste inchangée ;
# - Prometheus (interrogation toutes les secondes) et Grafana, sur le réseau de gestion de containerlab (clab) ;
# - Grafana : http://localhost:3000 (sans mot de passe), tableau de bord « Fabrique leaf-spine » déjà chargé ;
#   Prometheus : http://localhost:9090/targets
# Les exporteurs vivent dans l'espace réseau des commutateurs : après un redéploiement du lab, relancer ce script.
#
# Aucun montage de fichier (docker cp à la place), pour marcher aussi sous Windows (Git Bash + Docker Desktop).
# ETAT : écrit mais PAS ENCORE TESTE (disque plein sur la machine de test). A valider avant la démonstration :
# bash monitoring/start.sh doit afficher « cibles joignables : 6 / 6 ».
export MSYS_NO_PATHCONV=1
P=clab-dc-ls
NOEUDS="spine1 spine2 leaf1 leaf2 leaf3 leaf4"
M=monitoring

docker inspect $P-leaf1 > /dev/null 2>&1 || {
  echo "Fabrique non déployée : containerlab deploy -t leaf_spine.clab.yml && bash leaf_spine.sh"; exit 1; }
bash $M/stop.sh > /dev/null 2>&1

echo "== Exporteurs (un par commutateur)"
for n in $NOEUDS; do
  docker run -d --name mon-exp-$n --network container:$P-$n prom/node-exporter:latest \
    --collector.disable-defaults --collector.netdev > /dev/null && echo "   $n"
done

echo "== Prometheus"
{
  echo "# généré par monitoring/start.sh"
  echo "global: { scrape_interval: 1s, scrape_timeout: 1s }"
  echo "scrape_configs:"
  echo "  - job_name: fabrique"
  echo "    static_configs:"
  for n in $NOEUDS; do
    echo "      - { targets: [ '$P-$n:9100' ], labels: { switch: '$n' } }"
  done
} > $M/prometheus.yml
docker create --name mon-prometheus --network clab -p 9090:9090 prom/prometheus:latest \
  --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.retention.time=1d > /dev/null
docker cp $M/prometheus.yml mon-prometheus:/etc/prometheus/prometheus.yml
docker start mon-prometheus > /dev/null

echo "== Grafana"
docker create --name mon-grafana --network clab -p 3000:3000 \
  -e GF_AUTH_ANONYMOUS_ENABLED=true -e GF_AUTH_ANONYMOUS_ORG_ROLE=Admin -e GF_AUTH_DISABLE_LOGIN_FORM=true \
  -e GF_DASHBOARDS_MIN_REFRESH_INTERVAL=1s -e GF_DASHBOARDS_DEFAULT_HOME_DASHBOARD_PATH=/etc/grafana/dashboards/fabrique.json \
  grafana/grafana:latest > /dev/null
docker cp $M/grafana/datasource.yml mon-grafana:/etc/grafana/provisioning/datasources/datasource.yml
docker cp $M/grafana/dashboards.yml mon-grafana:/etc/grafana/provisioning/dashboards/dashboards.yml
docker cp $M/grafana/dashboards mon-grafana:/etc/grafana/
docker start mon-grafana > /dev/null

echo "== Attente des cibles Prometheus"
for t in $(seq 1 60); do
  up=$(docker exec mon-prometheus wget -qO- 'http://localhost:9090/api/v1/query?query=sum(up)' 2>/dev/null |
       sed -nE 's/.*"value":\[[0-9.]+,"([0-9]+)"\].*/\1/p')
  [ "$up" = 6 ] && break
  sleep 1
done
echo "   cibles joignables : ${up:-0} / 6"
echo
echo "Grafana    : http://localhost:3000   (tableau de bord « Fabrique leaf-spine »)"
echo "Prometheus : http://localhost:9090/targets"
