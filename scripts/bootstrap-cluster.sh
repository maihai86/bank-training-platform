#!/usr/bin/env bash
# Dựng nền cho GitOps trên một cluster kind đã có: ArgoCD, Envoy Gateway, External Secrets, Vault,
# rồi nạp secret cho dev và áp root app. Từ đó ArgoCD tự dựng mọi thứ còn lại.
# Chạy lại được nhiều lần: thành phần nào đã cài thì giữ nguyên, không nâng cấp.
# Usage: bootstrap-cluster.sh        Cần kubectl, helm, openssl.
set -euo pipefail
CTX=kind-k8s-lab
ARGOCD_VERSION=v3.3.5
ENVOY_GATEWAY_VERSION=v1.9.1
EXTERNAL_SECRETS_VERSION=2.15.0
VAULT_CHART_VERSION=0.34.1

ROOT="$(cd "$(dirname "$0")/.." && { pwd -W 2>/dev/null || pwd; })"   # pwd -W: đường dẫn D:/... cho kubectl trên Windows
# Không đọc danh sách repo Helm của máy: cache của repo khác bị thiếu cũng làm lệnh cài lỗi
export HELM_REPOSITORY_CONFIG="$ROOT/.helm-repositories-unused.yaml"
k() { kubectl --context "$CTX" "$@"; }
step() { printf '\n== %s\n' "$*"; }

k get nodes > /dev/null || { echo "Không thấy cluster. Tạo bằng: kind create cluster --name k8s-lab" >&2; exit 1; }

step "ArgoCD"
if k -n argocd get deploy argocd-server > /dev/null 2>&1; then
  echo "đã có: $(k -n argocd get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[0].image}')"
else
  k create namespace argocd --dry-run=client -o yaml | k apply -f -
  # server-side: CRD ApplicationSet vượt giới hạn annotation của cách apply thường
  k apply -n argocd --server-side --force-conflicts \
    -f "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml"
fi
# Init container dùng `ln -s`: node khởi động lại thì symlink cũ vẫn còn và pod kẹt mãi. Đổi sang `ln -sf`.
args="$(k -n argocd get deploy argocd-repo-server -o jsonpath='{.spec.template.spec.initContainers[0].args[0]}')"
if [[ "$args" == *"/bin/ln -s "* ]]; then
  k -n argocd patch deploy argocd-repo-server --type=json \
    -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/initContainers/0/args/0\",\"value\":\"${args//\/bin\/ln -s //bin/ln -sf }\"}]"
fi
for d in argocd-server argocd-repo-server argocd-applicationset-controller; do
  k -n argocd rollout status "deploy/$d" --timeout=300s
done

chart() { # chart <release> <namespace> <helm install args...>
  local release="$1" ns="$2"; shift 2
  step "$release"
  if helm --kube-context "$CTX" status "$release" -n "$ns" > /dev/null 2>&1; then echo "đã có"; return; fi
  helm --kube-context "$CTX" install "$release" "$@" -n "$ns" --create-namespace --wait --timeout 5m
}
chart eg envoy-gateway-system oci://docker.io/envoyproxy/gateway-helm --version "$ENVOY_GATEWAY_VERSION"
k apply -f - <<'EOF'
apiVersion: gateway.networking.k8s.io/v1
kind: GatewayClass
metadata:
  name: eg
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
EOF
chart external-secrets external-secrets external-secrets \
  --repo https://charts.external-secrets.io --version "$EXTERNAL_SECRETS_VERSION"
# Chế độ dev: dữ liệu nằm trong RAM, chỉ dùng cho lab
chart vault vault vault --repo https://helm.releases.hashicorp.com --version "$VAULT_CHART_VERSION" \
  --set server.dev.enabled=true --set server.dev.devRootToken=root --set injector.enabled=false

step "Secret cho dev"
bash "$ROOT/scripts/seed-secrets.sh" dev

step "Root app"
k apply -f "$ROOT/gitops/bootstrap/root-app.yaml"
echo
echo "Xong. Theo dõi: kubectl --context $CTX -n argocd get applications"
