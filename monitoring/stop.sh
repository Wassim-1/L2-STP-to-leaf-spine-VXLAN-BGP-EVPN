#!/bin/bash
# S8 : arrêt de la supervision (exporteurs, Prometheus, Grafana). La fabrique n'est pas touchée.
export MSYS_NO_PATHCONV=1
docker rm -f $(docker ps -aq --filter name=^mon-) 2>/dev/null
true
