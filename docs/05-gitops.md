# 05 — GitOps: đưa image lên dev

> Quay lại: [README](../README.md) · Trước: [04 — Chọn stack](04-chon-stack.md) · Khi có sự cố: [03 — Vận hành](03-van-hanh.md)

**Trạng thái (2026-12-25):** 9 service chạy ở môi trường `dev` trên cluster kind `k8s-lab`. Phần chưa làm và chưa kiểm nằm ở [mục 7](#7-chưa-làm-và-chưa-kiểm).

## 1. Khái niệm

| Từ | Nghĩa |
|---|---|
| **GitOps** | Git ghi hệ thống *phải* như thế nào, một chương trình trong cluster làm cho thực tế khớp với Git |
| **Sync** | ArgoCD áp nội dung trong Git lên cluster |
| **Drift** | Cluster khác với Git, thường do có người sửa tay |
| **Self-heal** | ArgoCD tự đưa phần bị sửa tay về đúng Git |
| **Prune** | Gỡ khỏi Git thì ArgoCD xóa khỏi cluster |
| **Digest** | Mã băm của image. Khác với tag, digest không bao giờ trỏ sang nội dung khác |
| **Overlay** | Phần khác biệt của một môi trường, đặt chồng lên phần chung (`base`) |

Khác biệt lớn nhất so với cách CI tự chạy `kubectl apply`: **CI không giữ quyền vào cluster**. Cluster tự kéo từ Git.

## 2. Một thay đổi đi tới dev thế nào

```mermaid
sequenceDiagram
  participant CI as CI ở repo ứng dụng
  participant R as GHCR
  participant U as update-dev
  participant G as Git (repo platform)
  participant A as ArgoCD
  participant K as bank-dev
  CI->>R: đẩy image đã quét và ký
  U->>R: lấy digest, kiểm chữ ký
  U->>G: commit digest mới
  A->>G: đọc Git định kỳ
  A->>K: Job migration (chỉ IAM, KYC)
  A->>K: thay pod, giữ pod cũ tới khi pod mới sẵn sàng
```

Số liệu thật của KYC ngày 2026-12-25:

| Giờ | Chuyện xảy ra |
|---|---|
| 21:15:01 | CI tạo image mới |
| 21:16:47 | `update-dev` bắt đầu (bấm tay) |
| 21:17:09 | Bot commit `4e5bf8b`, chỉ đổi digest của KYC |
| 21:23:02 | ArgoCD chạy Job migration |
| 21:23:17 | Bản mới được deploy; 8 service khác không khởi động lại |

Đoạn chờ dài nhất là ArgoCD đọc Git: khoảng 6 phút ở lần này. Production thường dùng webhook để rút xuống vài giây; cluster trên máy cá nhân không nhận được webhook từ GitHub.

## 3. Cấu trúc

| Đường dẫn | Chứa gì |
|---|---|
| `gitops/bootstrap/root-app.yaml` | Áp tay một lần. Mọi thứ còn lại tự sinh ra từ đây |
| `gitops/argocd/` | Khai báo cho ArgoCD: operator, dữ liệu, ứng dụng, phân quyền theo môi trường |
| `gitops/platform/` | CA nội bộ và gateway, dùng chung cả cluster |
| `gitops/data/` | PostgreSQL, Kafka, Redis, Azurite, Keycloak, secret, luật mạng |
| `gitops/apps/_base/` | Khung chung cho service Java, .NET và web |
| `gitops/apps/<service>/overlays/dev/` | **Digest đang chạy ở dev** |
| `gitops/hold.txt` | Service tạm ngừng tự cập nhật |

Mỗi thư mục `apps/<service>/overlays/<env>` tự thành một Application, nên thêm service là thêm thư mục.

### Dựng lại từ đầu

```bash
kind create cluster --name k8s-lab
bash scripts/bootstrap-cluster.sh
```

Script cài ArgoCD, Envoy Gateway, External Secrets, Vault, nạp secret rồi áp root app; phần còn lại ArgoCD tự dựng. Thành phần nào đã cài thì script giữ nguyên. **Mới chạy trên cluster đã có sẵn mọi thứ, chưa thử trên cluster trống.**

## 4. Quyết định và cái giá

| Quyết định | Vì sao | Cái giá |
|---|---|---|
| Platform **tự kéo** digest, CI không đẩy sang | Không cần secret giữa các repo; image có chữ ký sai không được bot ghi vào Git | dev cập nhật trễ hơn |
| Deploy bằng digest, không bằng tag | Biết chính xác bản nào đang chạy, rollback đúng bản cũ | Khó đọc bằng mắt |
| Migration của IAM, KYC là Job chạy trước, dùng chính image sắp deploy | Migration lỗi thì bản cũ vẫn chạy | Migration phải tương thích với phiên bản liền trước |
| Prune bật cho ứng dụng, **tắt cho dữ liệu** | Gỡ nhầm một file không làm mất database | Dữ liệu thừa phải dọn tay |
| Schema để kiểm manifest nằm sẵn trong repo | CI không phụ thuộc mạng | Dùng loại resource chuẩn mới thì phải thêm schema, nếu không nó bị bỏ qua |

## 5. Bảo mật

- **Secret:** `seed-secrets.sh` sinh mật khẩu ngẫu nhiên vào Vault, External Secrets đưa vào Kubernetes. Git chỉ chứa tên và đường dẫn.
- **Database:** mỗi role chỉ vào được database của mình. Ứng dụng Java không sở hữu bảng, chỉ role chạy migration sở hữu.
- **Mạng:** chặn mặc định chiều vào, mở đúng đường cần gọi. Ví dụ chỉ account, payment và eod-recon gọi được ledger. Chiều ra chưa chặn.
- **Pod:** chuẩn `restricted` của Kubernetes: không root, không capability. Service ứng dụng có thêm root filesystem chỉ đọc.
- **Ngoại lệ có chủ ý:** realm Keycloak chứa user thử nghiệm với mật khẩu công khai. Chỉ dùng cho lab.

## 6. Đã kiểm

| Kiểm | Kết quả |
|---|---|
| 9 service | `Synced`, `Healthy`, không container nào phải khởi động lại |
| Image mới lên dev | Đạt, số liệu ở mục 2 |
| Rollback | Đạt: 16 giây kể từ lúc yêu cầu ArgoCD đọc Git |
| Sửa tay `ledger-service` từ 1 lên 2 replica | ArgoCD đưa về 1 sau khoảng 1 giây |
| Luật mạng | account, payment gọi được ledger; party và Redis bị chặn |
| Secret | 15 giá trị đã sinh, không giá trị nào có trong lịch sử Git |
| RAM | Môi trường dev dùng khoảng 3,3 GB |

## 7. Chưa làm và chưa kiểm

| Mục | Ghi chú |
|---|---|
| **Chuyển tiền trên cluster** | **Chưa kiểm.** Mới biết service khởi động và kết nối được, chưa biết nghiệp vụ chạy đúng. Script có sẵn nhưng chưa chạy lần nào: `bash scripts/e2e-transfer.sh dev` |
| `update-dev` tự chạy theo lịch | Mới chạy bằng tay. Lịch 30 phút chưa thấy kích hoạt |
| `hold` trên GitHub | Đã đúng khi chạy script trên máy, chưa thử bằng workflow |
| Staging và promotion | Để sau. Manifest và script có trong [plan](superpowers/plans/2026-12-24-gitops-kind.md), Task 9 |
| Cluster từ chối image không có chữ ký | Để sau. Hiện chữ ký chỉ được kiểm trong `update-dev`, nên digest do **người** commit tay không được kiểm |
| AWS | Giai đoạn riêng |

## 8. Câu hỏi phỏng vấn

- **"What happens after you merge a change?"** — *CI builds, scans and signs one image. A workflow verifies the signature and commits the new digest to Git. Argo CD sees the commit, runs the database migration, then does a rolling update.*
- **"How do you roll back?"** — *We revert the commit that changed the digest. The old image is still in the registry, so nothing is rebuilt. In our test it took 16 seconds after we asked Argo CD to refresh. The database is not rolled back, so migrations must stay backward compatible.*
- **"Why not let CI deploy directly?"** — *Then CI needs cluster credentials, and nobody notices manual changes. With GitOps the cluster pulls from Git and corrects drift by itself.*
- **"What would you change for production?"** — *Separate clusters or accounts per environment, managed databases, webhooks instead of polling, promotion through pull requests, and signature checks at admission.*
