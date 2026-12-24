# Spec — Giai đoạn 1: CI cho 9 image của Digital Banking

> Ngày: 2026-12-24 · Trạng thái: đã duyệt, chỉnh 2026-12-24 (hoãn nâng Angular) · Repo: `bank-training-platform`

## 1. Bối cảnh và mục tiêu

`banking_training_new` có 4 repo ứng dụng nhưng chưa repo nào deploy được: 8/9 image chưa có Dockerfile, chỉ `backend-core-banking` có CI (và CI đó chỉ chạy test).

**Mục tiêu giai đoạn 1:** mỗi commit vào `master` của một repo ứng dụng tạo ra image đã được test, quét lỗ hổng, ký và đẩy lên GHCR, bằng pipeline dùng chung đặt ở repo này.

| Repo | Stack | Image |
|---|---|---|
| `backend-core-banking` | Java 25, Spring Boot 4.2, Maven | `party-service`, `account-service`, `ledger-service`, `payment-service`, `eod-recon-service`, `rail-simulator` |
| `bank-training-iam-service` | .NET 10 | `iam-service` |
| `bank-training-kyc-service` | .NET 10 | `kyc-service` |
| `bank-training-identity-mfe` | Angular | `identity-mfe` |

Tên image: `ghcr.io/maihai86/bank-training-<service>`, tag `sha-<7 ký tự>`. Mọi nơi sử dụng image đều tham chiếu theo **digest**; tag chỉ để người đọc (thêm tag động `master` để `verify-images` tìm bản mới nhất).

## 2. Lộ trình tổng thể

Mỗi giai đoạn có spec và plan riêng. Spec này chỉ bao gồm giai đoạn 1.

| # | Giai đoạn | Kết quả |
|---|---|---|
| **1** | **CI cho 9 image** | Image đã ký trên GHCR |
| 2 | Nối hành trình khách hàng | Đăng ký → đăng nhập → KYC → mở tài khoản → chuyển tiền; OCR, liveness, sàng lọc cấm vận là bản giả lập |
| 3 | GitOps trên kind | ArgoCD chạy đủ hệ thống ở local, đạt bộ E2E |
| 4 | AWS | Terraform, EKS, ECR, RDS, Kafka. Bật khi học, tắt khi xong; có báo cáo bằng chứng mỗi buổi |
| 5 | Vận hành | Observability, canary, DR |
| 6 | Azure, GCP, on-prem | Cùng ứng dụng, khác Terraform và overlay |

**Ràng buộc để giai đoạn 6 không phải làm lại:** ứng dụng chỉ phụ thuộc chuẩn chung (Kubernetes, PostgreSQL, Kafka, S3 API, OIDC). Phần riêng của từng cloud chỉ nằm trong `infra/` và overlay.

## 3. Quyết định

