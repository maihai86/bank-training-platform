# GitOps trên kind — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ArgoCD deploy 9 image đã ký lên `bank-dev` và `bank-staging` trong cluster `k8s-lab`, mọi thay đổi đi qua Git.

**Architecture:** Repo `bank-training-platform` thêm thư mục `gitops/`. Root app sinh ra operator, dữ liệu và ứng dụng cho từng môi trường. Workflow kéo digest mới từ GHCR vào dev sau khi kiểm chữ ký; PR copy digest từ dev sang staging.

**Tech Stack:** ArgoCD 3.3.5 (có sẵn), Kustomize 5.8, CloudNativePG 1.30.2 (chart 0.29.2), Strimzi 1.4.0 / Kafka 4.4.0, cert-manager 1.22.0, Envoy Gateway 1.9.1 (có sẵn), External Secrets 2.15 + Vault (có sẵn), Keycloak 26.0.7, Kyverno 1.19.2 (có sẵn).

**Spec:** [2026-12-24-gitops-kind-design.md](../specs/2026-12-24-gitops-kind-design.md)

---

## Quy tắc khi thực thi

- **Không xóa:** không `rm`, `git clean`, `kubectl delete`, `helm uninstall`, `docker rmi`, `prune`. Chỉ được `docker rm` / `docker run --rm` với container do mình tạo. Thứ cần xóa thì đưa lệnh cho user.
- **User tự commit và push.** Thực thi dừng ở mỗi chỗ "User commit và push", rồi kiểm sau khi user báo đã push.
- **`curl` bị chặn** trong phiên Claude, nên `scripts/e2e-transfer.sh` do **user chạy** rồi báo kết quả.
- Mọi lệnh `kubectl` dùng `--context kind-k8s-lab`; ví dụ dưới đây viết tắt là `k`: `k() { kubectl --context kind-k8s-lab "$@"; }`
- Không sửa Vault, Kyverno, monitoring và các lab khác đang chạy trên cluster.

## Đã kiểm trước khi viết plan (2026-12-24)

| Kiểm | Kết quả |
|---|---|
| Render 20 overlay, kiểm schema bằng CRD của đúng phiên bản sẽ cài | 83 custom resource và 85 resource chuẩn hợp lệ; bộ kiểm bắt được lỗi cài thử |
| `--migrate` cho IAM, KYC với PostgreSQL 18 | Tạo đủ bảng; chạy lần hai không lỗi |
| Keycloak với cấu hình trong plan | Sẵn sàng sau 23 giây, dùng khoảng 640 MB; `iss` cố định; secret của IAM lấy từ biến môi trường |
| `kustomize edit set image` | Thay đúng digest |

**Chưa kiểm được, chỉ biết khi chạy thật:** Kafka ở Pod Security `restricted`, ArgoCD so sánh resource của operator, NetworkPolicy, policy Kyverno, và ba workflow trên GitHub.

## Khác với spec

- Keycloak **không mở qua gateway**: giao diện chưa gọi tới Keycloak. E2E lấy token bằng port-forward.
- NetworkPolicy chặn mặc định **chiều vào**; chiều ra để mở.
- Thứ tự sync dựa vào **retry của ArgoCD**, không dùng sync wave giữa các Application: thứ chưa đủ điều kiện sẽ tự thử lại.
- Thêm `pg_hba`: mỗi role chỉ vào được database của mình.

---

### Task 1: Root app, operator, CA và gateway

**Files:** Create `gitops/bootstrap/root-app.yaml`, `gitops/argocd/{projects,platform}.yaml`, `gitops/platform/{kustomization,ca,gateway}.yaml`

- [ ] **Step 1: Tạo các file**

`gitops/bootstrap/root-app.yaml`

````yaml
# Apply tay đúng một lần: kubectl apply -f gitops/bootstrap/root-app.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: bank-root
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/maihai86/bank-training-platform.git
    targetRevision: master
    path: gitops/argocd
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      selfHeal: true
      prune: false   # gỡ nhầm một file không được kéo theo cả môi trường
````

`gitops/argocd/projects.yaml`

````yaml
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: bank-platform
  namespace: argocd
spec:
  description: Operator và cấu hình dùng chung cả cluster
  sourceRepos: ["*"]
  destinations:
    - server: https://kubernetes.default.svc
      namespace: cert-manager
    - server: https://kubernetes.default.svc
      namespace: cnpg-system
    - server: https://kubernetes.default.svc
      namespace: strimzi
    - server: https://kubernetes.default.svc
      namespace: bank-gateway
    - server: https://kubernetes.default.svc
      namespace: kube-system
  clusterResourceWhitelist:
    - {group: "*", kind: "*"}
---
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: bank-dev
  namespace: argocd
spec:
  description: Môi trường dev, chỉ được deploy vào bank-dev
  sourceRepos: ["*"]
  destinations:
    - server: https://kubernetes.default.svc
      namespace: bank-dev
  clusterResourceWhitelist:
    - {group: "", kind: "Namespace"}
---
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: bank-staging
  namespace: argocd
spec:
  description: Môi trường staging, chỉ được deploy vào bank-staging
  sourceRepos: ["*"]
  destinations:
    - server: https://kubernetes.default.svc
      namespace: bank-staging
  clusterResourceWhitelist:
    - {group: "", kind: "Namespace"}
````

`gitops/argocd/platform.yaml`

````yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cert-manager
  namespace: argocd
  annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
spec:
  project: bank-platform
  source:
    repoURL: quay.io/jetstack/charts
    chart: cert-manager
    targetRevision: v1.22.0
    helm:
      valuesObject:
        crds: {enabled: true}
        resources: {requests: {cpu: 10m, memory: 64Mi}, limits: {memory: 128Mi}}
  destination:
    server: https://kubernetes.default.svc
    namespace: cert-manager
  syncPolicy:
    automated: {selfHeal: true, prune: false}
    syncOptions: [CreateNamespace=true, ServerSideApply=true]
    retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: cnpg
  namespace: argocd
  annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
spec:
  project: bank-platform
  source:
    repoURL: https://cloudnative-pg.github.io/charts
    chart: cloudnative-pg
    targetRevision: 0.29.2
    helm:
      valuesObject:
        resources: {requests: {cpu: 20m, memory: 100Mi}, limits: {memory: 256Mi}}
  destination:
    server: https://kubernetes.default.svc
    namespace: cnpg-system
  syncPolicy:
    automated: {selfHeal: true, prune: false}
    syncOptions: [CreateNamespace=true, ServerSideApply=true]
    retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: strimzi
  namespace: argocd
  annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
spec:
  project: bank-platform
  source:
    repoURL: quay.io/strimzi-helm
    chart: strimzi-kafka-operator
    targetRevision: 1.4.0
    helm:
      valuesObject:
        watchAnyNamespace: true   # bank-staging được tạo sau, liệt kê tên sẽ lỗi khi namespace chưa có
        resources: {requests: {cpu: 50m, memory: 256Mi}, limits: {memory: 384Mi}}
        extraEnvs:
          # Pod Kafka phải đạt Pod Security "restricted" của namespace
          - {name: STRIMZI_POD_SECURITY_PROVIDER_CLASS, value: restricted}
  destination:
    server: https://kubernetes.default.svc
    namespace: strimzi
  syncPolicy:
    automated: {selfHeal: true, prune: false}
    syncOptions: [CreateNamespace=true, ServerSideApply=true]
    retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
---
# Gateway, CA nội bộ, policy: áp sau khi CRD của các operator đã có (retry lo phần chờ)
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: bank-platform-config
  namespace: argocd
  annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
spec:
  project: bank-platform
  source:
    repoURL: https://github.com/maihai86/bank-training-platform.git
    targetRevision: master
    path: gitops/platform
  destination:
    server: https://kubernetes.default.svc
    namespace: bank-gateway
  syncPolicy:
    automated: {selfHeal: true, prune: false}
    syncOptions: [ServerSideApply=true, SkipDryRunOnMissingResource=true]
    retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
````

`gitops/platform/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ca.yaml
  - gateway.yaml
````

`gitops/platform/ca.yaml`

````yaml
# CA nội bộ: selfsigned → chứng chỉ CA → ClusterIssuer "bank-ca" cấp chứng chỉ cho mọi nơi
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: bank-selfsigned
spec:
  selfSigned: {}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: bank-ca
  namespace: cert-manager   # ClusterIssuer đọc Secret của CA ở namespace này
spec:
  isCA: true
  commonName: bank-training-ca
  secretName: bank-ca
  duration: 87600h
  privateKey: {algorithm: ECDSA, size: 256}
  issuerRef: {name: bank-selfsigned, kind: ClusterIssuer}
---
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: bank-ca
spec:
  ca:
    secretName: bank-ca
````

`gitops/platform/gateway.yaml`

````yaml
apiVersion: v1
kind: Namespace
metadata:
  name: bank-gateway
---
# kind không có LoadBalancer: để ClusterIP, vào bằng port-forward
apiVersion: gateway.envoyproxy.io/v1alpha1
kind: EnvoyProxy
metadata:
  name: bank
  namespace: bank-gateway
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyService: {type: ClusterIP}
      envoyDeployment:
        container:
          resources: {requests: {cpu: 20m, memory: 64Mi}, limits: {memory: 256Mi}}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: bank-gateway-tls
  namespace: bank-gateway
spec:
  secretName: bank-gateway-tls
  dnsNames: [dev.bank.localhost, staging.bank.localhost]
  issuerRef: {name: bank-ca, kind: ClusterIssuer}
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: bank
  namespace: bank-gateway
spec:
  gatewayClassName: eg
  infrastructure:
    parametersRef: {group: gateway.envoyproxy.io, kind: EnvoyProxy, name: bank}
  listeners:
    - name: dev
      hostname: dev.bank.localhost
      port: 443
      protocol: HTTPS
      tls: {certificateRefs: [{name: bank-gateway-tls}]}
      allowedRoutes:
        namespaces: {from: Selector, selector: {matchLabels: {bank.training/env: dev}}}
    - name: staging
      hostname: staging.bank.localhost
      port: 443
      protocol: HTTPS
      tls: {certificateRefs: [{name: bank-gateway-tls}]}
      allowedRoutes:
        namespaces: {from: Selector, selector: {matchLabels: {bank.training/env: staging}}}
````

- [ ] **Step 2: Kiểm render**

Run: `kubectl kustomize gitops/platform | grep -c '^kind:'`
Expected: `7`

- [ ] **Step 3:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops
```
```bash
git commit -m "feat(gitops): root app, operators, CA and gateway"
```
```bash
git push
```

