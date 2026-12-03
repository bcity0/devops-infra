#!/usr/bin/env bash
# Operacao diaria do ambiente GCP: status, ligar, desligar, tunel IAP e unseal do Vault.
# Uso: scripts/gcp.sh {status|start|stop|tunnel [no]|untunnel|unseal}
set -euo pipefail

PROJECT="${GCP_PROJECT:-devops-lab-516417}"
REGION="southamerica-east1"
NODES=("k3s-1:a" "k3s-2:b" "k3s-3:c")            # no:zona
PIDFILE="/tmp/iap-tunnel.pid"
VAULT_KEYS="${VAULT_INIT_FILE:-$HOME/vault-init-gcp.json}"

zone_of() { for n in "${NODES[@]}"; do [ "${n%%:*}" = "$1" ] && echo "${REGION}-${n##*:}"; done; }

case "${1:-}" in
  status)
    gcloud compute instances list --project "$PROJECT" \
      --filter="labels.managed=terraform" \
      --format="table(name,zone.basename(),status,networkInterfaces[0].accessConfigs[0].natIP:label=IP_PUBLICO)"
    ;;
  start)
    for n in "${NODES[@]}"; do
      gcloud compute instances start "${n%%:*}" --zone "$(zone_of "${n%%:*}")" --project "$PROJECT" --quiet &
    done
    wait
    echo "Ligadas. Aguarde ~1 min, depois: $0 tunnel ; kubectl get nodes ; $0 unseal"
    ;;
  stop)
    for n in "${NODES[@]}"; do
      gcloud compute instances stop "${n%%:*}" --zone "$(zone_of "${n%%:*}")" --project "$PROJECT" --quiet &
    done
    wait
    echo "Desligadas (disco e IP estatico continuam sendo cobrados, em valor pequeno)."
    ;;
  tunnel)
    node="${2:-k3s-1}"                              # qualquer no serve: todos tem a API
    "$0" untunnel >/dev/null 2>&1 || true
    nohup gcloud compute start-iap-tunnel "$node" 6443 --local-host-port=localhost:6443 \
      --zone "$(zone_of "$node")" --project "$PROJECT" >/tmp/iap-tunnel.log 2>&1 &
    echo $! > "$PIDFILE"
    sleep 4
    echo "Tunel para $node em localhost:6443 (pid $(cat "$PIDFILE")). Log: /tmp/iap-tunnel.log"
    ;;
  untunnel)
    if [ -f "$PIDFILE" ]; then kill "$(cat "$PIDFILE")" 2>/dev/null || true; rm -f "$PIDFILE"; echo "Tunel encerrado."; fi
    ;;
  unseal)
    VAULT_INIT_FILE="$VAULT_KEYS" "$(dirname "$0")/vault-unseal.sh"
    ;;
  *)
    echo "uso: $0 {status|start|stop|tunnel [no]|untunnel|unseal}" >&2; exit 1 ;;
esac
