# 04 — Chọn stack: dùng gì, vì sao, và production dùng gì

> Quay lại: [README](../README.md) · Thiết kế GitOps: [spec](superpowers/specs/2026-12-24-gitops-kind-design.md)

**Cách đọc bằng chứng.** Cột "Ai dùng" chỉ ghi công ty có trong nguồn đã mở ra đọc ngày 2026-12-24. Phần lớn là danh sách người dùng do chính công ty tự khai: nó chứng minh **có dùng**, không cho biết quy mô hay dùng ở phần nào. Chỗ nào là nhận định của tài liệu này thì có ghi rõ.

**Trạng thái.** CI và GitOps cho `dev` đang chạy ([05 — GitOps](05-gitops.md)). Kyverno chưa bật; phần AWS mới ở mức thiết kế.

## 1. Tóm tắt

| Lớp | POC dùng | Lựa chọn khác | Production thường dùng (nhận định) |
|---|---|---|---|
| CI | GitHub Actions | GitLab CI, Jenkins | Cái đi kèm nơi chứa code |
| Registry | GHCR | ECR, Harbor, Artifactory | Registry của cloud đang chạy |
| Quét lỗ hổng | Trivy | Grype, Snyk | Một công cụ trong CI, thêm quét định kỳ ở registry |
| Ký image | cosign keyless | cosign với KMS, Notation | KMS nếu không được gửi dữ liệu lên log công khai |
| Nền chạy | Kubernetes (kind) | ECS, Cloud Run, VM | EKS/AKS/GKE; **ECS** khi chỉ dùng AWS và muốn ít vận hành |
| CD | Argo CD | Flux, pipeline tự push | Argo CD hoặc Flux |
| Manifest | Kustomize | Helm | Cả hai: Helm cho phần mềm bên thứ ba, một trong hai cho ứng dụng nhà |
| PostgreSQL | CloudNativePG | RDS/Aurora, Zalando operator | **Dịch vụ managed** nếu ở trên cloud |
| Kafka | Strimzi | MSK, Confluent, SQS/SNS | **Dịch vụ managed** nếu ở trên cloud |
| Secret | Vault + External Secrets | Secrets Manager, Sealed Secrets, SOPS | Secrets Manager hoặc Vault, đồng bộ bằng External Secrets |
| Cửa vào | Envoy Gateway (Gateway API) | Ingress controller, ALB, Istio | Load balancer của cloud, cộng Gateway API |
| Policy | Kyverno | OPA Gatekeeper, ValidatingAdmissionPolicy | Kyverno hoặc Gatekeeper |
| Định danh | Keycloak | Cognito, Auth0, Okta | Tùy yêu cầu lưu dữ liệu trong nước và chi phí |
| Hạ tầng dạng code (giai đoạn AWS) | Terraform | OpenTofu, CDK, Pulumi, Crossplane | Terraform hoặc OpenTofu |

## 2. Điều rút ra cho production

1. **Dữ liệu là chỗ POC khác production nhiều nhất.** Trên cloud, mặc định nên chọn database và Kafka managed: nhà cung cấp lo backup, vá lỗi, chuyển vùng khi hỏng. Tự chạy bằng operator hợp lý khi on-prem, đa cloud, hoặc đã có đội vận hành riêng.
2. **Tách môi trường mạnh hơn.** POC tách bằng namespace. Production nên tách cluster, tốt hơn nữa là tách AWS account, để sự cố hoặc quyền bị lộ ở dev không chạm tới prod.
3. **Phần giống production là quy trình:** build một lần, ký, promote cùng một digest qua PR, Git quyết định trạng thái, cluster từ chối image lạ. Đổi công cụ thì các nguyên tắc này vẫn giữ.

## 3. Từng lựa chọn

### Tổ chức repo: mỗi nhóm service một repo, cộng một repo platform

| | Nhiều repo (đang dùng) | Một repo chung (monorepo) |
|---|---|---|
| Thay đổi chạm nhiều service | Nhiều PR, phải lo thứ tự | Một commit |
| Build | Repo nào đổi thì build repo đó | Phải tự lọc service có đổi |
| Quyền | Tách theo repo | Chung repo, dựa vào `CODEOWNERS` |
| Ghi digest để deploy | Khác repo, nên platform tự kéo | Token mặc định là đủ |