- [ ] **Step 4: Áp root app (một lần duy nhất)**

Run: `k apply -f gitops/bootstrap/root-app.yaml`
Expected: `application.argoproj.io/bank-root created`

- [ ] **Step 5: Chờ và kiểm**

```bash
k -n argocd get applications
k get pods -n cert-manager; k get pods -n cnpg-system; k get pods -n strimzi
k get clusterissuer bank-ca; k -n bank-gateway get gateway bank
```
Expected: `bank-root`, `cert-manager`, `cnpg`, `strimzi`, `bank-platform-config` đều `Synced`/`Healthy`; issuer `READY=True`; gateway `PROGRAMMED=True`. `bank-platform-config` có thể lỗi vài lần đầu trong lúc chờ CRD của cert-manager.

---

### Task 2: Secret và dữ liệu cho dev

**Files:** Create `scripts/seed-secrets.sh`, `gitops/argocd/data.yaml`, `gitops/data/base/*`, `gitops/data/overlays/dev/*`

- [ ] **Step 1: Tạo script nạp secret**

`scripts/seed-secrets.sh`

````bash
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
````

- [ ] **Step 2: Chạy và kiểm Vault chỉ có tên, không in giá trị**

```bash
bash scripts/seed-secrets.sh dev
k -n vault exec vault-0 -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN=root vault kv list bank-dev
```
Expected: `OK: đã nạp secret cho bank-dev`; danh sách có `db` và `keycloak`.

- [ ] **Step 3: Chép hai file realm**

`cbs-realm.json` chép nguyên văn. `banking-realm.json` thay client secret của `iam-service` bằng placeholder để dùng giá trị sinh ngẫu nhiên.

```bash
cd /d/workspace/banking_training_new
mkdir -p bank-training-platform/gitops/data/base/realms
cp backend-core-banking/docker/keycloak/cbs-realm.json bank-training-platform/gitops/data/base/realms/
PYTHONUTF8=1 python - <<'E'
import json, re
text = open('docker/keycloak/banking-realm.json', encoding='utf-8').read()
start = text.index('"secret"', text.index('"iam-service"'))
text = text[:start] + re.sub(r'"secret": "[^"]*"', '"secret": "${IAM_CLIENT_SECRET}"', text[start:], count=1)
assert [c['secret'] for c in json.loads(text)['clients'] if c['clientId'] == 'iam-service'] == ['${IAM_CLIENT_SECRET}']
open('bank-training-platform/gitops/data/base/realms/banking-realm.json', 'w', encoding='utf-8', newline='\n').write(text)
E
```

- [ ] **Step 4: Tạo manifest dữ liệu**

`gitops/data/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - secret-store.yaml
  - database-secrets.yaml
  - app-secrets.yaml
  - postgres.yaml
  - kafka.yaml
  - redis.yaml
  - azurite.yaml
  - keycloak.yaml
  - network-policies.yaml
configMapGenerator:
  - name: keycloak-realms
    files: [realms/cbs-realm.json, realms/banking-realm.json]
````

`gitops/data/base/secret-store.yaml`

````yaml
# Đọc Vault bằng danh tính của ServiceAccount, không có token nào phải lưu
apiVersion: v1
kind: ServiceAccount
metadata:
  name: vault-reader
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault
spec:
  provider:
    vault:
      server: http://vault.vault.svc:8200
      path: ENV      # overlay thay bằng bank-dev / bank-staging
      version: v2
      auth:
        kubernetes:
          mountPath: kubernetes
          role: ENV
          serviceAccountRef: {name: vault-reader}
````

`gitops/data/base/database-secrets.yaml`

````yaml
# Mỗi role database một Secret kiểu basic-auth, CloudNativePG đọc để đặt mật khẩu cho role
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-party-owner
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: party_owner, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: party_owner}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-party-svc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: party_svc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: party_svc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-account-owner
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: account_owner, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: account_owner}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-account-svc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: account_svc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: account_svc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-ledger-owner
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: ledger_owner, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: ledger_owner}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-ledger-svc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: ledger_svc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: ledger_svc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-payment-owner
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: payment_owner, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: payment_owner}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-payment-svc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: payment_svc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: payment_svc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-eod-owner
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: eod_owner, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: eod_owner}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-eod-svc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: eod_svc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: eod_svc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-iam
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: iam, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: iam}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-kyc
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: kyc, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: kyc}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-keycloak
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      type: kubernetes.io/basic-auth
      metadata: {labels: {cnpg.io/reload: "true"}}
      data: {username: keycloak, password: "{{ .password }}"}
  data:
    - secretKey: password
      remoteRef: {key: db, property: keycloak}
````

`gitops/data/base/app-secrets.yaml`

````yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: keycloak-config
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      data:
        KC_BOOTSTRAP_ADMIN_PASSWORD: "{{ .admin }}"
        IAM_CLIENT_SECRET: "{{ .iam }}"
  data:
    - {secretKey: admin, remoteRef: {key: keycloak, property: admin_password}}
    - {secretKey: iam, remoteRef: {key: keycloak, property: iam_client_secret}}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: iam-config
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      data:
        ConnectionStrings__Default: "Host=pg-rw;Database=iam;Username=iam;Password={{ .db }};SSL Mode=Require"
        Keycloak__ClientSecret: "{{ .iam }}"
  data:
    - {secretKey: db, remoteRef: {key: db, property: iam}}
    - {secretKey: iam, remoteRef: {key: keycloak, property: iam_client_secret}}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: kyc-config
spec:
  refreshInterval: 5m
  secretStoreRef: {name: vault, kind: SecretStore}
  target:
    template:
      data:
        ConnectionStrings__Default: "Host=pg-rw;Database=kyc;Username=kyc;Password={{ .db }};SSL Mode=Require"
  data:
    - {secretKey: db, remoteRef: {key: db, property: kyc}}
````

`gitops/data/base/postgres.yaml`

````yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: pg
spec:
  instances: 1
  storage: {size: 2Gi}
  resources: {requests: {cpu: 50m, memory: 256Mi}, limits: {memory: 512Mi}}
  postgresql:
    parameters: {shared_buffers: 96MB, max_connections: "150"}
    # Mỗi role chỉ vào được database của mình
    pg_hba:
      - host party party_owner,party_svc all scram-sha-256
      - host account account_owner,account_svc all scram-sha-256
      - host ledger ledger_owner,ledger_svc all scram-sha-256
      - host payment payment_owner,payment_svc all scram-sha-256
      - host eod eod_owner,eod_svc all scram-sha-256
      - host iam iam all scram-sha-256
      - host kyc kyc all scram-sha-256
      - host keycloak keycloak all scram-sha-256
      - host all all all reject
  managed:
    roles:
      - {name: party_owner, login: true, passwordSecret: {name: db-party-owner}}
      - {name: party_svc, login: true, passwordSecret: {name: db-party-svc}}
      - {name: account_owner, login: true, passwordSecret: {name: db-account-owner}}
      - {name: account_svc, login: true, passwordSecret: {name: db-account-svc}}
      - {name: ledger_owner, login: true, passwordSecret: {name: db-ledger-owner}}
      - {name: ledger_svc, login: true, passwordSecret: {name: db-ledger-svc}}
      - {name: payment_owner, login: true, passwordSecret: {name: db-payment-owner}}
      - {name: payment_svc, login: true, passwordSecret: {name: db-payment-svc}}
      - {name: eod_owner, login: true, passwordSecret: {name: db-eod-owner}}
      - {name: eod_svc, login: true, passwordSecret: {name: db-eod-svc}}
      - {name: iam, login: true, passwordSecret: {name: db-iam}}
      - {name: kyc, login: true, passwordSecret: {name: db-kyc}}
      - {name: keycloak, login: true, passwordSecret: {name: db-keycloak}}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: party
spec: {name: party, owner: party_owner, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: account
spec: {name: account, owner: account_owner, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: ledger
spec: {name: ledger, owner: ledger_owner, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: payment
spec: {name: payment, owner: payment_owner, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: eod
spec: {name: eod, owner: eod_owner, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: iam
spec: {name: iam, owner: iam, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: kyc
spec: {name: kyc, owner: kyc, cluster: {name: pg}, databaseReclaimPolicy: retain}
---
apiVersion: postgresql.cnpg.io/v1
kind: Database
metadata:
  name: keycloak
spec: {name: keycloak, owner: keycloak, cluster: {name: pg}, databaseReclaimPolicy: retain}
````

`gitops/data/base/kafka.yaml`

````yaml
apiVersion: kafka.strimzi.io/v1
kind: KafkaNodePool
metadata:
  name: dual
  labels: {strimzi.io/cluster: kafka}
spec:
  replicas: 1
  roles: [controller, broker]
  storage:
    type: jbod
    volumes:
      - {id: 0, type: persistent-claim, size: 2Gi, deleteClaim: false, kraftMetadata: shared}
  jvmOptions: {"-Xms": 256m, "-Xmx": 512m}
  resources: {requests: {cpu: 100m, memory: 640Mi}, limits: {memory: 1Gi}}
---
apiVersion: kafka.strimzi.io/v1
kind: Kafka
metadata:
  name: kafka
spec:
  kafka:
    version: 4.4.0
    listeners:
      - name: plain
        port: 9092
        type: internal
        tls: false
        networkPolicyPeers:
          - podSelector: {matchLabels: {access/kafka: "true"}}
    # Một broker nên mọi hệ số nhân bản đều là 1
    config:
      offsets.topic.replication.factor: 1
      transaction.state.log.replication.factor: 1
      transaction.state.log.min.isr: 1
      default.replication.factor: 1
      min.insync.replicas: 1
      auto.create.topics.enable: true
````

`gitops/data/base/redis.yaml`

````yaml
# Cache phiên đăng nhập: mất khi pod khởi động lại, chấp nhận được ở lab
apiVersion: apps/v1
kind: Deployment
metadata:
  name: redis
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app.kubernetes.io/name: redis}}
  template:
    metadata:
      labels: {app.kubernetes.io/name: redis}
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext: {runAsNonRoot: true, runAsUser: 999, fsGroup: 999, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: redis
          image: redis:7.4-alpine
          args: ["redis-server", "--save", "", "--appendonly", "no"]
          ports: [{containerPort: 6379}]
          readinessProbe: {tcpSocket: {port: 6379}}
          resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: data, mountPath: /data}, {name: tmp, mountPath: /tmp}]
      volumes: [{name: data, emptyDir: {}}, {name: tmp, emptyDir: {}}]
---
apiVersion: v1
kind: Service
metadata:
  name: redis
spec:
  selector: {app.kubernetes.io/name: redis}
  ports: [{port: 6379}]
````

`gitops/data/base/azurite.yaml`

````yaml
# Giả lập Azure Blob cho KYC
apiVersion: apps/v1
kind: Deployment
metadata:
  name: azurite
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app.kubernetes.io/name: azurite}}
  template:
    metadata:
      labels: {app.kubernetes.io/name: azurite}
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext: {runAsNonRoot: true, runAsUser: 1000, fsGroup: 1000, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: azurite
          image: mcr.microsoft.com/azure-storage/azurite:3.33.0
          args: ["azurite-blob", "--blobHost", "0.0.0.0", "--location", "/data", "--skipApiVersionCheck"]
          ports: [{containerPort: 10000}]
          readinessProbe: {tcpSocket: {port: 10000}}
          resources: {requests: {cpu: 10m, memory: 64Mi}, limits: {memory: 192Mi}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: data, mountPath: /data}, {name: tmp, mountPath: /tmp}]
      volumes: [{name: data, emptyDir: {}}, {name: tmp, emptyDir: {}}]
---
apiVersion: v1
kind: Service
metadata:
  name: azurite
spec:
  selector: {app.kubernetes.io/name: azurite}
  ports: [{port: 10000}]
````

`gitops/data/base/keycloak.yaml`

````yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: keycloak-tls
spec:
  secretName: keycloak-tls
  dnsNames: [keycloak]
  issuerRef: {name: bank-ca, kind: ClusterIssuer}
  # Truststore cho service Java. Chỉ chứa CA (công khai), nên mật khẩu này không phải bí mật
  keystores:
    pkcs12: {create: true, password: changeit, profile: Modern2023}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: keycloak
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector: {matchLabels: {app.kubernetes.io/name: keycloak}}
  template:
    metadata:
      labels: {app.kubernetes.io/name: keycloak, access/postgres: "true"}
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext: {runAsNonRoot: true, runAsUser: 1000, fsGroup: 1000, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: keycloak
          image: quay.io/keycloak/keycloak:26.0.7
          args: [start, --import-realm]
          env:
            - {name: KC_DB, value: postgres}
            - {name: KC_DB_URL, value: "jdbc:postgresql://pg-rw:5432/keycloak"}
            - {name: KC_DB_USERNAME, value: keycloak}
            - {name: KC_DB_PASSWORD, valueFrom: {secretKeyRef: {name: db-keycloak, key: password}}}
            - {name: KC_BOOTSTRAP_ADMIN_USERNAME, value: admin}
            - {name: KC_HOSTNAME, value: "https://auth.ENV.bank.localhost:8443"}   # thành "iss" của token
            - {name: KC_HOSTNAME_BACKCHANNEL_DYNAMIC, value: "true"}               # pod gọi qua https://keycloak:8443
            - {name: KC_HTTPS_CERTIFICATE_FILE, value: /tls/tls.crt}
            - {name: KC_HTTPS_CERTIFICATE_KEY_FILE, value: /tls/tls.key}
            - {name: KC_HEALTH_ENABLED, value: "true"}
            - {name: KC_CACHE, value: local}
          envFrom:
            - secretRef: {name: keycloak-config}
          ports: [{containerPort: 8443}, {containerPort: 9000}]
          startupProbe:
            httpGet: {path: /health/ready, port: 9000, scheme: HTTPS}
            periodSeconds: 5
            failureThreshold: 60
          readinessProbe:
            httpGet: {path: /health/ready, port: 9000, scheme: HTTPS}
          resources: {requests: {cpu: 100m, memory: 512Mi}, limits: {memory: 1Gi}}
          # Keycloak tự build cấu hình lúc start nên cần ghi vào /opt/keycloak
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
          volumeMounts:
            - {name: tls, mountPath: /tls, readOnly: true}
            - {name: realms, mountPath: /opt/keycloak/data/import, readOnly: true}
      volumes:
        - name: tls
          secret: {secretName: keycloak-tls, items: [{key: tls.crt, path: tls.crt}, {key: tls.key, path: tls.key}]}
        - name: realms
          configMap: {name: keycloak-realms}
---
apiVersion: v1
kind: Service
metadata:
  name: keycloak
spec:
  selector: {app.kubernetes.io/name: keycloak}
  ports: [{port: 8443}]
````

`gitops/data/base/network-policies.yaml`

````yaml
# Chặn mọi kết nối vào, rồi mở đúng đường gọi. Kafka tự khai trong kafka.yaml (networkPolicyPeers).
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
spec:
  podSelector: {}
  policyTypes: [Ingress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-pg
spec:
  podSelector: {matchLabels: {cnpg.io/cluster: pg}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {access/postgres: "true"}}
      ports: [{port: 5432}]
---
# Operator đọc trạng thái instance qua cổng 8000
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-pg-operator
spec:
  podSelector: {matchLabels: {cnpg.io/cluster: pg}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: cnpg-system}}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-redis
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: redis}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {access/redis: "true"}}
      ports: [{port: 6379}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-azurite
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: azurite}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {access/azurite: "true"}}
      ports: [{port: 10000}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-keycloak
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: keycloak}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {access/keycloak: "true"}}
      ports: [{port: 8443}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-ledger-service
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: ledger-service}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app.kubernetes.io/name: account-service}}
        - podSelector: {matchLabels: {app.kubernetes.io/name: payment-service}}
        - podSelector: {matchLabels: {app.kubernetes.io/name: eod-recon-service}}
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-payment-service
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: payment-service}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}}
        - podSelector: {matchLabels: {app.kubernetes.io/name: rail-simulator}}
        - podSelector: {matchLabels: {app.kubernetes.io/name: eod-recon-service}}
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-rail-simulator
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: rail-simulator}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector: {matchLabels: {app.kubernetes.io/name: payment-service}}
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-iam-service
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: iam-service}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}}
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-kyc-service
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: kyc-service}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}}
      ports: [{port: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-identity-mfe
spec:
  podSelector: {matchLabels: {app.kubernetes.io/name: identity-mfe}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: envoy-gateway-system}}
      ports: [{port: 8080}]
````

`gitops/data/overlays/dev/namespace.yaml`

````yaml
apiVersion: v1
kind: Namespace
metadata:
  name: bank-dev
  labels:
    bank.training/env: dev
    pod-security.kubernetes.io/enforce: restricted
````

`gitops/data/overlays/dev/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: bank-dev
resources:
  - namespace.yaml
  - ../../base
