# 01 — Pipeline CI: tổng quan và thiết kế

> Quay lại: [README](../README.md) · Tiếp theo: [02 — Đi từng bước theo một commit](02-theo-mot-commit.md) · [03 — Vận hành và xử lý sự cố](03-van-hanh.md)

## Pipeline này làm gì

Bạn push code lên `master` của một repo ứng dụng. Vài phút sau, trên GHCR có một image **đã test, đã quét lỗ hổng, đã ký**, sẵn sàng để deploy. Không ai phải build hay push tay.

**Nguyên tắc chính: thứ được test phải chính là thứ được ship.** Code được build một lần, test trên bản build đó, rồi đóng đúng bản đó vào image.

## Khái niệm cần biết

| Thuật ngữ | Nghĩa |
|---|---|
| **Workflow / job / step** | Workflow là một file YAML. Mỗi job chạy trên một máy riêng, các job chạy song song trừ khi khai `needs`. Step là từng lệnh trong job |
| **Runner** | Máy ảo GitHub cấp cho mỗi job, dùng xong thì bỏ. Job sau không thấy file của job trước |
| **Reusable workflow** | Workflow được workflow khác gọi, giống gọi hàm. Khai bằng `on: workflow_call` |
| **Artifact** | File được tải lên GitHub để chuyển từ job này sang job khác |
| **Tag và digest** | Tag (`:master`) là nhãn, dời được sang image khác. Digest (`sha256:...`) là mã băm của nội dung, không đổi được. Deploy luôn dùng digest |
| **SBOM** | Danh sách mọi thư viện có trong image. Khi có CVE mới, tra được ngay image nào bị ảnh hưởng |
| **OIDC** | GitHub cấp cho job một "giấy tờ tùy thân" ngắn hạn, chứng minh job đang chạy workflow nào, ở repo nào |

## Kiến trúc

```mermaid
flowchart LR
  subgraph apps["4 repo ứng dụng"]
    core["backend-core-banking<br/>6 service Java"]
    iam["iam-service<br/>.NET"]
    kyc["kyc-service<br/>.NET"]
    mfe["identity-mfe<br/>Angular"]
  end
  subgraph plat["bank-training-platform"]
    build["build-java, build-dotnet,<br/>build-angular"]
    scan["code-scan"]
    image["image"]
  end
  ghcr[("GHCR<br/>9 image đã ký")]
  core & iam & kyc & mfe -->|"ci.yml gọi"| build
  core & iam & kyc & mfe --> scan
  build -->|"artifact apps"| image
  image --> ghcr
```

Mỗi repo ứng dụng chỉ có một file `ci.yml` ngắn, nói **cần chạy gì**. Repo này chứa phần **chạy như thế nào**. Sửa pipeline ở một chỗ là cả 4 repo dùng ngay.

### Vì sao tách build và image

`build-*` khác nhau theo ngôn ngữ, còn từ bước đóng image trở đi thì mọi ngôn ngữ giống nhau. Hai phần nối với nhau bằng một quy ước duy nhất:

> `build-*` tải lên một artifact tên `apps`, trong đó mỗi service có một thư mục `<service>/`.

`image.yml` chỉ cần biết quy ước này. Thêm ngôn ngữ mới thì viết thêm một `build-<stack>.yml`, không đụng tới phần quét, ký, push.

## Các quyết định chính

| Quyết định | Lý do | Cái giá |
|---|---|---|
| Build trên runner, Dockerfile chỉ `COPY` | jOOQ sinh code bằng Testcontainers, cần Docker lúc build. Không build hai lần nên không lo hai bản khác nhau | `docker build .` trên máy cá nhân không chạy ngay, phải build trước |
| Trivy chạy **trước** khi push | Image có lỗ hổng không bao giờ có mặt trên registry | Mỗi image chờ thêm khoảng 20–40 giây |
| Chỉ chặn CRITICAL/HIGH **đã có bản vá** | Mỗi lần đỏ đều có việc cụ thể để làm | Lỗ hổng chưa có bản vá vẫn lọt, chỉ hiện ở tab Security |
| Ký keyless bằng cosign | Không có private key để quản lý và để lộ | Tên repo và commit SHA nằm vĩnh viễn trong log công khai Rekor |
| Chạy cả bộ test, chỉ đóng image service có thay đổi | Service này có thể làm hỏng service kia, nên test phải đủ. Đóng lại thứ không đổi thì chỉ gây deploy thừa | Cần logic so sánh thay đổi |
| PR không push, không ký | Code chưa duyệt không được tạo ra image | Muốn thử image của PR phải tự build |

### `@master` hay SHA

Repo ứng dụng trao cho pipeline quyền push image và ký, nên cách ghi phiên bản là một quyết định bảo mật.

| | `@master` (đang dùng) | `@<commit SHA>` |
|---|---|---|
| Sửa pipeline | Push một repo, mọi repo dùng ngay | Phải nâng SHA ở từng repo |
| Pipeline có lỗi | Hỏng mọi repo cùng lúc | Chỉ hỏng repo đã nâng |
| Ai điều khiển được build | Ai push được vào repo này | Repo ứng dụng tự duyệt trước khi nâng |
| Hợp với | Một người hoặc một team sở hữu tất cả | Nhiều team dùng chung pipeline |

Ở đây một người sở hữu cả 5 repo, nên SHA chỉ thêm việc mà không thêm an toàn. Khi có nhiều team: chuyển sang SHA, hoặc bật branch protection cho repo này.

Action của bên thứ ba (`actions/checkout`, `cosign-installer`...) **luôn ghim SHA**: đó là code của người khác, và tag có thể bị đổi sang commit độc.

## Kết quả chạy thật (2026-12-24)

| Repo | Thời gian cả run | Test | Image |
|---|---|---|---|
| `backend-core-banking` | 9 phút 17 giây | 191 | 6 |
| `bank-training-iam-service` | 2 phút 24 giây | 66 | 1 |
| `bank-training-kyc-service` | 2 phút 20 giây | 29 | 1 |
| `bank-training-identity-mfe` | 2 phút 7 giây | 87 | 1 |

[`verify-images`](https://github.com/maihai86/bank-training-platform/actions/runs/51605517177) xác nhận cả 9 image: chữ ký hợp lệ, có SBOM, do đúng repo tạo ra. Số test lấy từ lần chạy ở máy local với cùng code.

**Chưa nghiệm thu trên GitHub:** PR có base image lỗi bị chặn (mới thử ở local), và sửa một service thì chỉ đóng một image (mới thử bằng mô phỏng).

## Câu hỏi phỏng vấn

**How do you make sure what you tested is what you ship?**
Build once on the runner, run the tests against that build, and have the Dockerfile only copy it. From there everything refers to the image by digest, so it cannot change silently.

**How do you secure the software supply chain?**
Third-party actions are pinned by commit SHA and jobs get least-privilege tokens. Images are scanned before they are pushed, then signed with keyless cosign and shipped with an SBOM. Verification checks not only that the signature is valid, but which workflow, repository and branch produced it.

**How do you handle a repository with several services?**
Run the full test suite every time, because services can break each other, but only package what changed. Compare against the last green run, not the previous push; otherwise a change from a failed run is never packaged.

**Would you pin reusable workflows to a SHA?**
It depends on ownership. With many teams, yes: each team reviews pipeline changes before adopting them. With a single owner it only adds work, so I track the branch and protect it instead.
