# Spec: GitOps trên kind cho Digital Banking

- **Ngày:** 2026-12-24
- **Trạng thái:** Đã duyệt 2026-12-24. Plan: [2026-12-24-gitops-kind.md](../plans/2026-12-24-gitops-kind.md)
- **Giai đoạn:** 3 trong [lộ trình](2026-12-24-ci-platform-design.md#2-lộ-trình-tổng-thể). Làm trước giai đoạn 2 (nối hành trình khách hàng) theo quyết định của user.
- **Vì sao chọn từng công cụ, có lựa chọn nào khác:** [04 — Chọn stack](../../04-chon-stack.md)

## 1. Mục tiêu

Chín image đã ký trên GHCR được ArgoCD deploy lên cluster `k8s-lab` ở hai môi trường đầy đủ, `dev` và `staging`. Git là nơi duy nhất quyết định cái gì đang chạy.

**Không làm:** luồng đăng ký → KYC trọn vẹn trên giao diện (cần sửa ứng dụng, giai đoạn 2), canary và observability (giai đoạn 5), AWS (giai đoạn 4).

## 2. Hiện trạng cluster (kiểm ngày 2026-12-24)

| Phát hiện | Xử lý |
|---|---|
| Kubernetes 1.35.8, 3 node; Docker có 15,2 GB RAM, còn trống khoảng 10,6 GB | Đặt requests/limits cho mọi pod; đo lại trước khi bật staging (mục 10) |
| `argocd-repo-server` kẹt 12 giờ: init container `copyutil` tạo symlink đã tồn tại sau khi node khởi động lại | Đã `rollout restart`, chạy lại bình thường |
| ArgoCD 3.3.5; docs hiện hành chỉ còn liệt kê [3.4–3.6](https://argo-cd.readthedocs.io/en/stable/operator-manual/installation/) | Giữ 3.3.5, chưa ưu tiên nâng (user quyết định 2026-12-24) |
| Kyverno 1.19.2; kiểm theo extension kiểu mới của chứng chỉ cần [1.20.1 trở lên](https://kyverno.io/docs/policy-types/image-validating-policy/) | Giữ 1.19.2, chưa ưu tiên nâng; hệ quả ở mục 8 |
| **Vault chạy `server -dev`, không có ổ đĩa:** pod khởi động lại là mất hết secret | Giữ nguyên Vault vì các lab khác đang dùng; xử lý ở mục 6 |
| Chưa có cert-manager, operator cho PostgreSQL và Kafka | Cài qua ArgoCD |

## 3. Quyết định

| # | Quyết định | Lý do | Cái giá |
|---|---|---|---|
| G1 | Hai môi trường đầy đủ, tách bằng namespace trên một cluster | User chọn. Học được promotion | Tốn RAM; production tách cluster hoặc tách account |
| G2 | Platform tự kéo digest từ GHCR | Không cần secret giữa các repo; image chưa ký không vào được Git | dev cập nhật trễ, trừ khi bấm tay |
| G3 | Kustomize, một base chung cho mỗi loại service | 9 service gần giống nhau; ít khái niệm, `git diff` đọc được ngay | Không có vòng lặp, điều kiện như Helm |
| G4 | Overlay theo thư mục, không theo branch | Nhìn một chỗ thấy mọi môi trường; promotion là copy một dòng digest | – |
| G5 | Mỗi môi trường một PostgreSQL, một Kafka riêng | Lỗi ở dev không chạm staging | Thêm khoảng 1 GB RAM mỗi môi trường |
| G6 | Prune **bật** cho ứng dụng, **tắt** cho dữ liệu | Gỡ nhầm một file không được làm mất database | Dữ liệu thừa phải dọn tay |

## 4. Cấu trúc

```
gitops/
├── bootstrap/root-app.yaml        # apply tay một lần duy nhất
├── argocd/                        # AppProject, ApplicationSet, Application hạ tầng
├── platform/                      # dùng chung cả cluster
│   ├── cert-manager/  cnpg/  strimzi/
│   ├── gateway/                   # Envoy Gateway: Gateway + chứng chỉ
│   └── policies/                  # Kyverno
├── data/{base,overlays/{dev,staging}}   # PostgreSQL, Kafka, Redis, Azurite, Keycloak, ExternalSecret
├── apps/
│   ├── _base/{java,dotnet,web}    # Deployment, Service, ServiceAccount, NetworkPolicy
│   └── <service>/overlays/{dev,staging}
└── hold.txt                       # service tạm ngừng tự cập nhật (mục 7)
scripts/
├── seed-secrets.sh                # nạp secret vào Vault
└── e2e-transfer.sh                # nghiệm thu
```

**Ba `AppProject`** (`platform`, `bank-dev`, `bank-staging`) giới hạn mỗi nhóm chỉ deploy được vào namespace của mình.

**Thứ tự:** không khai báo giữa các Application; thứ chưa đủ điều kiện thì ArgoCD tự thử lại. Riêng Job migration luôn chạy trước Deployment của cùng service (`PreSync`).

## 5. Cấu hình từng phần

### Core banking (6 service)
- `SERVER_ADDRESS=0.0.0.0` ghi đè `127.0.0.1` trong `application.yml`. API đọc của party và account **chưa có xác thực**, nên NetworkPolicy là lớp chặn bắt buộc chứ không phải tùy chọn.
- Database: mỗi database có hai role. `<db>_owner` chạy Liquibase, `<db>_svc` cho ứng dụng (không sở hữu bảng, đúng thiết kế của repo). CloudNativePG tạo sẵn role kèm mật khẩu, nên câu `CREATE ROLE ... PASSWORD` trong changelog không được chạy tới.
- Liquibase chạy lúc khởi động và tự khóa để hai pod không chạy cùng lúc. Giữ nguyên.

### IAM và KYC
- Chạy `ASPNETCORE_ENVIRONMENT=Production`. Biến dạng `Keycloak__Authority` ghi đè các chuỗi `${VAR}` trong `appsettings.Production.json`, vì .NET không tự thay `${VAR}`.
- **Sửa code:** thêm tham số `--migrate`: chạy EF Core migration rồi thoát. Job `PreSync` của ArgoCD dùng chính image của ứng dụng với tham số này. Migration lỗi thì phiên bản mới không được deploy.
- Azurite thay Azure Blob. Azure OCR và Face giữ giá trị giả: service khởi động được, còn gọi OCR sẽ lỗi. Phần này thuộc giai đoạn 2.

### identity-mfe
- Gateway phục vụ giao diện và `/api/v1` trên cùng một host, nên không cần CORS.
- `keycloakUrl` đóng cứng trong bundle nhưng không có đoạn code nào đọc tới, nên chưa phải sửa.

### Keycloak
- Một Keycloak mỗi môi trường, import hai realm `banking` và `cbs` có sẵn.
- HTTPS bằng chứng chỉ do cert-manager cấp từ CA nội bộ. Service tin CA này qua file mount.
- `KC_HOSTNAME` cố định địa chỉ trong `iss` của token; [`KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true`](https://www.keycloak.org/server/hostname) cho pod gọi qua địa chỉ nội bộ. Service Java khai cả `issuer-uri` (để kiểm token) và `jwk-set-uri` (nơi lấy key).
- User thử nghiệm và client secret trong file realm là dữ liệu dev đã công khai. **Không dùng cho môi trường nào thật.**

### Bảo mật pod và mạng
- Namespace đặt Pod Security `restricted`: không root, bỏ mọi capability, root filesystem chỉ đọc, `/tmp` là `emptyDir`.
- NetworkPolicy chặn mặc định chiều vào, chỉ mở đúng đường gọi (chiều ra để mở):

| Đích | Bên được gọi |
|---|---|
| ledger | account, payment, eod-recon |
| payment | gateway, rail-simulator, eod-recon |
| rail-simulator | payment |
| IAM, KYC, MFE | gateway |
| PostgreSQL, Kafka, Redis, Azurite, Keycloak | Chỉ service có dùng. Keycloak không mở qua gateway vì giao diện chưa gọi tới |

Danh sách đã đối chiếu với code ngày 2026-12-24.

## 6. Secret

`seed-secrets.sh` sinh mật khẩu ngẫu nhiên và nạp vào Vault. External Secrets đồng bộ thành Secret của Kubernetes. Git chỉ chứa `ExternalSecret`, tức tên và đường dẫn.

Vault mất dữ liệu khi khởi động lại, nên:
- Secret đã đồng bộ vẫn nằm trong Kubernetes, pod chạy tiếp bình thường.
- Script chạy lại được: nếu Kubernetes đã có Secret thì nạp **đúng giá trị cũ** vào Vault, không sinh mới. Sinh mới sẽ lệch với mật khẩu trong database.
- Script không in giá trị secret ra màn hình.

## 7. Luồng cập nhật và promotion

```mermaid
sequenceDiagram
  participant R as GHCR
  participant W as Workflow ở platform
  participant G as Git (master)
  participant A as ArgoCD
  W->>R: lấy digest của tag master
  W->>R: cosign verify (đúng workflow, đúng repo, đúng nhánh)
  W->>G: commit digest vào overlay dev
  A->>G: phát hiện commit, sync dev
  Note over W,G: Khi dev đạt E2E, bạn bấm chạy promote
  W->>G: mở PR copy digest dev sang staging
  G-->>G: bạn duyệt và merge
  A->>G: sync staging
```

| Workflow | Kích hoạt | Quyền | Việc làm |
|---|---|---|---|
| `update-dev.yml` | Mỗi 30 phút, hoặc bấm tay | `contents: write` | Lấy digest, kiểm chữ ký, render thử, commit. Digest không đổi thì không commit |
| `promote-staging.yml` | Bấm tay | `contents: write`, `pull-requests: write` | Mở PR copy digest từ dev |
| `gitops-check.yml` | PR và push đụng `gitops/` | `contents: read` | `kustomize build` mọi overlay, kiểm schema bằng kubeconform |

- **PR do `GITHUB_TOKEN` mở không kích hoạt workflow khác.** Vì vậy `promote-staging` tự chạy phần kiểm tra trước khi mở PR.
- Cần bật **Settings → Actions → General → Allow GitHub Actions to create and approve pull requests**.
- GitHub tự tắt lịch chạy của repo public sau 60 ngày không có hoạt động; khi đó bấm tay hoặc bật lại.

**Rollback:** `git revert` commit cập nhật. Riêng dev, lần chạy kế tiếp sẽ đưa bản lỗi trở lại, nên phải ghi tên service vào `gitops/hold.txt` trong cùng lần push. Sửa xong thì gỡ tên ra. Rollback chỉ đổi image, **không lùi database**; migration vì vậy phải tương thích với phiên bản liền trước.

## 8. Kiểm chữ ký lúc deploy

Kyverno `ImageValidatingPolicy` áp cho hai namespace `bank-dev`, `bank-staging`, với image `ghcr.io/maihai86/bank-training-*`: phải do `image.yml@refs/heads/master` ký. Bật `Audit` trước; khi không còn cảnh báo sai mới đổi sang `Deny`.

**Giới hạn của Kyverno 1.19.2:** policy không kiểm repo ứng dụng nào đã gọi `image.yml`. `update-dev` đã kiểm việc này bằng cosign trước khi ghi digest vào Git, và chỉ chủ tài khoản đẩy được image lên `ghcr.io/maihai86/`. Khi nâng lên 1.20.1 trở lên thì thêm lớp kiểm này vào policy.

**Đánh đổi:** cluster cần ra Internet để kiểm. Khi Kyverno hoặc GHCR gián đoạn, pod **mới** không tạo được, pod đang chạy không ảnh hưởng.

## 9. Khi có lỗi

| Tình huống | Hệ thống làm gì |
|---|---|
| Image chưa ký hoặc sai chữ ký | `update-dev` dừng, không commit; dev giữ bản cũ |
| Migration IAM/KYC lỗi | Job `PreSync` lỗi, sync dừng, bản cũ vẫn chạy |
| Pod mới không sẵn sàng | Rolling update giữ pod cũ; ArgoCD báo `Degraded` |
| Ai đó sửa tay trên cluster | ArgoCD đưa về đúng Git (`selfHeal`) |
| Gỡ nhầm file database khỏi Git | Database còn nguyên (`Prune=false`, `Delete=false`), ArgoCD báo `OutOfSync` |

## 10. Thứ tự làm

1. Tạo root app; cài cert-manager và hai operator.
2. Dữ liệu và secret cho dev.
3. Sáu service core banking lên dev, E2E chuyển tiền.
4. Sửa `--migrate`; đưa IAM, KYC, MFE lên dev.
5. **Mốc đo RAM:** chỉ dựng staging khi Docker còn trống ít nhất 5 GB. Thiếu thì dừng và để user chọn: tăng RAM cho WSL (máy có 32 GB), tạm scale lab khác về 0, hoặc thu gọn staging.
6. `gitops-check`, `update-dev`; dựng staging; `promote-staging`.
7. Bật policy Kyverno.
8. Tài liệu: kiến trúc GitOps, theo một lần deploy, vận hành và sự cố đã gặp.

Phiên bản chính xác được ghim trong plan. Dòng dự kiến, đều hỗ trợ Kubernetes 1.35: [CloudNativePG 1.30](https://cloudnative-pg.io/docs/1.30/supported_releases/), [Strimzi 1.4](https://strimzi.io/downloads/), [cert-manager 1.22](https://cert-manager.io/docs/releases/).

## 11. Tiêu chí hoàn thành

> **Phạm vi chốt lại ngày 2026-12-25:** chỉ môi trường dev, tự cập nhật image và rollback. Staging, promotion và Kyverno để sau. Kết quả: 3 (trừ E2E), 4, 6, 8 đạt; 7 đạt phần `/health/ready`, chưa mở giao diện qua gateway; 1 chưa chạy theo quyết định của user; 2 và 5 chưa làm. Chi tiết: [05 — GitOps](../../05-gitops.md#6-đã-kiểm).

| # | Kiểm | Đạt khi |
|---|---|---|
| 1 | `e2e-transfer.sh` ở dev và staging | Nạp tiền và chuyển tiền thành công; gửi lặp chỉ trừ một lần; sổ cái khớp |
| 2 | Digest giữa hai môi trường | Digest ở staging trùng digest đã đạt E2E ở dev |
| 3 | Rollback | `git revert` đưa digest cũ trở lại, E2E vẫn đạt |
| 4 | Drift | Sửa tay số replica, ArgoCD trả về giá trị trong Git |
| 5 | Chữ ký | Image không có chữ ký bị từ chối trong `bank-dev` |
| 6 | Mạng | Pod không được phép không gọi được ledger; payment vẫn gọi được |
| 7 | IAM, KYC, MFE | `/health/ready` trả 200, giao diện tải được qua gateway |
| 8 | Secret | Không có giá trị secret nào do `seed-secrets.sh` sinh ra nằm trong Git |

`e2e-transfer.sh` dựa trên `docker/e2e-p3.sh` của core banking, đổi `docker compose exec` thành `kubectl exec`.

## 12. Lên AWS thì đổi gì

| Trên kind | Trên AWS |
|---|---|
| `data/` (CloudNativePG, Strimzi, Redis) | RDS, MSK, ElastiCache do Terraform tạo |
| Vault dev | Secrets Manager; chỉ đổi `SecretStore` |
| GHCR | ECR, copy theo digest |
| CA nội bộ | ACM |
| Overlay `dev`, `staging` | Thêm overlay `aws`; `apps/_base` giữ nguyên |