configMapGenerator:
  # Cấu hình riêng của môi trường, service Java đọc bằng envFrom
  - name: bank-env
    options: {disableNameSuffixHash: true}
    literals:
      - SPRING_SECURITY_OAUTH2_RESOURCESERVER_JWT_ISSUERURI=https://auth.dev.bank.localhost:8443/realms/cbs
patches:
  - target: {kind: SecretStore, name: vault}
    patch: |
      - {op: replace, path: /spec/provider/vault/path, value: bank-dev}
      - {op: replace, path: /spec/provider/vault/auth/kubernetes/role, value: bank-dev}
  - target: {kind: Deployment, name: keycloak}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: keycloak}
      spec:
        template:
          spec:
            containers:
              - name: keycloak
                env:
                  - {name: KC_HOSTNAME, value: "https://auth.dev.bank.localhost:8443"}
````

`gitops/argocd/data.yaml`

````yaml
# Mỗi môi trường một Application cho namespace, database, Kafka, Redis, Keycloak, secret, network policy.
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: bank-data
  namespace: argocd
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  generators:
    - git:
        repoURL: https://github.com/maihai86/bank-training-platform.git
        revision: master
        directories:
          - path: gitops/data/overlays/*
  syncPolicy:
    preserveResourcesOnDeletion: true   # xoá Application không xoá dữ liệu
  template:
    metadata:
      name: 'data-{{ .path.basename }}'
      # Operator tự điền giá trị mặc định; so sánh phía server để không báo lệch giả
      annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
    spec:
      project: 'bank-{{ .path.basename }}'
      source:
        repoURL: https://github.com/maihai86/bank-training-platform.git
        targetRevision: master
        path: '{{ .path.path }}'
      destination:
        server: https://kubernetes.default.svc
        namespace: 'bank-{{ .path.basename }}'
      syncPolicy:
        automated: {selfHeal: true, prune: false}
        syncOptions: [ServerSideApply=true, SkipDryRunOnMissingResource=true, Prune=false]
        retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
````

- [ ] **Step 5: Kiểm render**

Run: `kubectl kustomize gitops/data/overlays/dev | grep -c '^kind: ExternalSecret'`
Expected: `16`

- [ ] **Step 6:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops scripts
```
```bash
git commit -m "feat(gitops): dev data services and secrets"
```
```bash
git push
```

- [ ] **Step 7: Kiểm trên cluster**

```bash
k -n argocd get application data-dev
k -n bank-dev get externalsecret,cluster,database,kafka,pods
```
Expected: 16 ExternalSecret `SecretSynced`; `cluster/pg` ở trạng thái `Cluster in healthy state`; 8 Database `APPLIED=true`; Kafka `READY=True`; các pod `pg-1`, `kafka-dual-0`, `redis`, `azurite`, `keycloak` đều `1/1`.

- [ ] **Step 8: Kiểm phân quyền database**

```bash
k -n bank-dev exec pg-1 -c postgres -- psql -U postgres -tAc "select type,database,user_name,auth_method from pg_hba_file_rules where auth_method='reject' or 'party'=any(database)"
```
Expected: có dòng `party` cho `{party_owner,party_svc}` với `scram-sha-256`, và dòng `reject` cho `all`.

---

### Task 3: Sáu service core banking lên dev

**Files:** Create `gitops/apps/_base/{common,java}/*`, `gitops/apps/<6 service>/{base,overlays/dev}/*`, `gitops/argocd/apps.yaml`

- [ ] **Step 1: Tạo base**

`gitops/apps/_base/common/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [deployment.yaml, service.yaml]
````

`gitops/apps/_base/common/deployment.yaml`

````yaml
# Khung chung của 9 service: mọi service nghe cổng 8080, không root, root filesystem chỉ đọc
apiVersion: apps/v1
kind: Deployment
metadata:
  name: app
spec:
  replicas: 1
  revisionHistoryLimit: 3
  strategy: {rollingUpdate: {maxUnavailable: 0, maxSurge: 1}}
  template:
    spec:
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: app
          image: app
          ports: [{name: http, containerPort: 8080}]
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: tmp, mountPath: /tmp}]
      volumes: [{name: tmp, emptyDir: {}}]
````

`gitops/apps/_base/common/service.yaml`

````yaml
apiVersion: v1
kind: Service
metadata:
  name: app
spec:
  ports: [{name: http, port: 8080, targetPort: http}]
````

`gitops/apps/_base/java/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../common]
patches:
  - path: deployment-patch.yaml
````

`gitops/apps/_base/java/deployment-patch.yaml`

````yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: app
spec:
  template:
    metadata:
      labels: {access/keycloak: "true"}
    spec:
      containers:
        - name: app
          env:
            - {name: SERVER_PORT, value: "8080"}
            - {name: SERVER_ADDRESS, value: 0.0.0.0}   # application.yml chỉ nghe 127.0.0.1; NetworkPolicy lo phần chặn
            - {name: SPRING_KAFKA_BOOTSTRAPSERVERS, value: "kafka-kafka-bootstrap:9092"}
            - {name: SPRING_SECURITY_OAUTH2_RESOURCESERVER_JWT_JWKSETURI, value: "https://keycloak:8443/realms/cbs/protocol/openid-connect/certs"}
            - {name: CBPOC_AUTH_TOKENURI, value: "https://keycloak:8443/realms/cbs/protocol/openid-connect/token"}
            - {name: CBPOC_LEDGER_BASEURL, value: "http://ledger-service:8080"}
            - {name: CBPOC_PAYMENT_BASEURL, value: "http://payment-service:8080"}
            - {name: CBPOC_RAIL_BASEURL, value: "http://rail-simulator:8080"}
            - {name: JAVA_TOOL_OPTIONS, value: "-Djavax.net.ssl.trustStore=/ca/truststore.p12 -Djavax.net.ssl.trustStorePassword=changeit"}
          envFrom:
            - configMapRef: {name: bank-env}
          startupProbe:
            httpGet: {path: /actuator/health/liveness, port: http}
            periodSeconds: 5
            failureThreshold: 60
          livenessProbe: {httpGet: {path: /actuator/health/liveness, port: http}}
          readinessProbe: {httpGet: {path: /actuator/health/readiness, port: http}}
          resources: {requests: {cpu: 50m, memory: 320Mi}, limits: {memory: 512Mi}}
          volumeMounts: [{name: ca, mountPath: /ca, readOnly: true}]
      volumes:
        - name: ca
          secret: {secretName: keycloak-tls, items: [{key: truststore.p12, path: truststore.p12}]}
````

- [ ] **Step 2: Tạo base của từng service**

`gitops/apps/party-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java]
labels:
  - pairs: {app.kubernetes.io/name: party-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/postgres: "true", access/kafka: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: SPRING_DATASOURCE_URL, value: "jdbc:postgresql://pg-rw:5432/party"}
                  - {name: SPRING_DATASOURCE_USERNAME, value: party_svc}
                  - {name: SPRING_DATASOURCE_PASSWORD, valueFrom: {secretKeyRef: {name: db-party-svc, key: password}}}
                  - {name: SPRING_LIQUIBASE_USER, value: party_owner}
                  - {name: SPRING_LIQUIBASE_PASSWORD, valueFrom: {secretKeyRef: {name: db-party-owner, key: password}}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "party-service"}]'
````

`gitops/apps/account-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java]
labels:
  - pairs: {app.kubernetes.io/name: account-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/postgres: "true", access/kafka: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: SPRING_DATASOURCE_URL, value: "jdbc:postgresql://pg-rw:5432/account"}
                  - {name: SPRING_DATASOURCE_USERNAME, value: account_svc}
                  - {name: SPRING_DATASOURCE_PASSWORD, valueFrom: {secretKeyRef: {name: db-account-svc, key: password}}}
                  - {name: SPRING_LIQUIBASE_USER, value: account_owner}
                  - {name: SPRING_LIQUIBASE_PASSWORD, valueFrom: {secretKeyRef: {name: db-account-owner, key: password}}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "account-service"}]'
````

`gitops/apps/ledger-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java]
labels:
  - pairs: {app.kubernetes.io/name: ledger-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/postgres: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: SPRING_DATASOURCE_URL, value: "jdbc:postgresql://pg-rw:5432/ledger"}
                  - {name: SPRING_DATASOURCE_USERNAME, value: ledger_svc}
                  - {name: SPRING_DATASOURCE_PASSWORD, valueFrom: {secretKeyRef: {name: db-ledger-svc, key: password}}}
                  - {name: SPRING_LIQUIBASE_USER, value: ledger_owner}
                  - {name: SPRING_LIQUIBASE_PASSWORD, valueFrom: {secretKeyRef: {name: db-ledger-owner, key: password}}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "ledger-service"}]'
````

`gitops/apps/payment-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java, route.yaml]
labels:
  - pairs: {app.kubernetes.io/name: payment-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/postgres: "true", access/kafka: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: SPRING_DATASOURCE_URL, value: "jdbc:postgresql://pg-rw:5432/payment"}
                  - {name: SPRING_DATASOURCE_USERNAME, value: payment_svc}
                  - {name: SPRING_DATASOURCE_PASSWORD, valueFrom: {secretKeyRef: {name: db-payment-svc, key: password}}}
                  - {name: SPRING_LIQUIBASE_USER, value: payment_owner}
                  - {name: SPRING_LIQUIBASE_PASSWORD, valueFrom: {secretKeyRef: {name: db-payment-owner, key: password}}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "payment-service"}]'
````

`gitops/apps/eod-recon-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java]
labels:
  - pairs: {app.kubernetes.io/name: eod-recon-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/postgres: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: SPRING_DATASOURCE_URL, value: "jdbc:postgresql://pg-rw:5432/eod"}
                  - {name: SPRING_DATASOURCE_USERNAME, value: eod_svc}
                  - {name: SPRING_DATASOURCE_PASSWORD, valueFrom: {secretKeyRef: {name: db-eod-svc, key: password}}}
                  - {name: SPRING_LIQUIBASE_USER, value: eod_owner}
                  - {name: SPRING_LIQUIBASE_PASSWORD, valueFrom: {secretKeyRef: {name: db-eod-owner, key: password}}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "eod-recon-service"}]'
````

`gitops/apps/rail-simulator/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/java]
labels:
  - pairs: {app.kubernetes.io/name: rail-simulator}
    includeSelectors: true
patches:
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "rail-simulator"}]'
````

`gitops/apps/payment-service/base/route.yaml`

````yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: payment-service
spec:
  parentRefs: [{name: bank, namespace: bank-gateway}]   # listener tự khớp theo label env của namespace
  rules:
    - matches:
        - path: {type: PathPrefix, value: /payments}
      backendRefs: [{name: payment-service, port: 8080}]
````

- [ ] **Step 3: Tạo overlay dev với digest hiện tại trên GHCR**

```bash
cd /d/workspace/banking_training_new/bank-training-platform
for s in party-service account-service ledger-service payment-service eod-recon-service rail-simulator; do
  image="ghcr.io/maihai86/bank-training-$s"
  digest="$(docker buildx imagetools inspect "$image:master" --format '{{.Manifest.Digest}}')"
  mkdir -p "gitops/apps/$s/overlays/dev"
  cat > "gitops/apps/$s/overlays/dev/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: bank-dev
resources:
- ../../base
images:
- name: app
  newName: $image
  digest: $digest
EOF
done
```

- [ ] **Step 4: Tạo ApplicationSet**

`gitops/argocd/apps.yaml`

````yaml
# Mỗi thư mục gitops/apps/<service>/overlays/<env> sinh một Application. Thêm service = thêm thư mục.
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: bank-apps
  namespace: argocd
spec:
  goTemplate: true
  goTemplateOptions: ["missingkey=error"]
  generators:
    - git:
        repoURL: https://github.com/maihai86/bank-training-platform.git
        revision: master
        directories:
          - path: gitops/apps/*/overlays/*
  template:
    metadata:
      name: '{{ index .path.segments 2 }}-{{ .path.basename }}'
      labels:
        env: '{{ .path.basename }}'
      annotations: {argocd.argoproj.io/compare-options: ServerSideDiff=true}
    spec:
      project: 'bank-{{ .path.basename }}'
      source:
        repoURL: https://github.com/maihai86/bank-training-platform.git
        targetRevision: master
        path: '{{ .path.path }}'
      destination:
        server: https://kubernetes.default.svc
        namespace: 'bank-{{ .path.basename }}'
      syncPolicy:
        automated: {selfHeal: true, prune: true}
        retry: {limit: 10, backoff: {duration: 10s, factor: 2, maxDuration: 3m}}
````

- [ ] **Step 5: Kiểm render, không còn digest rỗng**

```bash
for d in gitops/apps/*/overlays/dev; do kubectl kustomize "$d" | grep -E 'image: ghcr.io/.*@sha256:[0-9a-f]{64}$' || echo "LỖI $d"; done
```
Expected: 6 dòng `image:`, không có `LỖI`.

- [ ] **Step 6:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops
```
```bash
git commit -m "feat(gitops): core banking on dev"
```
```bash
git push
```

