#!/usr/bin/env bash
# Nạp secret của một môi trường vào Vault và cho External Secrets quyền đọc. Chạy lại được nhiều lần.
# Vault của lab chạy chế độ dev, mất dữ liệu khi pod khởi động lại: Secret đã có trong Kubernetes
# thì nạp lại đúng giá trị cũ, vì sinh mới sẽ lệch với mật khẩu trong database.
# Không in giá trị nào ra màn hình. Usage: seed-secrets.sh <dev|staging>
set -euo pipefail
ENV="${1:?dev hoặc staging}"; [[ "$ENV" == dev || "$ENV" == staging ]] || { echo "Chỉ nhận dev hoặc staging" >&2; exit 1; }
CTX=kind-k8s-lab; NS="bank-$ENV"
k() { kubectl --context "$CTX" "$@"; }
vault() { k -n vault exec -i vault-0 -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=root vault "$@"; }

value() { # value <secret trong Kubernetes> <key>: giá trị đang dùng, hoặc sinh mới
  local current
  current="$(k -n "$NS" get secret "$1" --ignore-not-found -o "go-template={{index .data \"$2\"}}")"
  if [[ -n "$current" && "$current" != "<no value>" ]]; then echo "$current" | base64 -d; else openssl rand -hex 24; fi
}

vault secrets list -format=json < /dev/null | grep -q "\"$NS/\"" || vault secrets enable -path="$NS" kv-v2 < /dev/null
vault auth list -format=json < /dev/null | grep -q '"kubernetes/"' || vault auth enable kubernetes < /dev/null
vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc < /dev/null
echo "path \"$NS/data/*\" { capabilities = [\"read\"] }" | vault policy write "$NS" -
vault write "auth/kubernetes/role/$NS" bound_service_account_names=vault-reader \
  bound_service_account_namespaces="$NS" policies="$NS" ttl=10m audience= < /dev/null

json="{"
for role in party_owner party_svc account_owner account_svc ledger_owner ledger_svc payment_owner payment_svc eod_owner eod_svc iam kyc keycloak; do json+="\"$role\":\"$(value "db-${role//_/-}" password)\","; done
echo "${json%,}}" | vault kv put -mount="$NS" db - > /dev/null
echo "{\"admin_password\":\"$(value keycloak-config KC_BOOTSTRAP_ADMIN_PASSWORD)\",\"iam_client_secret\":\"$(value keycloak-config IAM_CLIENT_SECRET)\"}" |
  vault kv put -mount="$NS" keycloak - > /dev/null
echo "OK: đã nạp secret cho $NS"