- **Vì sao:** các repo ứng dụng có sẵn và khác stack. Tách cấu hình deploy khỏi source code cũng là điều [ArgoCD khuyến nghị](https://argo-cd.readthedocs.io/en/stable/user-guide/best_practices/): quyền sửa code và quyền đổi thứ đang chạy nên khác nhau.
- **Khi nào chọn khác:** monorepo hợp khi một team sở hữu tất cả và hay đổi nhiều service cùng lúc. `backend-core-banking` là một ví dụ nhỏ: 6 service chung repo, CI chỉ đóng image service có thay đổi.

### CI: GitHub Actions
- **Vì sao:** code đã nằm trên GitHub, JD của Money Forward yêu cầu, và có OIDC nên ký image hay vào AWS không cần lưu key dài hạn.
- **Khi nào chọn khác:** GitLab CI nếu code ở GitLab hoặc cần tự host trọn bộ. Jenkins khi đã đầu tư nhiều vào đó hoặc môi trường không ra Internet; đổi lại phải tự vận hành server và plugin.

### Ký image: cosign keyless
- **Vì sao:** không có private key để lộ. Chữ ký gắn với workflow đã tạo ra image, nên kiểm được "image này do pipeline nào làm ra".
- **Đánh đổi:** tên repo và workflow nằm trên log công khai (Rekor). Ngân hàng thường cần Sigstore nội bộ hoặc ký bằng KMS (nhận định).
- **Ai dùng:** [Kubernetes](https://kubernetes.io/docs/tasks/administer-cluster/verify-signed-artifacts/) ký bản phát hành bằng cosign.

### Nền chạy: Kubernetes
- **Vì sao:** cùng một bộ manifest chạy được trên AWS, Azure, GCP và on-prem, đúng mục tiêu đa cloud. Argo CD và Kyverno cũng chỉ chạy với Kubernetes.
- **ECS hơn ở đâu:** không phải nâng cấp cluster, ít khái niệm. JD của Money Forward ghi **ECS**, nên cần nói được cả hai. Argo CD **không** deploy lên ECS.
- **Ai dùng:** [HSBC, KOHO](https://aws.amazon.com/eks/customers/) trên EKS; [Galaxy FinX](https://www.cncf.io/case-studies/galaxy-finx/), nền tảng ngân hàng số, có hơn 100 cluster và chuẩn hóa trên EKS.

### CD: Argo CD

| | Argo CD | Flux | CI tự `kubectl apply` |
|---|---|---|---|
| Ai giữ quyền vào cluster | Cluster tự kéo | Cluster tự kéo | **CI giữ credential của cluster** |
| Phát hiện sửa tay | Có | Có | Không |
| Giao diện | Có sẵn | Không có sẵn | Log của CI |
| Hợp với | Nhiều team, cần nhìn trạng thái | Đội platform thích thuần CLI và CRD | Dự án rất nhỏ |

- **Vì sao:** JD yêu cầu; có giao diện và `AppProject` để phân quyền theo team.
- **Ai dùng:** [danh sách chính thức](https://raw.githubusercontent.com/argoproj/argo-cd/master/USERS.md) có **Money Forward**, **Techcombank**, Capital One, Deutsche Bank, Intuit, Adobe. [Adobe](https://www.cncf.io/case-studies/adobe/) quản lý hơn 6.000 service. Theo [khảo sát CNCF 2025](https://cncf.io/announcements/2025/07/24/cncf-end-user-survey-finds-argo-cd-as-majority-adopted-gitops-solution-for-kubernetes), Argo CD chạy ở gần 60% cluster; người trả lời là người dùng Argo CD nên con số có thể cao hơn thực tế.
- **Flux cũng có ngân hàng dùng:** [DKB Deutsche Kreditbank](https://fluxcd.io/adopters/).
- **Trên AWS:** có [Argo CD do AWS vận hành](https://docs.aws.amazon.com/eks/latest/userguide/argocd.html) (EKS Capability), đáng cân nhắc thay cho tự cài.

### Cập nhật image: workflow ở platform tự kéo
- **Vì sao:** không cần secret giữa các repo, và chữ ký được kiểm trước khi digest vào Git.
- **Khi nào chọn khác:** nhiều team cần deploy ngay khi build xong thì cho CI đẩy qua **GitHub App**. **Argo CD Image Updater** ít phải viết workflow, nhưng cluster phải giữ quyền ghi vào Git.

### Manifest: Kustomize
- **Vì sao:** service gần giống nhau, chỉ khác vài giá trị theo môi trường. Đọc YAML thật, không phải đọc template.
- **Helm hơn ở đâu:** đóng gói để phân phối, có điều kiện và vòng lặp. Khi có hàng chục team, một Helm chart chung do đội platform giữ thường gọn hơn (nhận định). POC vẫn dùng Helm chart để cài operator.

### PostgreSQL: CloudNativePG
- **Vì sao:** chạy được trên kind, ứng dụng chỉ thấy PostgreSQL chuẩn nên đổi sang RDS không phải sửa code. Operator lo tạo role, chuyển primary, backup.
- **Khi nào chọn khác:** trên AWS thì chọn **RDS/Aurora**.
- **Ai dùng:** CloudNativePG: [IBM, Tesla, tập đoàn tài chính PZU](https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/main/ADOPTERS.md). Aurora: [SBI Sumishin Net Bank, Nubank](https://aws.amazon.com/rds/aurora/customers/).

### Kafka: Strimzi
- **Vì sao:** code đã dùng Kafka; Strimzi khai báo broker và topic bằng YAML nên hợp GitOps.
- **Khi nào chọn khác:** trên AWS thì **MSK**. **SQS/SNS** (JD có ghi) hợp hơn khi chỉ cần hàng đợi: rẻ, gần như không phải vận hành. Kafka hơn ở chỗ đọc lại được sự kiện cũ và nhiều consumer độc lập cùng đọc một luồng.
- **Ai dùng:** [Reddit (500 broker), Moniepoint, Banco Mercantil](https://raw.githubusercontent.com/strimzi/strimzi-kafka-operator/main/ADOPTERS.md).

### Secret: Vault + External Secrets
- **Vì sao:** Git chỉ chứa tên secret. Đổi Vault sang Secrets Manager chỉ sửa `SecretStore`, ứng dụng không biết.
- **Khi nào chọn khác:** **Sealed Secrets** hoặc **SOPS** đơn giản hơn vì để secret đã mã hóa ngay trong Git, nhưng xoay vòng và audit khó hơn. Chỉ dùng AWS thì Secrets Manager là đủ, không cần vận hành Vault.
- **Ai dùng External Secrets:** [Cisco, SAP, Grafana Labs](https://raw.githubusercontent.com/external-secrets/external-secrets/main/ADOPTERS.md).
- **Lưu ý:** Vault trong lab chạy chế độ dev, mất dữ liệu khi khởi động lại. Production cần chế độ HA và auto-unseal bằng KMS.

### Cửa vào: Envoy Gateway
- **Vì sao:** Gateway API là chuẩn thay Ingress. Ingress NGINX [đã ngừng bảo trì từ tháng 3/2026](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/), dự án mới không nên chọn.
- **Khi nào chọn khác:** trên AWS có thể dùng thẳng ALB. **Istio** khi cần mTLS giữa mọi service, đổi lại phức tạp hơn nhiều.
- **Ai dùng:** [Docker Hub, SAP, OpenAI](https://gateway.envoyproxy.io/).

### Policy: Kyverno
- **Vì sao:** kiểm chữ ký cosign có sẵn, viết policy bằng YAML và CEL.
- **Khi nào chọn khác:** **Gatekeeper** khi công ty đã dùng OPA/Rego ở nhiều nơi. **ValidatingAdmissionPolicy** có sẵn trong Kubernetes, đủ cho luật đơn giản nhưng không kiểm được chữ ký image.
- **Ai dùng:** [Techcombank, Saxo Bank, Coinbase, Bloomberg](https://raw.githubusercontent.com/kyverno/kyverno/main/ADOPTERS.md).

### Định danh: Keycloak
- **Vì sao:** repo đã dùng; mã nguồn mở, theo chuẩn OIDC nên đổi nhà cung cấp chủ yếu là đổi cấu hình.
- **Khi nào chọn khác:** **Cognito**, **Auth0** hoặc **Okta** khi không muốn tự vận hành. Tự chạy Keycloak hợp khi dữ liệu khách hàng phải nằm trong hạ tầng của mình.

## 4. Nói trong phỏng vấn

- **"Why Argo CD instead of deploying from CI?"** — *CI never holds cluster credentials. The cluster pulls the desired state from Git, reverts manual changes, and rollback is a `git revert`.*
- **"Would you run Postgres on Kubernetes in production?"** — *On AWS, I would default to RDS or Aurora, because backup, patching and failover are handled for us. I would use an operator for on-prem or multi-cloud, and only with a team that can own it.*
- **"Your JD says ECS. Why did you use Kubernetes?"** — *My goal was portability across clouds. For an AWS-only team, ECS is a good choice with less to operate. Building once, signing, and promoting the same digest work the same way on both.*

## 5. Chưa kiểm được

- Số liệu so sánh thị phần của công cụ CI, Helm và Kustomize: không đọc được báo cáo CNCF mới nhất.
- Khách hàng ngân hàng dùng MSK và Vault: trang nguồn không truy cập được.
- Money Forward dùng Argo CD ở phần nào: chỉ biết họ có tên trong danh sách. Nên hỏi khi phỏng vấn, nhất là khi JD ghi ECS.