- [ ] **Step 7: Kiểm trên cluster**

Run: `k -n argocd get applications -l env=dev; k -n bank-dev get deploy`
Expected: 6 application `Synced`/`Healthy`; 6 deployment `1/1`. Java khởi động lần đầu có thể mất 1–2 phút.

---

### Task 4: E2E chuyển tiền ở dev

**Files:** Create `scripts/e2e-transfer.sh`

- [ ] **Step 1: Tạo script**

`scripts/e2e-transfer.sh`

````bash
#!/usr/bin/env bash
# Nghiệm thu một môi trường: mở tài khoản cho alice và bob, nạp tiền, chuyển tiền có gửi lặp, rồi kiểm sổ cái.
# Kịch bản lấy từ backend-core-banking/docker/e2e-p3.sh. Lệnh chuyển tiền đi qua gateway như khách hàng thật.
# Usage: e2e-transfer.sh <dev|staging>
set -euo pipefail
ENV="${1:?dev hoặc staging}"; NS="bank-$ENV"; CTX=kind-k8s-lab
ALICE=a11ce000-0000-4000-8000-000000000001   # user id cố định trong cbs-realm.json
BOB=b0b00000-0000-4000-8000-000000000002
k() { kubectl --context "$CTX" "$@"; }

ca="$(mktemp)"
k -n "$NS" get secret keycloak-tls -o 'go-template={{index .data "ca.crt"}}' | base64 -d > "$ca"
envoy="$(k -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=bank -o name)"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
forward() { k -n "$1" port-forward "$2" "$3" > /dev/null 2>&1 & pids+=($!); }
forward "$NS" svc/keycloak 19443:8443
forward "$NS" svc/payment-service 18084:8080
forward "$NS" svc/ledger-service 18083:8080
forward envoy-gateway-system "$envoy" 8443:443
sleep 4

