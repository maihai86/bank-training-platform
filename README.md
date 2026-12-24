# bank-training-platform

Pipeline dùng chung cho hệ thống Digital Banking. Một commit vào `master` của repo ứng dụng tạo ra image đã test, quét lỗ hổng, ký và đẩy lên GHCR.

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

Image: `ghcr.io/maihai86/bank-training-<service>`. Deploy bằng **digest**; tag `master` chỉ để tìm bản mới nhất.

Giải thích: [docs/01-ci-pipeline.md](docs/01-ci-pipeline.md).

## Thêm một service

1. Thêm `Dockerfile` ở gốc repo. Build context là thư mục kết quả build, không phải source.
2. Thêm `.github/workflows/ci.yml` gọi `build-<stack>`, `code-scan` và `image`, đều ở `@master`.
3. Thêm tên service vào `scripts/verify-images.sh`.
4. Trên GitHub, bật **Settings → Advanced Security → Dependency graph**. Thiếu nó thì job `dependency-review` của mọi PR sẽ đỏ.

## Đổi pipeline

Sửa workflow → `bash scripts/pin-actions.sh .github/workflows` nếu có action mới → push. Lần chạy CI kế tiếp của mọi repo ứng dụng dùng ngay bản mới, không phải sửa gì ở đó.
