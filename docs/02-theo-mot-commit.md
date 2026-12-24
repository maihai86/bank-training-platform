# 02 — Đi từng bước theo một commit

> Quay lại: [README](../README.md) · Trước: [01 — Tổng quan](01-ci-pipeline.md) · Tiếp theo: [03 — Vận hành](03-van-hanh.md)

Tài liệu này theo một commit vào `backend-core-banking` từ lúc push tới khi image được ký. Thời gian lấy từ [run 51602929671](https://github.com/maihai86/backend-core-banking/actions/runs/51602929671).

```mermaid
sequenceDiagram
  participant D as Developer
  participant C as changes
  participant V as verify
  participant S as code-scan
  participant I as image (x6)
  participant G as GHCR
  D->>C: push master
  par chạy song song
    C->>C: tìm service có đổi (5 giây)
  and
    V->>V: build + 191 test (7 phút 20 giây)
  and
    S->>S: CodeQL (2 phút 27 giây)
  end
  C->>I: danh sách service
  V->>I: artifact apps
  I->>I: build, quét Trivy
  I->>G: push, SBOM, ký (cả job khoảng 1,5 phút)
```

## Bước 0 — `ci.yml` nhận sự kiện

File: `.github/workflows/ci.yml` ở repo ứng dụng.

```yaml
on:
  push:
    branches: [master]
  pull_request:
  workflow_dispatch:
```

Ba cách kích hoạt: push vào `master`, mở hoặc cập nhật PR, và bấm nút **Run workflow**. Nút bấm dùng để build lại khi có bản vá CVE mà code không đổi.

```yaml
concurrency:
  group: ci-${{ github.event_name == 'pull_request' && github.ref || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
```

- **PR:** push commit mới thì hủy run cũ, vì kết quả cũ không còn ý nghĩa.
- **`master`:** mỗi run một group riêng, không run nào bị hủy. Nếu dùng chung group, GitHub chỉ giữ một run đang chờ, và run bị bỏ có thể chứa thay đổi của một service khác.

## Bước 1 — `changes`: service nào cần đóng image

File: [`build-java.yml`](../.github/workflows/build-java.yml), job `changes`. Chỉ có ở Java, vì các repo khác chỉ có một service.

1. **Chọn mốc so sánh.** Trên `master` là commit của **lần chạy xanh gần nhất**, hỏi qua GitHub API. Với PR là nhánh đích. Bấm tay thì không có mốc.
2. **Liệt kê file đã đổi** từ mốc tới hiện tại, bằng `git diff --no-renames`. Cờ này làm việc chuyển file từ thư mục A sang B được tính là đổi cả A lẫn B.
3. **Quy file ra service:**

| File đổi | Kết quả |
|---|---|
| `account-service/...` | Đóng `account-service` |
| `platform/`, `pom.xml`, `Dockerfile`, `.github/`... | Đóng cả 6, vì là phần dùng chung |
| `*.md`, `docker/`, `system-tests/` | Bỏ qua, không đi vào image |
| Không có mốc so sánh | Đóng cả 6 |

**Vì sao so với lần xanh gần nhất?** Giả sử so với lần push trước:

1. Push 1 sửa `account`, nhưng run fail nên không có image.
2. Push 2 chỉ sửa `ledger`, run xanh, chỉ đóng `ledger`.
3. Thay đổi của `account` không bao giờ được đóng image, trong khi CI vẫn xanh.

So với lần xanh gần nhất thì push 2 thấy cả hai thay đổi và đóng cả hai.

## Bước 2 — `verify`: build và test

| Stack | Lệnh chính | Điều đáng chú ý |
|---|---|---|
| Java | `./mvnw -B verify` | Test tự bật Postgres, Kafka, Keycloak thật bằng Testcontainers |
| .NET | `restore` → `build` → `test` → `publish` | `restore` fail nếu có package lỗ hổng High hoặc Critical |
| Angular | `npm ci` → audit → lint → test → build | `npm ci` cài đúng version trong lock file |

Kết quả build được gom vào `apps/<service>/` rồi tải lên thành artifact `apps`:

```bash
cp "$service"/target/"$service"-*.jar "apps/$service/app.jar"
```

Đây là bước lâu nhất: 7 phút 20 giây trên tổng 9 phút 17 giây của core banking. Nếu cần tăng tốc thì tăng ở đây trước.

## Bước 3 — `code-scan`: quét source code

File: [`code-scan.yml`](../.github/workflows/code-scan.yml). Chạy song song với `verify`.

- **CodeQL** tìm lỗi bảo mật trong code mình viết, như SQL injection. Kết quả ở tab **Security → Code scanning**.
- **dependency-review** chỉ chạy ở PR: báo lỗi nếu PR thêm thư viện có lỗ hổng High. Trên `master` nó hiện `skipped`, đó là bình thường.

`image` **không** chờ `code-scan`. CodeQL là tín hiệu để xem xét, chưa phải cổng chặn.

## Bước 4 — `image`: đóng gói, quét, ký

File: [`image.yml`](../.github/workflows/image.yml). Core banking chạy 6 job này song song, mỗi service một job. Thời gian dưới đây là của `party-service`.

### 4.1 Build image (6 giây)

```bash
docker build -t "$REF" -f Dockerfile --build-context src=. "apps/$SERVICE"
```

Tham số cuối là **build context**: thư mục mà `COPY` trong Dockerfile nhìn thấy. Ở đây là kết quả build, không phải source. `--build-context src=.` là context phụ, cho Dockerfile lấy thêm file từ repo; MFE dùng nó để lấy cấu hình nginx.

Dockerfile Java tách jar thành nhiều layer. Thư viện ít đổi nằm ở layer dưới, code nằm ở layer trên cùng, nên sửa code chỉ phải tải lại một layer nhỏ. Image chạy bằng user thường, không phải root.

### 4.2 Quét bằng Trivy (38 giây)

Trivy chạy hai lần trên cùng image:

| Lần | Mục đích | Chặn không |
|---|---|---|
| Report | Mọi mức độ, đưa lên tab Security | Không |
| **Gate** | CRITICAL và HIGH **đã có bản vá** | **Có**, `--exit-code 1` |

Trivy tìm trong cả package của hệ điều hành lẫn thư viện bên trong jar. Ví dụ trước khi vá, nó chặn image Java vì Tomcat 11.0.27 và image dùng Kafka vì `lz4-java`.

Từ đây trở đi chỉ chạy khi là `master`, nhờ `if: env.PUSH == 'true'`.

### 4.3 Push và lấy digest (9 giây)

```bash
docker push "$REF"
digest="$(docker buildx imagetools inspect "$REF" --format '{{.Manifest.Digest}}')"
```

Đăng nhập GHCR bằng `GITHUB_TOKEN`, thứ GitHub tự cấp cho mỗi job và hết hạn khi job xong. Không có mật khẩu nào phải lưu.

### 4.4 Tạo SBOM (5 giây)

Syft liệt kê mọi package trong image, ghi ra `sbom.spdx.json` theo chuẩn SPDX.

### 4.5 Ký (7 giây)

```bash
cosign sign --yes "$IMAGE"
cosign attest --yes --type spdxjson --predicate sbom.spdx.json "$IMAGE"
```

Lệnh đầu ký image, lệnh sau ký SBOM và gắn nó vào image. Không có private key nào được lưu:

```mermaid
sequenceDiagram
  participant J as job image
  participant O as GitHub OIDC
  participant F as Fulcio
  participant R as Rekor
  participant G as GHCR
  J->>O: xin token (cần id-token: write)
  O-->>J: token: tôi là image.yml, gọi từ repo X, nhánh master
  J->>J: tạo cặp key tạm trong bộ nhớ
  J->>F: token + public key
  F-->>J: chứng chỉ sống khoảng 10 phút, ghi danh tính trên
  J->>R: ghi chữ ký vào log công khai
  J->>G: đẩy chữ ký lên cạnh image
  J->>J: bỏ private key
```

### 4.6 Dời tag `master` (2 giây)

Tag `master` được dời **sau khi ký**, để không bao giờ trỏ vào image chưa ký. Hai lớp bảo vệ:

- Nếu `master` đã có commit mới hơn thì bỏ qua, để một run cũ chạy chậm không kéo tag lùi lại.
- So digest của tag với digest đã ký, lệch thì job đỏ.

## Bước 5 — Kiểm chữ ký

[`scripts/verify-images.sh`](../scripts/verify-images.sh) kiểm 9 image, mỗi image hai mục: chữ ký và SBOM. Điều kiện để tin một image:

| Điều kiện | Chặn trường hợp |
|---|---|
| Ký bởi `image.yml` trên `master` của repo này | Image do workflow khác ký |
| Được gọi từ đúng repo ứng dụng | Người lạ gọi `image.yml` từ repo của họ. Repo này public nên ai cũng gọi được |
| Chạy trên nhánh `master` | Image build từ branch chưa duyệt |

**Một chữ ký hợp lệ chưa đủ để tin; phải kiểm ai đã ký.** Đã thử kiểm image KYC như thể nó do repo IAM tạo ra: cosign từ chối, dù chữ ký hợp lệ.

Hiện việc kiểm này chạy bằng tay. Cluster chưa tự từ chối image không có chữ ký; việc đó thuộc giai đoạn GitOps.
