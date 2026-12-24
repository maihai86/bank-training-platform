# 03 — Vận hành và xử lý sự cố

> Quay lại: [README](../README.md) · Trước: [02 — Theo một commit](02-theo-mot-commit.md)

## Xem kết quả ở đâu

| Muốn biết | Xem ở |
|---|---|
| CI xanh hay đỏ | Tab **Actions** của repo ứng dụng |
| Digest của image vừa build | Mở run → **Summary**, cuối trang |
| Lỗ hổng trong code và image | Tab **Security → Code scanning** |
| Danh sách image | GitHub profile → **Packages** |
| Cả 9 image có chữ ký không | Chạy workflow [`verify-images`](https://github.com/maihai86/bank-training-platform/actions/workflows/verify-images.yml) |

## Việc thường làm

**Build lại mà không đổi code** (thường để lấy bản vá hệ điều hành): repo ứng dụng → **Actions** → **ci** → **Run workflow**.

**Sửa pipeline:** sửa file trong `.github/workflows/` của repo này rồi push. Lần chạy kế tiếp của mọi repo ứng dụng dùng ngay bản mới. Lỗi ở đây làm đỏ cả 4 repo, nên sau khi push hãy chạy thử một repo nhỏ như KYC.

**Kiểm một image trên máy mình:**

```bash
cosign verify ghcr.io/maihai86/bank-training-kyc-service:master \
  --certificate-identity-regexp '^https://github.com/maihai86/bank-training-platform/\.github/workflows/image\.yml@refs/heads/master$' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-github-workflow-repository maihai86/bank-training-kyc-service \
  --certificate-github-workflow-ref refs/heads/master
```

## CI đỏ thì làm gì

Mở run, bấm vào job đỏ, xem step đỏ đầu tiên:

| Step đỏ | Nguyên nhân thường gặp | Cách xử lý |
|---|---|---|
| `Build + toàn bộ test`, `Test`, `npm run test:ci` | Test hỏng | Chạy cùng lệnh đó ở local. Không skip test để cho qua |
| `Restore` (.NET) | Package có lỗ hổng High hoặc Critical | Nâng version package được nêu trong log |
| `Audit dependency production` | Thư viện npm có lỗ hổng, hoặc registry không trả lời | Đọc thông báo: hai trường hợp có nội dung khác nhau |
| `Trivy gate` | Image có lỗ hổng đã có bản vá | Xem mục dưới |
| `cosign-installer` | Tải file thất bại, thường do mạng | **Re-run failed jobs** |
| `dependency-review` | PR thêm thư viện có lỗ hổng, hoặc chưa bật Dependency graph | Đọc thông báo; bật ở **Settings → Advanced Security** |

### `Trivy gate` đỏ dù không ai đổi code

Bình thường: CVE mới được công bố liên tục. Bảng trong log cho biết package nào và version nào đã vá.

- **Package hệ điều hành:** chạy lại workflow. Dockerfile Java và MFE có `apk upgrade`; image .NET lấy base mới từ Microsoft.
- **Thư viện:** nâng version trong `pom.xml`, `.csproj` hoặc `package.json`. Nếu thư viện đi theo framework và framework chưa cập nhật thì ghi đè version, kèm comment ghi CVE và lúc nào bỏ được. Ví dụ: `tomcat.version` trong `pom.xml` của core banking.

**Quét ở local cho Java phải dùng clone mới.** Khi chỉ đổi version thư viện, Maven có thể giữ nguyên jar cũ trong `target/`, và bạn sẽ quét nhầm bản cũ.

## Các sự cố đã gặp khi dựng pipeline

Phần này đáng đọc nhất, vì mỗi dòng là một lỗi thật.

| Sự cố | Nguyên nhân | Bài học |
|---|---|---|
| Tag `master` không có chữ ký dù job xanh | `docker buildx imagetools create` bọc image vào manifest list mới, digest khác với digest đã ký | Kiểm kết quả cuối cùng, không chỉ kiểm từng bước. Giờ job tự so digest |
| MFE chạy **0 test mà vẫn báo thành công** | Karma trỏ sai thư mục | Xanh chưa chắc là đã kiểm. Xem số test đã chạy |
| MFE không build được từ bản clone sạch | `federation.config.js` và `package-lock.json` nằm trong `.gitignore` | Luôn thử build từ bản clone sạch |
| MFE bản production gọi API về `localhost` | `angular.json` thiếu `fileReplacements` | Mở image ra xem bên trong có gì |
| Thay đổi của run fail có thể bị bỏ quên | So với lần push trước thay vì lần xanh gần nhất | Nghĩ cả trường hợp lần chạy trước fail |
| KYC không restore được | Package có lỗ hổng, repo coi cảnh báo là lỗi | Nâng version, không tắt cảnh báo |
| `verify-images` đỏ ở bước cài cosign | Tải file thất bại, chạy lại thì xanh | Phân biệt lỗi hạ tầng với lỗi thật trước khi sửa code |

## Việc còn để lại

| Việc | Vì sao hoãn |
|---|---|
| Nâng `identity-mfe` lên Angular 21 | Angular 19 không còn bản vá cho các lỗ hổng High. `ci.yml` đang đặt `audit-blocking: false`. **Không mở app này ra internet trước khi nâng** |
| Thử gate CVE bằng một PR thật | Đã chặn đúng ở local, chưa thử trên GitHub |
| Thử sửa một service và xem chỉ đóng một image | Đã đúng trong mô phỏng, chưa thử trên GitHub |
| Merge các PR của Dependabot | Có bản major, cần xem từng cái |
| Cluster tự từ chối image không có chữ ký | Thuộc giai đoạn GitOps |