| # | Quyết định | Lý do | Không chọn |
|---|---|---|---|
| D1 | Một repo platform chứa pipeline, GitOps, Terraform | Cấu hình deploy vẫn tách khỏi source code như [ArgoCD khuyến nghị](https://argo-cd.readthedocs.io/en/stable/user-guide/best_practices/), mà chỉ thêm một repo | Ba repo riêng (phân mảnh); mỗi repo tự chứa pipeline (bốn bản sao lệch dần) |
| D2 | GitHub Actions, reusable workflow gọi ở `@master` (đổi từ SHA, user duyệt 2026-12-24) | Khớp JD và repo hiện có. Một người sở hữu cả 5 repo, sửa pipeline chỉ cần push một chỗ. Action bên thứ ba vẫn ghim SHA | Gọi theo commit SHA: hợp khi nhiều team dùng chung |
| D3 | Build một lần trên runner, Dockerfile chỉ `COPY` kết quả | jOOQ codegen cần Docker lúc build (Testcontainers); thứ được test chính là thứ được đóng gói | Build trong Dockerfile |
| D4 | GHCR; sang ECR ở giai đoạn 4 bằng cách copy theo digest | Chưa cần tài khoản AWS; không build lại | ECR ngay từ đầu |
| D5 | Trivy chạy trước khi push; chặn CRITICAL/HIGH **đã có bản vá** | Image lỗi không lên registry; dev luôn có việc cụ thể để làm | Quét sau khi push |
| D6 | Ký cosign keyless + SBOM SPDX | Không có private key để quản lý và để lộ | Ký bằng key |
| D7 | Caller gọi trực tiếp từng workflow, không lồng reusable trong reusable | Dễ đọc, tránh nhầm nơi `./` trỏ tới khi gọi khác repo | Một workflow bọc ngoài |

## 4. Cấu trúc

```
bank-training-platform/
├── .github/workflows/
│   ├── build-java.yml        # Maven multi-module
│   ├── build-dotnet.yml
│   ├── build-angular.yml
│   ├── code-scan.yml         # CodeQL + dependency-review
│   ├── image.yml             # build image → Trivy → push → SBOM → ký
│   └── verify-images.yml     # chạy tay: kiểm chữ ký + SBOM của 9 image
├── scripts/
│   ├── pin-actions.sh        # chuyển từ POC cũ
│   └── verify-images.sh
├── docs/
└── README.md
```

`gitops/` và `infra/` được thêm ở giai đoạn 3 và 4, không tạo thư mục rỗng trước.

## 5. Hợp đồng của từng workflow

```mermaid
flowchart LR
  subgraph app[ci.yml ở repo ứng dụng]
    b[build] -->|artifact + danh sách service| i[image, matrix theo service]
    c[code-scan]
  end
  i --> g[(GHCR)]
```

| Workflow | Input | Việc làm | Output |
|---|---|---|---|
| `build-java` | `services` (JSON) | `./mvnw -B verify`; upload artifact từng service | `changed`: danh sách service cần đóng image |
| `build-dotnet` | `service`, `solution`, `project` | restore, build, test, `dotnet publish` | – |
| `build-angular` | `service`, `dist-path`, `audit-blocking` (mặc định `true`) | `npm ci`, audit, lint, test, build | – |
| `code-scan` | `language` | CodeQL (`build-mode: none`); dependency-review khi là PR | – |
| `image` | `service` | Tải artifact `apps`, build, quét, push, SBOM, ký | `image`, `digest` |

**Quy ước artifact:** `build-*` upload một artifact `apps` chứa `<service>/`. `image.yml` build bằng `Dockerfile` ở gốc repo ứng dụng, với context là `apps/<service>`. Workflow `image` vì vậy không cần biết stack.

**Quyền tối thiểu** (mặc định `contents: read`):

| Workflow | Quyền thêm |
|---|---|
| `image` | `packages: write`, `id-token: write`, `security-events: write` |
| `code-scan` | `security-events: write` |
| `build-java` | `actions: read` (tìm run xanh gần nhất) |

Quyền do caller cấp, workflow được gọi chỉ có thể hạ xuống. Caller phải khai đúng các quyền trên. Giai đoạn này không tạo secret nào: push GHCR dùng `GITHUB_TOKEN`, ký dùng OIDC.

## 6. Hành vi

| Sự kiện | build, code-scan | image: build + Trivy | push, SBOM, ký |
|---|---|---|---|
| Pull request | Có | Có | Không |
| Push `master` | Có | Có | Có |
| `workflow_dispatch` trên `master` | Có | Có, mọi service | Có |

- **Core banking chỉ đóng image service có thay đổi**, nhưng luôn chạy toàn bộ test. Đổi `platform/`, `pom.xml` gốc, `Dockerfile` hoặc `.github/` thì đóng cả 6. Mốc so sánh trên `master` là run xanh gần nhất, để thay đổi của một run fail không bị bỏ quên; không có mốc thì đóng cả 6.
- **`concurrency`:** PR huỷ run cũ; trên `master` mỗi run một group. Nếu dùng chung group, GitHub chỉ giữ một run chờ, và run bị thay thế có thể chứa thay đổi của một service khác.
- **`workflow_dispatch`** dùng để build lại khi có CVE mới mà code không đổi.

## 7. Image

| Stack | Base | Ghi chú |
|---|---|---|
| Java | `eclipse-temurin:25-jre-alpine` | Tách layer Spring Boot; `apk upgrade` để vá package OS; UID 10001. Một `Dockerfile` cho cả 6 service |
| .NET | `mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled` | Không shell, không package manager, non-root sẵn. Nếu service cần ICU/tzdata thì dùng biến thể `-extra` |
| Angular | `nginxinc/nginx-unprivileged:1.31-alpine` | Cổng 8080, UID 101; SPA fallback; không cache `remoteEntry.json` và `index.html` |

Mọi image: không chạy bằng root, không chứa secret, gắn label `org.opencontainers.image.source` và `revision` lúc build. Cả ba base image đã được kiểm tra là tồn tại ngày 2026-12-24.

## 8. Việc phải sửa trong repo ứng dụng

Các phát hiện dưới đây đã kiểm chứng ngày 2026-12-24, trừ chỗ ghi khác.

### `backend-core-banking`
- Tomcat 11.0.27 có CVE Critical (CVE-2026-118028): ghi đè `tomcat.version` lên 11.0.29.
- `lz4-java` và `snappy-java` (đi theo Kafka client) có 3 CVE High ở `party`, `account`, `payment`: ghim 1.11.4 và 1.1.10.9.
- Thêm `Dockerfile`; thay `ci.yml` bằng bản gọi workflow dùng chung.
- CI hiện tại đặt `cancel-in-progress: true` cho cả `master` và chưa ghim action theo SHA.

Chỉ nâng version thư viện khi nó chặn build hoặc chặn gate Trivy, và nâng ít nhất có thể.

### `bank-training-iam-service`
- `Microsoft.OpenApi` 2.4.1 có lỗ hổng High (đi theo Swashbuckle/OpenApi): nâng version. `SSH.NET` High chỉ nằm trong test (đi theo Testcontainers 4.0.0): nâng Testcontainers.
- 5 integration test đang đỏ (đã chạy lại): test chạy ở môi trường `IntegrationTest` nên JWT đòi Keycloak HTTPS. Sửa **cấu hình trong test**; không nới `RequireHttpsMetadata` của production, không skip test.
- Thêm `Dockerfile`, `ci.yml`.

### `bank-training-kyc-service`
- **Restore đang lỗi:** `OpenTelemetry.Api` và `OpenTelemetry.Exporter.OpenTelemetryProtocol` 1.11.2 có lỗ hổng Moderate, repo coi cảnh báo là lỗi. Nâng version, giữ nguyên `TreatWarningsAsErrors`, không dùng `NuGetAudit=false`.
- Dockerfile copy `KycService.sln` nhưng repo chỉ có `KycService.slnx`. Viết lại theo D3.

### `bank-training-identity-mfe`
- **Giữ Angular 19, chưa nâng cấp** (quyết định của user: ưu tiên hoàn thành phần DevOps). Nợ kỹ thuật đã biết: 8 lỗ hổng High trong dependency production; `19.2.25` là bản cuối của nhánh 19 và vẫn nằm trong dải bị ảnh hưởng, nên cách sửa thật là nâng lên 21.
- `ng lint` không chạy được vì thiếu `angular-eslint`: cài bản 19 và thêm cấu hình.
- `federation.config.js` và `package-lock.json` đang bị `.gitignore`: clone sạch không cài và không build được. Đưa cả hai vào git.
- Unit test chưa từng chạy: script dùng sai cờ, Karma trỏ sai thư mục, test lệch với code. Sửa để 87 test chạy và pass, gồm một bug thật (thông báo lỗi khi email đã tồn tại).
- `npm audit --omit=dev --audit-level=high` **chỉ báo cáo, không chặn**, qua input `audit-blocking: false` khai ngay trong `ci.yml` của repo này. Mặc định của workflow là chặn; đổi lại thành chặn khi đã nâng Angular. Không deploy MFE ra môi trường public trước lúc đó.
- Thêm `Dockerfile`, cấu hình nginx, `ci.yml`.

### `Banking-Training` (repo cha)
- Thêm `bank-training-platform/` vào `.gitignore`, cạnh 4 repo con đã có ở đó.

Cả 4 repo ứng dụng có thêm `dependabot.yml` cho action và thư viện.

## 9. Xử lý lỗi

| Tình huống | Hành vi |
|---|---|
| Test, lint, audit fail | `image` không chạy (riêng audit của MFE tạm thời chỉ cảnh báo, mục 8) |
| Trivy fail | Không push, không ký |
| Push xong nhưng ký hoặc SBOM lỗi | Job đỏ. Image nằm trên GHCR nhưng chưa ký; giai đoạn 3 chỉ deploy digest từ run xanh |
| CVE mới làm `master` đỏ dù không đổi code | Nâng version, hoặc `workflow_dispatch` nếu bản vá nằm ở package OS |

## 10. Tiêu chí hoàn thành

1. CI xanh trên `master` của cả 4 repo ứng dụng, không test nào bị skip để cho qua.
2. Có đủ 9 image trên GHCR. `verify-images.yml` xác nhận 9 chữ ký và 9 SBOM, với identity là `bank-training-platform/.github/workflows/image.yml`, được gọi từ đúng repo ứng dụng trên `master`.
3. Một PR cố tình dùng base image có CVE bị Trivy chặn và không có gì được push.
4. Sửa riêng `account-service` thì chỉ một image được đóng; sửa `platform/money` thì đủ 6.
5. README và một tài liệu giải thích pipeline, ngắn gọn, bằng tiếng Việt.

**Trạng thái 2026-12-24:** mục 1, 2, 5 đã đạt trên GitHub. Mục 3 (gate CVE) user quyết định tạm hoãn, mới thử ở local. Mục 4 mới thử bằng mô phỏng.

## 11. Phân công

- **Claude:** viết workflow, Dockerfile, bản sửa ở 4 repo; chạy test và actionlint ở local. Không commit, không push, không xoá.
- **User:** tạo repo `bank-training-platform` (public, trống), commit, push, chuyển package sang Public nếu chưa phải.
- **Thứ tự bắt buộc:** push `bank-training-platform` trước, rồi mới push 4 repo ứng dụng.

## 12. Rủi ro

| Rủi ro | Giảm thiểu |
|---|---|
| MFE chạy với lỗ hổng High đã biết | Chỉ chạy ở local/kind; cảnh báo hiện ở mỗi lần chạy CI; nâng Angular trước khi mở ra internet |
| `./mvnw verify` chậm trên runner (có Testcontainers và `system-tests`) | Đo ở lần chạy đầu rồi mới tối ưu; không cắt test |
| CodeQL chưa hỗ trợ Java 25 hoặc .NET 10 ở `build-mode: none` *(chưa kiểm chứng)* | Kiểm tra ở lần chạy đầu; nếu không được thì dùng build thủ công |
| Chữ ký ghi vĩnh viễn vào Rekor | Các repo đã public, chỉ lộ tên repo và commit SHA |

## 13. Ngoài phạm vi

Nâng version Angular, deploy, bot ghi digest vào GitOps, ECR/AWS, sửa luồng nghiệp vụ, image multi-arch, chạy Playwright E2E.

Ghi nhận cho giai đoạn sau:
- Service Java đặt `server.address: 127.0.0.1`, còn API đọc của `party` và `account` chưa có xác thực (giai đoạn 2–3).
- URL Keycloak production bị đóng cứng trong bundle Angular, cần chuyển sang cấu hình lúc chạy (giai đoạn 3). Trước đó bản production còn lấy nhầm cấu hình dev (`localhost`); đã sửa ở giai đoạn 1.
- `appsettings.Production.json` của IAM dùng cú pháp `${BIẾN}` mà .NET không tự thay; phải truyền cấu hình qua biến môi trường kiểu `Keycloak__Authority` (giai đoạn 3).
- IAM không trả `code` trong body lỗi, nên MFE chưa nhận ra được email trùng khi chạy với IAM thật; `LoginStore` còn cùng lỗi đọc `HttpErrorResponse` (giai đoạn 2).
- MFE dùng lẫn `/login` và `/auth/login`, `/kyc` và `/auth/kyc`; cần chốt một đường dẫn gốc (giai đoạn 2).
- Migration của IAM và KYC không tự chạy khi khởi động, cần Job riêng (giai đoạn 3).

## 14. Stack đã được dùng ở quy mô lớn

| Công cụ | Bằng chứng |
|---|---|
| GitHub Actions | GitHub build GitHub.com bằng Actions: 4.500 runner 32-core đồng thời, khoảng 15.000 job/giờ ([GitHub blog, 2023](https://github.blog/engineering/infrastructure/how-github-uses-github-actions-and-actions-larger-runners-to-build-and-test-github-com/)) |
| Sigstore / cosign | Kubernetes và Python ký bản phát hành chính thức bằng Sigstore ([Linux Foundation, 2022](https://www.linuxfoundation.org/press/sigstore-announces-general-availability-at-sigstorecon)) |
| Trivy, Syft | Chọn vì hợp nhu cầu và đã dùng trong các lab trước; **chưa tìm nguồn công khai** về công ty lớn đang dùng |

Bằng chứng cho ArgoCD, EKS, Terraform sẽ nằm trong spec của giai đoạn tương ứng.
