#!/usr/bin/env bash
set -uo pipefail

KEYS_FILE="${VAULT_INIT_FILE:-$HOME/vault-init.json}"
NS=vault

[ -f "$KEYS_FILE" ] || { echo "Arquivo de chaves nao encontrado: $KEYS_FILE"; exit 1; }

for p in vault-0 vault-1 vault-2; do
  sealed=$(kubectl -n "$NS" exec "$p" -- vault status -format=json 2>/dev/null | jq -r '.sealed // "unknown"')
  if [ "$sealed" = "false" ]; then
    echo "$p: ja destravado"
    continue
  fi
  echo "$p: destravando..."
  for i in 0 1; do
    kubectl -n "$NS" exec "$p" -- vault operator unseal \
      "$(jq -r ".unseal_keys_b64[$i]" "$KEYS_FILE")" > /dev/null
  done
done

kubectl -n "$NS" get pods