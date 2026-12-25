# bank-training-platform

Pipeline dùng chung cho hệ thống Digital Banking. Một commit vào `master` của repo ứng dụng tạo ra image đã test, quét lỗ hổng, ký và đẩy lên GHCR. ArgoCD đưa image đó lên môi trường `dev` theo nội dung thư mục `gitops/`.

```mermaid
flowchart LR
  app[ci.yml ở repo ứng dụng] --> b[build-java / build-dotnet / build-angular]
  app --> c[code-scan]
  b -->|artifact apps| i[image]
  i --> g[(GHCR)]
```

| Workflow | Việc làm |
|---|---|
| `build-java.yml` | Maven verify; xác định service có thay đổi |
| `build-dotnet.yml` | Restore (chặn lỗ hổng High), build, test, publish |
| `build-angular.yml` | Audit, lint, test, build |
| `code-scan.yml` | CodeQL; dependency-review ở PR |
| `image.yml` | Đóng image, Trivy, push, SBOM, ký cosign |
| `verify-images.yml` | Chạy tay: kiểm chữ ký và SBOM của 9 image |
| `update-dev.yml` | Mỗi 30 phút hoặc bấm tay: kiểm chữ ký image mới rồi ghi digest vào overlay dev |
| `gitops-check.yml` | Render và kiểm schema mọi overlay |

Image: `ghcr.io/maihai86/bank-training-<service>`. Deploy bằng **digest**; tag `master` chỉ để tìm bản mới nhất.

## Tài liệu

| Doc | Đọc khi |
|---|---|
| [01 — Tổng quan và thiết kế](docs/01-ci-pipeline.md) | Muốn hiểu pipeline làm gì và vì sao thiết kế như vậy |
| [02 — Theo một commit](docs/02-theo-mot-commit.md) | Muốn hiểu từng job, từng lệnh |
| [03 — Vận hành và xử lý sự cố](docs/03-van-hanh.md) | CI đỏ, hoặc cần sửa pipeline |
| [04 — Chọn stack](docs/04-chon-stack.md) | Muốn biết vì sao dùng từng công cụ, có lựa chọn nào khác, production dùng gì |
| [05 — GitOps](docs/05-gitops.md) | Muốn hiểu image lên dev thế nào, rollback ra sao, còn thiếu gì |

## Dựng môi trường dev trên máy

Cần cluster kind tên `k8s-lab`, rồi chạy `bash scripts/bootstrap-cluster.sh`. Chi tiết: [05 — GitOps](docs/05-gitops.md#dựng-lại-từ-đầu).

## Thêm một service

1. Thêm `Dockerfile` ở gốc repo. Build context là thư mục kết quả build, không phải source.
2. Thêm `.github/workflows/ci.yml` gọi `build-<stack>`, `code-scan` và `image`, đều ở `@master`.
3. Thêm tên service và repo vào `scripts/services.txt`, rồi tạo `gitops/apps/<service>/`.
4. Trên GitHub, bật **Settings → Advanced Security → Dependency graph**. Thiếu nó thì job `dependency-review` của mọi PR sẽ đỏ.

## Đổi pipeline

Sửa workflow → `bash scripts/pin-actions.sh .github/workflows` nếu có action mới → push. Lần chạy CI kế tiếp của mọi repo ứng dụng dùng ngay bản mới, không phải sửa gì ở đó.