PAY=http://localhost:18084; LEDGER=http://localhost:18083
HOST="$ENV.bank.localhost"; EDGE="https://$HOST:8443"
TOKEN_URL=https://keycloak:19443/realms/cbs/protocol/openid-connect/token
curl() { command curl --cacert "$ca" --resolve keycloak:19443:127.0.0.1 --resolve "$HOST:8443:127.0.0.1" "$@"; }
psql_in() { k -n "$NS" exec pg-1 -c postgres -- psql -U postgres -d "$1" -tAc "$2"; }
field() { sed -E "s/.*\"$1\":\"?([^\",}]*).*/\1/"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
expect() { [ "$2" = "$3" ] || fail "$1: expected $3, got $2"; echo "ok   $1 = $3"; }
uuid() { psql_in payment "SELECT gen_random_uuid()"; }  # Git Bash has no uuidgen
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

onboard() {
  printf '{"kycCaseId":"%s","userId":"%s","riskLevel":"Low","approvedAt":"%s"}\n' \
    "$(uuid)" "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" |
    k -n "$NS" exec -i kafka-dual-0 -c kafka -- bin/kafka-console-producer.sh --bootstrap-server localhost:9092 --topic kyc.approved
}
account_of() {
  psql_in payment "SELECT a.account_id FROM account_view a JOIN party_view p USING (party_id) WHERE p.user_id = '$1'"
}
available() {
  psql_in ledger "SELECT sum(b.available) FROM balances b JOIN ledger_accounts a ON a.id = b.ledger_account_id
                  WHERE a.code = '2101:CASA:$1'"
}

onboard "$ALICE"; onboard "$BOB"
for _ in $(seq 1 60); do
  a=$(account_of "$ALICE"); b=$(account_of "$BOB")
  [ -n "$a" ] && [ -n "$b" ] && break
  sleep 1
done
[ -n "$a" ] && [ -n "$b" ] || fail "accounts never reached payment-service"
echo "alice $a, bob $b"

user_token() {
  curl -fsS "$TOKEN_URL" -d grant_type=password -d client_id=channel-demo -d "username=$1" -d "password=$1" |
    field access_token
}
rail=$(curl -fsS "$TOKEN_URL" -d grant_type=client_credentials -d client_id=rail-simulator \
  -d client_secret=rail-simulator | field access_token)
alice=$(user_token alice); bob=$(user_token bob)
a0=$(available "$a"); b0=$(available "$b")

ref=$(uuid)
credit="{\"railRef\":\"$ref\",\"creditorAccountId\":\"$a\",\"amount\":1000000,\"currency\":\"VND\"}"
for i in 1 2; do
  expect "deposit, attempt $i" "$(status -X POST "$PAY/rail/credits" -H "Authorization: Bearer $rail" \
    -H 'Content-Type: application/json' -d "$credit")" 201
done
expect "alice after one deposit" "$(available "$a")" $((a0 + 1000000))

key=$(uuid)
transfer="{\"debtorAccountId\":\"$a\",\"creditorAccountId\":\"$b\",\"amount\":200000,\"currency\":\"VND\"}"
pay() { status -X POST "$EDGE/payments" -H "Authorization: Bearer $1" -H "Idempotency-Key: $key" \
  -H 'Content-Type: application/json' -d "$transfer"; }
for _ in 1 2 3 4 5; do pay "$alice" > /dev/null & done; wait
expect "transfer, retry after 5 parallel requests" "$(pay "$alice")" 201
expect "alice after one transfer and one fee" "$(available "$a")" $((a0 + 1000000 - 201000))
expect "bob after one transfer" "$(available "$b")" $((b0 + 200000))
order=$(psql_in payment "SELECT id FROM payment_orders WHERE idempotency_key = '$key'")
expect "ledger entries of the order" "$(psql_in ledger "SELECT count(*) FROM journal_entries WHERE order_ref = '$order'")" 1
expect "entry author" "$(psql_in ledger "SELECT created_by FROM journal_entries WHERE order_ref = '$order'")" payment-service

key=$(uuid)
expect "bob spending alice's money" "$(pay "$bob")" 404
expect "ledger without a token" "$(status -X POST "$LEDGER/ledger/entries" -H 'Content-Type: application/json' -d '{}')" 401
expect "ledger with a customer token" "$(status -X POST "$LEDGER/ledger/entries" -H "Authorization: Bearer $alice" \
  -H 'Content-Type: application/json' -d '{}')" 401
echo "OK: chuyển tiền đạt ở $NS"
````

- [ ] **Step 2: User chạy**

Run: `bash scripts/e2e-transfer.sh dev`
Expected: các dòng `ok`, kết thúc bằng `OK: chuyển tiền đạt ở bank-dev`. Lần đầu có thể chờ tới 60 giây để tài khoản được mở.

- [ ] **Step 3: User chạy lại lần hai**

Expected: vẫn đạt. Script so chênh lệch số dư nên không phụ thuộc dữ liệu cũ.

- [ ] **Step 4:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add scripts
```
```bash
git commit -m "test: e2e transfer on a gitops environment"
```
```bash
git push
```

---

### Task 5: Lệnh `--migrate` cho IAM và KYC

**Files:** Modify `backend-iam-service/src/IamService.Api/Program.cs`, `backend-kyc-service/src/KycService.Api/Program.cs`

- [ ] **Step 1: Chứng minh hiện tại chưa có**

Run: `grep -c -- --migrate backend-iam-service/src/IamService.Api/Program.cs backend-kyc-service/src/KycService.Api/Program.cs`
Expected: cả hai là `0`

- [ ] **Step 2: Sửa IAM.** Thêm hai `using` vào đầu file:

```csharp
using IamService.Infrastructure.Persistence.EfCore;
using Microsoft.EntityFrameworkCore;
```

Thêm ngay sau `var app = builder.Build();`:

```csharp
// Job migration lúc deploy: chạy migration rồi thoát, không mở cổng, không nối Kafka.
if (args.Contains("--migrate"))
{
    await using var scope = app.Services.CreateAsyncScope();
    await scope.ServiceProvider.GetRequiredService<IamDbContext>().Database.MigrateAsync();
    return;
}
```

- [ ] **Step 3: Sửa KYC.** Thêm hai `using`:

```csharp
using KycService.Infrastructure.Persistence.EfCore;
using Microsoft.EntityFrameworkCore;
```

Thêm ngay sau `var app = builder.Build();`:

```csharp
// Job migration lúc deploy: chạy migration rồi thoát, không mở cổng, không nối Kafka.
if (args.Contains("--migrate"))
{
    await using var scope = app.Services.CreateAsyncScope();
    await scope.ServiceProvider.GetRequiredService<KycDbContext>().Database.MigrateAsync();
    return;
}
```

- [ ] **Step 4: Chạy thử với PostgreSQL tạm**

```bash
cd /d/workspace/banking_training_new
docker run -d --rm --name bt-migrate-pg -e POSTGRES_PASSWORD=x -p 127.0.0.1:55999:5432 postgres:18-alpine
until docker exec bt-migrate-pg pg_isready -U postgres -q; do sleep 1; done
docker exec bt-migrate-pg psql -U postgres -qc "create database iam" -c "create database kyc"
export ASPNETCORE_ENVIRONMENT=Production Keycloak__Authority=https://keycloak:8443/realms/banking Redis__ConnectionString=redis:6379 Kafka__Bootstraps=kafka:9092 OpenTelemetry__Endpoint=http://otel:4317
CS="Host=localhost;Port=55999;Username=postgres;Password=x;Database="
for i in 1 2; do
  ConnectionStrings__Default="${CS}iam" dotnet run --no-launch-profile --project backend-iam-service/src/IamService.Api -- --migrate; echo "iam exit=$?"
  ConnectionStrings__Default="${CS}kyc" dotnet run --no-launch-profile --project backend-kyc-service/src/KycService.Api -- --migrate; echo "kyc exit=$?"
done
for d in iam kyc; do docker exec bt-migrate-pg psql -U postgres -d $d -tAc 'select count(*) from "__EFMigrationsHistory"'; done
docker stop bt-migrate-pg
```
Expected: bốn dòng `exit=0`, sau đó `1` và `1`.

- [ ] **Step 5: Chạy test của hai repo**

Run: `dotnet test IamService.slnx` trong `backend-iam-service`, `dotnet test KycService.slnx` trong `backend-kyc-service`
Expected: IAM 66/66, KYC 29/29.

- [ ] **Step 6: User commit và push hai repo** (từng dòng):

```bash
cd /d/workspace/banking_training_new/backend-iam-service
```
```bash
git commit -am "feat: add --migrate command for deploy job"
```
```bash
git push
```
```bash
cd /d/workspace/banking_training_new/backend-kyc-service
```
```bash
git commit -am "feat: add --migrate command for deploy job"
```
```bash
git push
```

- [ ] **Step 7: Chờ CI xanh ở cả hai repo.** Image mới phải có trên GHCR trước Task 6, nếu không Job migration sẽ khởi động nhầm ứng dụng thay vì migrate.

---

### Task 6: IAM, KYC và MFE lên dev

**Files:** Create `gitops/apps/_base/dotnet/*`, `gitops/apps/{iam-service,kyc-service,identity-mfe}/{base,overlays/dev}/*`

- [ ] **Step 1: Tạo base .NET và Job migration**

`gitops/apps/_base/dotnet/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../common, migrate-job.yaml]
patches:
  - path: deployment-patch.yaml
````

`gitops/apps/_base/dotnet/deployment-patch.yaml`

````yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: app
spec:
  template:
    metadata:
      labels: {access/postgres: "true", access/kafka: "true", access/keycloak: "true"}
    spec:
      containers:
        - name: app
          env:
            - {name: ASPNETCORE_ENVIRONMENT, value: Production}
            - {name: Kafka__Bootstraps, value: "kafka-kafka-bootstrap:9092"}
            - {name: Keycloak__Authority, value: "https://keycloak:8443/realms/banking"}
            - {name: OpenTelemetry__Endpoint, value: "http://otel-collector.observability.svc:4317"}
            - {name: SSL_CERT_FILE, value: /ca/ca.crt}
          startupProbe:
            httpGet: {path: /health/live, port: http}
            periodSeconds: 5
            failureThreshold: 30
          livenessProbe: {httpGet: {path: /health/live, port: http}}
          readinessProbe: {httpGet: {path: /health/ready, port: http}, timeoutSeconds: 5}
          resources: {requests: {cpu: 20m, memory: 128Mi}, limits: {memory: 320Mi}}
          volumeMounts: [{name: ca, mountPath: /ca, readOnly: true}]
      volumes:
        - name: ca
          secret: {secretName: keycloak-tls, items: [{key: ca.crt, path: ca.crt}]}
````

`gitops/apps/_base/dotnet/migrate-job.yaml`

````yaml
# Chạy trước khi đổi Deployment, bằng chính image sắp deploy. Lỗi thì sync dừng, bản cũ vẫn chạy.
apiVersion: batch/v1
kind: Job
metadata:
  name: app-migrate
  annotations:
    argocd.argoproj.io/hook: PreSync
    argocd.argoproj.io/hook-delete-policy: BeforeHookCreation
spec:
  backoffLimit: 6
  activeDeadlineSeconds: 600
  template:
    metadata:
      labels: {access/postgres: "true"}
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      enableServiceLinks: false
      securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
      containers:
        - name: app
          image: app
          args: [--migrate]
          env:
            - {name: ASPNETCORE_ENVIRONMENT, value: Production}
            - {name: Kafka__Bootstraps, value: "kafka-kafka-bootstrap:9092"}
            - {name: Keycloak__Authority, value: "https://keycloak:8443/realms/banking"}
            - {name: OpenTelemetry__Endpoint, value: "http://otel-collector.observability.svc:4317"}
          resources: {requests: {cpu: 20m, memory: 128Mi}, limits: {memory: 320Mi}}
          securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}
          volumeMounts: [{name: tmp, mountPath: /tmp}]
      volumes: [{name: tmp, emptyDir: {}}]
````

- [ ] **Step 2: Tạo base của ba service**

`gitops/apps/iam-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/dotnet, route.yaml]
labels:
  - pairs: {app.kubernetes.io/name: iam-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/redis: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: Redis__ConnectionString, value: "redis:6379"}
                  - {name: Keycloak__ClientId, value: iam-service}
                  - {name: Keycloak__Realm, value: banking}
                envFrom: [{secretRef: {name: iam-config}}]
  - target: {kind: Job, name: app-migrate}
    patch: |
      apiVersion: batch/v1
      kind: Job
      metadata: {name: app-migrate}
      spec:
        template:
          spec:
            containers:
              - name: app
                env: [{name: Redis__ConnectionString, value: "redis:6379"}]
                envFrom: [{secretRef: {name: iam-config}}]
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "iam-service"}]'
  - target: {name: app-migrate}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "iam-service-migrate"}]'
````

`gitops/apps/iam-service/base/route.yaml`

````yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: iam-service
spec:
  parentRefs: [{name: bank, namespace: bank-gateway}]   # listener tự khớp theo label env của namespace
  rules:
    - matches:
        - path: {type: PathPrefix, value: /api/v1/auth}
        - path: {type: PathPrefix, value: /api/v1/consents}
        - path: {type: PathPrefix, value: /api/v1/devices}
        - path: {type: PathPrefix, value: /api/v1/mfa}
        - path: {type: PathPrefix, value: /api/v1/sessions}
      backendRefs: [{name: iam-service, port: 8080}]
````

`gitops/apps/kyc-service/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/dotnet, route.yaml]
labels:
  - pairs: {app.kubernetes.io/name: kyc-service}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          metadata: {labels: {access/azurite: "true"}}
          spec:
            containers:
              - name: app
                env:
                  - {name: Azure__BlobStorage__ConnectionString, value: "UseDevelopmentStorage=true;DevelopmentStorageProxyUri=http://azurite"}
                envFrom: [{secretRef: {name: kyc-config}}]
  - target: {kind: Job, name: app-migrate}
    patch: |
      apiVersion: batch/v1
      kind: Job
      metadata: {name: app-migrate}
      spec:
        template:
          spec:
            containers:
              - name: app
                envFrom: [{secretRef: {name: kyc-config}}]
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "kyc-service"}]'
  - target: {name: app-migrate}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "kyc-service-migrate"}]'
````

`gitops/apps/kyc-service/base/route.yaml`

````yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: kyc-service
spec:
  parentRefs: [{name: bank, namespace: bank-gateway}]   # listener tự khớp theo label env của namespace
  rules:
    - matches:
        - path: {type: PathPrefix, value: /api/v1/kyc}
      backendRefs: [{name: kyc-service, port: 8080}]
````

`gitops/apps/identity-mfe/base/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources: [../../_base/common, route.yaml]
labels:
  - pairs: {app.kubernetes.io/name: identity-mfe}
    includeSelectors: true
patches:
  - target: {kind: Deployment, name: app}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: app}
      spec:
        template:
          spec:
            containers:
              - name: app
                readinessProbe: {httpGet: {path: /index.html, port: http}}
                resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {memory: 64Mi}}
  - target: {name: app}
    patch: '[{"op": "replace", "path": "/metadata/name", "value": "identity-mfe"}]'
````

`gitops/apps/identity-mfe/base/route.yaml`

````yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: identity-mfe
spec:
  parentRefs: [{name: bank, namespace: bank-gateway}]   # listener tự khớp theo label env của namespace
  rules:
    - matches:
        - path: {type: PathPrefix, value: /}
      backendRefs: [{name: identity-mfe, port: 8080}]
````

- [ ] **Step 3: Tạo overlay dev**

```bash
cd /d/workspace/banking_training_new/bank-training-platform
for s in iam-service kyc-service identity-mfe; do
  image="ghcr.io/maihai86/bank-training-$s"
  digest="$(docker buildx imagetools inspect "$image:master" --format '{{.Manifest.Digest}}')"
  mkdir -p "gitops/apps/$s/overlays/dev"
  cat > "gitops/apps/$s/overlays/dev/kustomization.yaml" <<EOF
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: bank-dev
resources:
- ../../base
images:
- name: app
  newName: $image
  digest: $digest
EOF
done
```

- [ ] **Step 4: Xác nhận digest IAM, KYC là image có `--migrate`**

```bash
for r in iam-service:backend-iam-service kyc-service:backend-kyc-service; do
  docker buildx imagetools inspect "ghcr.io/maihai86/bank-training-${r%%:*}:master" --format '{{index .Image.Config.Labels "org.opencontainers.image.revision"}}'
  git -C "/d/workspace/banking_training_new/${r#*:}" rev-parse HEAD
done
```
Expected: mỗi cặp hai dòng trùng nhau.

- [ ] **Step 5:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops
```
```bash
git commit -m "feat(gitops): iam, kyc and identity-mfe on dev"
```
```bash
git push
```

- [ ] **Step 6: Kiểm trên cluster**

```bash
k -n argocd get applications -l env=dev
k -n bank-dev get jobs,deploy,httproute
```
Expected: 9 application `Synced`/`Healthy`; hai Job `*-migrate` `Complete`; 9 deployment `1/1`. IAM chỉ `Ready` khi gọi được PostgreSQL, Redis và HTTPS của Keycloak, nên `1/1` đã chứng minh cả ba đường nối.

- [ ] **Step 7: User mở giao diện qua gateway**

```bash
kubectl --context kind-k8s-lab -n envoy-gateway-system port-forward "$(kubectl --context kind-k8s-lab -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=bank -o name)" 8443:443
```
Mở `https://dev.bank.localhost:8443`. Expected: giao diện tải được; trình duyệt cảnh báo chứng chỉ vì CA nội bộ chưa được tin.

---

### Task 7: Mốc đo RAM

- [ ] **Step 1: Đo sau khi dev chạy ổn ít nhất 10 phút**

```bash
docker exec k8s-lab-worker grep -E 'MemTotal|MemAvailable' /proc/meminfo
k -n bank-dev top pods --sort-by=memory
k -n bank-dev get pods -o custom-columns=POD:.metadata.name,RESTART:.status.containerStatuses[0].restartCount,LAST:.status.containerStatuses[0].lastState.terminated.reason
```
Expected: `MemAvailable` ≥ 5 GB (5242880 kB); không pod nào có `OOMKilled`.

- [ ] **Step 2: Quyết định.** Đủ thì sang Task 8. Thiếu thì **dừng, báo số đo và để user chọn:** tăng RAM cho WSL, tạm scale lab khác về 0, hoặc thu gọn staging.

---

### Task 8: Tự cập nhật dev

**Files:** Create `scripts/{services.txt,lib.sh,update-dev.sh,check-gitops.sh}`, `gitops/hold.txt`, `.github/workflows/{gitops-check,update-dev}.yml`; Modify `scripts/verify-images.sh`, `README.md`

- [ ] **Step 1: Tạo phần dùng chung và viết lại `verify-images.sh` để dùng nó**

`scripts/services.txt`

````text
# <service> <repo được phép tạo ra image đó>
party-service backend-core-banking
account-service backend-core-banking
ledger-service backend-core-banking
payment-service backend-core-banking
eod-recon-service backend-core-banking
rail-simulator backend-core-banking
iam-service bank-training-iam-service
kyc-service bank-training-kyc-service
identity-mfe bank-training-identity-mfe
````

`scripts/lib.sh`

````bash
# Dùng chung cho verify-images.sh và update-dev.sh. File gọi phải đặt sẵn OWNER.
# Image phải do image.yml trên nhánh master ký. Repo platform public nên ai cũng gọi được image.yml,
# vì vậy còn phải kiểm đúng repo gọi và đúng nhánh master.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
services() { sed 's/\r$//; /^#/d; /^$/d' "$ROOT/scripts/services.txt"; }
image_of() { echo "ghcr.io/${OWNER,,}/bank-training-$1"; }
trust_args() { # trust_args <repo>: mỗi dòng một tham số cho cosign
  printf '%s\n' \
    --certificate-identity "https://github.com/$OWNER/bank-training-platform/.github/workflows/image.yml@refs/heads/master" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-github-workflow-repository "$OWNER/$1" \
    --certificate-github-workflow-ref refs/heads/master
}
````

`scripts/verify-images.sh`

````bash
#!/usr/bin/env bash
# Kiểm chữ ký + SBOM của 9 image (tag master) trên GHCR. Cần cosign trong PATH.
# Usage: verify-images.sh <github-owner>
set -uo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
source "$(dirname "$0")/lib.sh"
failed=0; total=0

check() { # check <mô tả> <lệnh...>
  local name="$1"; shift
  total=$((total + 1))
  if "$@" >/dev/null 2>&1; then echo "PASS  $name"; else echo "FAIL  $name"; failed=$((failed + 1)); fi
}

while read -r service repo; do
  mapfile -t trust < <(trust_args "$repo")
  image="$(image_of "$service"):master"
  check "$service: chữ ký" cosign verify "$image" "${trust[@]}"
  check "$service: SBOM" cosign verify-attestation "$image" --type spdxjson "${trust[@]}"
done < <(services)

echo "$((total - failed)) passed, $failed failed"
[[ "$total" -gt 0 && "$failed" -eq 0 ]]
````

- [ ] **Step 2: Tạo script cập nhật và kiểm tra**

`gitops/hold.txt`

````text
# Service tạm ngừng tự cập nhật ở dev, mỗi dòng một tên. Dùng khi rollback:
# nếu không ghi vào đây, lần chạy update-dev kế tiếp sẽ đưa bản lỗi trở lại.
````

`scripts/update-dev.sh`

````bash
#!/usr/bin/env bash
# Ghi digest mới nhất (tag master) của từng service vào overlay dev, sau khi kiểm chữ ký.
# Một image không hợp lệ thì dừng hẳn, không ghi gì. Cần cosign, docker buildx, kustomize.
# Usage: update-dev.sh <github-owner>
set -euo pipefail
OWNER="${1:?cần GitHub owner, vd maihai86}"
source "$(dirname "$0")/lib.sh"
pending=()

while read -r service repo; do
  overlay="$ROOT/gitops/apps/$service/overlays/dev"
  if grep -qxF "$service" <(tr -d '\r' < "$ROOT/gitops/hold.txt"); then echo "HOLD  $service"; continue; fi
  image="$(image_of "$service")"
  digest="$(docker buildx imagetools inspect "$image:master" --format '{{.Manifest.Digest}}' < /dev/null)"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Không đọc được digest của $service" >&2; exit 1; }
  if grep -qF "$digest" "$overlay/kustomization.yaml"; then echo "SAME  $service"; continue; fi
  mapfile -t trust < <(trust_args "$repo")
  cosign verify "$image@$digest" "${trust[@]}" < /dev/null > /dev/null || { echo "Chữ ký không hợp lệ: $service" >&2; exit 1; }
  echo "NEW   $service $digest"
  pending+=("$overlay|$image@$digest")
done < <(services)

# Chỉ ghi sau khi mọi image đều đã qua kiểm tra
for p in ${pending[@]+"${pending[@]}"}; do (cd "${p%%|*}" && kustomize edit set image "app=${p#*|}"); done
````

`scripts/check-gitops.sh`

````bash
#!/usr/bin/env bash
# Render mọi overlay và kiểm schema. CRD không có schema sẵn thì kubeconform bỏ qua.
set -euo pipefail
cd "$(dirname "$0")/.."
KUBECONFORM=ghcr.io/yannh/kubeconform:v0.6.7
out="$(mktemp -d)"
render() { kustomize build "$1" > "$out/$(echo "$1" | tr / _).yaml"; echo "render $1"; }

render gitops/platform
for dir in gitops/data/overlays/* gitops/apps/*/overlays/*; do render "$dir"; done
if grep -rlE 'sha256:0{64}' "$out"; then echo "Còn digest giữ chỗ" >&2; exit 1; fi
cat gitops/argocd/*.yaml gitops/bootstrap/*.yaml > /dev/null
docker run --rm -i "$KUBECONFORM" -strict -summary -ignore-missing-schemas -kubernetes-version 1.35.0 \
  < <(for f in "$out"/*.yaml; do echo ---; cat "$f"; done)
````

- [ ] **Step 3: Tạo workflow**

`.github/workflows/gitops-check.yml`

````yaml
# Render mọi overlay và kiểm schema trước khi ArgoCD thấy thay đổi.
name: gitops-check

on:
  pull_request:
    paths: [gitops/**, scripts/**, .github/workflows/gitops-check.yml]
  push:
    branches: [master]
    paths: [gitops/**, scripts/**, .github/workflows/gitops-check.yml]

permissions:
  contents: read

jobs:
  check:
    runs-on: ubuntu-24.04
    timeout-minutes: 5
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
        with:
          persist-credentials: false
      - run: bash scripts/check-gitops.sh
````

`.github/workflows/update-dev.yml`

````yaml
# Kéo image mới từ GHCR vào overlay dev. Image không có chữ ký hợp lệ thì không vào được Git.
name: update-dev

on:
  schedule:
    - cron: "7,37 * * * *"
  workflow_dispatch:

concurrency: gitops-write   # không cho hai lần ghi Git chạy cùng lúc

permissions:
  contents: write

jobs:
  update:
    runs-on: ubuntu-24.04
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
        with:
          ref: master
      - uses: sigstore/cosign-installer@398d4b0eeef1380460a10c8013a76f728fb906ac # v3
        with:
          cosign-release: v2.6.1
      - run: bash scripts/update-dev.sh "$GITHUB_REPOSITORY_OWNER"
      - run: bash scripts/check-gitops.sh
      - name: Commit nếu có thay đổi
        run: |
          if git diff --quiet -- gitops/apps; then echo "Không có image mới"; exit 0; fi
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          services="$(git diff --name-only -- gitops/apps | cut -d/ -f3 | paste -sd, -)"
          git add gitops/apps
          git commit -m "deploy(dev): $services"
          git pull --rebase origin master
          git push origin HEAD:master
````

- [ ] **Step 4: Sửa README.** Mục "Thêm một service", bước 3 đổi thành: `Thêm tên service và repo vào scripts/services.txt, rồi tạo gitops/apps/<service>/.`

- [ ] **Step 5: Kiểm cú pháp**

```bash
for s in scripts/*.sh; do bash -n "$s" || echo "LỖI $s"; done
MSYS_NO_PATHCONV=1 docker run --rm -v "$(cygpath -m "$PWD"):/repo" -w /repo rhysd/actionlint:1.7.7 && echo "actionlint ok"
```
Expected: chỉ có `actionlint ok`.

- [ ] **Step 6:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add .github scripts gitops README.md
```
```bash
git commit -m "feat(gitops): pull signed images into dev"
```
```bash
git push
```

- [ ] **Step 7: User chạy `gitops-check`, `verify-images`, `update-dev` trên GitHub Actions**

Expected: cả ba xanh. `verify-images` báo `18 passed, 0 failed`. `update-dev` báo `SAME` cho service không đổi.

- [ ] **Step 8: Thử một thay đổi thật.** User sửa một dòng trong README của `backend-kyc-service`, push, chờ CI xanh rồi chạy `update-dev`.

Expected: đúng một commit `deploy(dev): kyc-service`; ArgoCD tự đổi image của `kyc-service` trong vòng khoảng 3 phút; service khác giữ nguyên pod.

---

### Task 9: Staging và promotion

**Files:** Create `gitops/data/overlays/staging/*`, `gitops/apps/*/overlays/staging/*`, `scripts/promote-staging.sh`, `.github/workflows/promote-staging.yml`

- [ ] **Step 1: Nạp secret cho staging**

Run: `bash scripts/seed-secrets.sh staging`
Expected: `OK: đã nạp secret cho bank-staging`

- [ ] **Step 2: Tạo overlay dữ liệu**

`gitops/data/overlays/staging/namespace.yaml`

````yaml
apiVersion: v1
kind: Namespace
metadata:
  name: bank-staging
  labels:
    bank.training/env: staging
    pod-security.kubernetes.io/enforce: restricted
````

`gitops/data/overlays/staging/kustomization.yaml`

````yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: bank-staging
resources:
  - namespace.yaml
  - ../../base
configMapGenerator:
  # Cấu hình riêng của môi trường, service Java đọc bằng envFrom
  - name: bank-env
    options: {disableNameSuffixHash: true}
    literals:
      - SPRING_SECURITY_OAUTH2_RESOURCESERVER_JWT_ISSUERURI=https://auth.staging.bank.localhost:8443/realms/cbs
patches:
  - target: {kind: SecretStore, name: vault}
    patch: |
      - {op: replace, path: /spec/provider/vault/path, value: bank-staging}
      - {op: replace, path: /spec/provider/vault/auth/kubernetes/role, value: bank-staging}
  - target: {kind: Deployment, name: keycloak}
    patch: |
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: keycloak}
      spec:
        template:
          spec:
            containers:
              - name: keycloak
                env:
                  - {name: KC_HOSTNAME, value: "https://auth.staging.bank.localhost:8443"}
````

- [ ] **Step 3: Tạo overlay ứng dụng bằng đúng digest của dev**

```bash
git pull
for dev in gitops/apps/*/overlays/dev; do
  staging="${dev%dev}staging"; mkdir -p "$staging"
  sed 's/^namespace: bank-dev/namespace: bank-staging/' "$dev/kustomization.yaml" > "$staging/kustomization.yaml"
done
```

- [ ] **Step 4: Tạo script và workflow promote**

`scripts/promote-staging.sh`

````bash
#!/usr/bin/env bash
# Copy digest đang chạy ở dev sang staging, không build lại, không lấy bản mới từ registry.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/lib.sh"

while read -r service _; do
  dev="$ROOT/gitops/apps/$service/overlays/dev"
  staging="$ROOT/gitops/apps/$service/overlays/staging"
  image="$(sed -n 's/^ *newName: *//p' "$dev/kustomization.yaml" | tr -d '\r')"
  digest="$(sed -n 's/^ *digest: *//p' "$dev/kustomization.yaml" | tr -d '\r')"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "Overlay dev của $service thiếu digest" >&2; exit 1; }
  (cd "$staging" && kustomize edit set image "app=$image@$digest" < /dev/null)
  echo "$service $digest"
done < <(services)
````

`.github/workflows/promote-staging.yml`

````yaml
# Bấm tay sau khi dev đạt E2E: mở PR copy đúng digest của dev sang staging.
# Cần bật Settings → Actions → General → Allow GitHub Actions to create and approve pull requests.
name: promote-staging

on:
  workflow_dispatch:

concurrency: gitops-write

permissions:
  contents: write
  pull-requests: write

jobs:
  promote:
    runs-on: ubuntu-24.04
    timeout-minutes: 10
    steps:
      - uses: actions/checkout@fbc6f3992d24b796d5a048ff273f7fcc4a7b6c09 # v5
        with:
          ref: master
      - run: bash scripts/promote-staging.sh | tee "$RUNNER_TEMP/digests.txt"
      # PR do GITHUB_TOKEN mở không kích hoạt gitops-check, nên kiểm ngay ở đây
      - run: bash scripts/check-gitops.sh
      - name: Mở PR
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          if git diff --quiet -- gitops/apps; then echo "staging đã trùng dev"; exit 0; fi
          branch="promote-staging-$GITHUB_RUN_ID"
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git switch -c "$branch"
          git add gitops/apps
          git commit -m "deploy(staging): promote từ dev"
          git push origin "$branch"
          { echo "Copy digest đang chạy ở dev. Chỉ merge khi e2e-transfer.sh dev đã đạt."; echo; echo '```'; cat "$RUNNER_TEMP/digests.txt"; echo '```'; } > "$RUNNER_TEMP/body.md"
          gh pr create --base master --head "$branch" --title "Promote dev lên staging" --body-file "$RUNNER_TEMP/body.md"
````

- [ ] **Step 5: User bật quyền tạo PR:** GitHub → `bank-training-platform` → Settings → Actions → General → **Allow GitHub Actions to create and approve pull requests**.

- [ ] **Step 6:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add .github scripts gitops
```
```bash
git commit -m "feat(gitops): staging environment and promotion"
```
```bash
git push
```

- [ ] **Step 7: Kiểm và user chạy E2E**

```bash
k -n argocd get applications -l env=staging; k -n bank-staging get pods
bash scripts/e2e-transfer.sh staging
```
Expected: 9 application `Healthy`; `OK: chuyển tiền đạt ở bank-staging`.

- [ ] **Step 8: Thử promotion.** Khi dev có bản mới hơn staging, user chạy `e2e-transfer.sh dev`, rồi chạy workflow `promote-staging`, xem PR và merge.

Expected: PR chỉ đổi dòng `digest` trong `overlays/staging`; sau khi merge, lệnh dưới không in gì:
```bash
for s in gitops/apps/*/overlays; do diff <(grep digest "$s/dev/kustomization.yaml") <(grep digest "$s/staging/kustomization.yaml"); done
```

---

### Task 10: Thử rollback, drift và mạng

- [ ] **Step 1: Drift.**

```bash
k -n bank-dev scale deploy/ledger-service --replicas=2; sleep 30; k -n bank-dev get deploy ledger-service
```
Expected: trở về `1/1`.

- [ ] **Step 2: Rollback KYC về bản trước.** User chạy từng dòng:

```bash
git pull
```
```bash
echo kyc-service >> gitops/hold.txt
```
```bash
git add gitops/hold.txt
```
```bash
git commit -m "chore: hold kyc-service"
```
```bash
git revert --no-edit "$(git log --format=%H -1 --grep='deploy(dev)' -- gitops/apps/kyc-service/overlays/dev)"
```
```bash
git push
```
Expected: ArgoCD đưa KYC về digest cũ, pod `1/1`; chạy lại `update-dev` thì thấy `HOLD  kyc-service`. Sau đó user bỏ dòng `kyc-service` khỏi `hold.txt` và push.

- [ ] **Step 3: Mạng.** Hai pod giống hệt nhau, chỉ khác nhãn: một pod mang tên của payment, một pod lạ.

```bash
probe() { # probe <tên pod> <nhãn>
  k -n bank-dev run "$1" --image=redis:7.4-alpine --restart=Never --labels="app.kubernetes.io/name=$2" \
    --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":999,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"'"$1"'","image":"redis:7.4-alpine","command":["nc","-z","-w","5","ledger-service","8080"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'
}
probe net-stranger stranger
probe net-allowed eod-recon-service
sleep 25; k -n bank-dev get pod net-stranger net-allowed
```
Expected: `net-stranger` là `Error`, `net-allowed` là `Completed`. Pod thứ hai chứng minh phép thử có ý nghĩa, không phải mạng hỏng hoàn toàn.

User dọn hai pod thử:
```bash
kubectl --context kind-k8s-lab -n bank-dev delete pod net-stranger net-allowed
```

---

### Task 11: Kyverno từ chối image không có chữ ký

**Files:** Create `gitops/platform/policies/signed-images.yaml`; Modify `gitops/platform/kustomization.yaml`

- [ ] **Step 1: Tạo policy ở chế độ Audit**

`gitops/platform/policies/signed-images.yaml`

````yaml
# Image của bank-training phải do image.yml trên nhánh master ký. Bắt đầu bằng Audit, đổi sang Deny ở Task 11.
apiVersion: policies.kyverno.io/v1
kind: ImageValidatingPolicy
metadata:
  name: bank-signed-images
spec:
  validationActions: [Audit]
  failurePolicy: Fail
  matchConstraints:
    namespaceSelector:
      matchExpressions:
        - {key: kubernetes.io/metadata.name, operator: In, values: [bank-dev, bank-staging]}
    resourceRules:
      - {apiGroups: [""], apiVersions: [v1], operations: [CREATE, UPDATE], resources: [pods]}
  matchImageReferences:
    - glob: "ghcr.io/maihai86/bank-training-*"
  attestors:
    - name: platform
      cosign:
        keyless:
          identities:
            - issuer: https://token.actions.githubusercontent.com
              subject: https://github.com/maihai86/bank-training-platform/.github/workflows/image.yml@refs/heads/master
        ctlog: {url: https://rekor.sigstore.dev}
  validations:
    - expression: >-
        images.containers.map(image, verifyImageSignatures(image, [attestors.platform])).all(e, e > 0)
      message: Image không có chữ ký của bank-training-platform/image.yml trên nhánh master
````

Thêm vào `resources` trong `gitops/platform/kustomization.yaml`:
```yaml
  - policies/signed-images.yaml
```

- [ ] **Step 2:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops
```
```bash
git commit -m "feat(policy): audit unsigned images"
```
```bash
git push
```

- [ ] **Step 3: Kiểm báo cáo Audit**

```bash
k get imagevalidatingpolicy bank-signed-images
k get policyreport -n bank-dev -o json | jq -r '.items[].results[]? | select(.policy=="bank-signed-images") | .result' | sort | uniq -c
```
Expected: policy `READY=true`; chỉ có `pass`. Có `fail` thì **không** sang bước 4 trước khi hiểu nguyên nhân.

- [ ] **Step 4: Đổi `validationActions: [Audit]` thành `[Deny]`.** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add gitops
```
```bash
git commit -m "feat(policy): deny unsigned images"
```
```bash
git push
```

- [ ] **Step 5: Thử bằng server dry-run, không tạo pod thật.** GHCR lưu SBOM của mỗi image dưới tag `sha256-<digest>.att`; bản thân tag này không có chữ ký, nên dùng làm mẫu bị từ chối.

```bash
digest="$(sed -n 's/^ *digest: *//p' gitops/apps/party-service/overlays/dev/kustomization.yaml | tr -d '\r')"
try() {
  k apply --dry-run=server -f - <<EOF
apiVersion: v1
kind: Pod
metadata: {name: policy-test, namespace: bank-dev}
spec:
  securityContext: {runAsNonRoot: true, runAsUser: 10001, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: t
      image: $1
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
EOF
}
repo=ghcr.io/maihai86/bank-training-party-service
try "$repo@$digest"
try "$repo:${digest/:/-}.att"
```
Expected: lệnh đầu `pod/policy-test created (server dry run)`; lệnh sau bị `bank-signed-images` từ chối.

- [ ] **Step 6: Xác nhận không chặn nhầm:** `k -n bank-dev rollout restart deploy/party-service && k -n bank-dev rollout status deploy/party-service --timeout=180s`
Expected: `successfully rolled out`.

---

### Task 12: Tài liệu

**Files:** Create `docs/05-gitops.md`, `docs/06-theo-mot-lan-deploy.md`; Modify `docs/03-van-hanh.md`, `docs/04-chon-stack.md`, `README.md`, spec

- [ ] **Step 1: `docs/05-gitops.md`:** khái niệm (GitOps, reconcile, drift, prune), sơ đồ Mermaid Git → ArgoCD → hai môi trường, cấu trúc `gitops/`, bảng quyết định G1–G6 kèm cái giá, luồng secret, bảng đường mạng được phép, kết quả chạy thật (RAM, thời gian sync, 8 tiêu chí của spec mục 11), 4 câu hỏi phỏng vấn kèm trả lời tiếng Anh.
- [ ] **Step 2: `docs/06-theo-mot-lan-deploy.md`:** theo đúng thay đổi ở Task 8 Step 8 từ lúc push tới khi pod mới chạy, rồi promote sang staging, với digest và thời gian thật.
- [ ] **Step 3: `docs/03-van-hanh.md`:** thêm mục GitOps gồm rollback với `hold.txt`, Vault khởi động lại, node khởi động lại làm `argocd-repo-server` kẹt, bảng "ArgoCD báo gì thì xem ở đâu", và các sự cố thật gặp khi làm Task 1–11.
- [ ] **Step 4: Cập nhật** trạng thái trong `04-chon-stack.md` (phần deploy đã chạy), bảng tài liệu trong README, và kết quả từng tiêu chí ở mục 11 của spec.
- [ ] **Step 5: Kiểm link nội bộ và render mọi sơ đồ Mermaid** trước khi báo xong.
- [ ] **Step 6:** **User commit và push** (từng dòng):

```bash
cd /d/workspace/banking_training_new/bank-training-platform
```
```bash
git add docs README.md
```
```bash
git commit -m "docs: GitOps guide"
```
```bash
git push
```

---

## Đối chiếu với tiêu chí của spec

| Tiêu chí (mục 11) | Task |
|---|---|
| 1. E2E ở dev và staging | 4, 9 |
| 2. Digest staging trùng dev | 9 |
| 3. Rollback | 10 |
| 4. Drift | 10 |
| 5. Chữ ký | 11 |
| 6. Mạng | 10 |
| 7. IAM, KYC, MFE | 6 |
| 8. Secret không nằm trong Git | 2 |
