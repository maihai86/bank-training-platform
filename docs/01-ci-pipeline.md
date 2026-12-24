# 01 — Pipeline CI

> Quay lại: [README](../README.md)

## Ý chính

**Thứ được test phải chính là thứ được ship.** Runner build và test một lần, Dockerfile chỉ `COPY` kết quả. Image được định danh bằng digest; digest không đổi được, tag thì đổi được.

## Vì sao thiết kế như vậy

| Câu hỏi | Trả lời |
|---|---|
| Vì sao không build trong Dockerfile? | jOOQ sinh code bằng Testcontainers nên cần Docker lúc build. Build hai lần cũng có thể ra hai kết quả khác nhau |
| Vì sao gọi workflow ở `@master`, còn action bên thứ ba thì ghim SHA? | Xem [mục dưới](#master-hay-sha) |
| Vì sao quét trước khi push? | Image lỗi không bao giờ có mặt trên registry |
| Vì sao chỉ chặn lỗ hổng đã có bản vá? | Dev luôn có việc cụ thể để làm. Lỗ hổng chưa có bản vá vẫn hiện ở tab Security |
| Vì sao ký không cần key? | GitHub cấp token OIDC cho job, Fulcio đổi nó lấy chứng chỉ sống khoảng 10 phút. Không có private key để lộ |
| Kiểm chữ ký thì kiểm cái gì? | Image do `image.yml` của repo này ký, được gọi từ **đúng repo ứng dụng** trên nhánh `master`. Repo này public nên ai cũng gọi được `image.yml`; chỉ kiểm tên workflow là chưa đủ |

## `@master` hay SHA

Repo ứng dụng trao cho pipeline quyền push image và ký, nên cách ghi phiên bản là một quyết định bảo mật.

| | `@master` (đang dùng) | `@<commit SHA>` |
|---|---|---|
| Sửa pipeline | Push một repo, mọi repo dùng ngay | Phải nâng SHA ở từng repo |
| Pipeline có lỗi | Hỏng mọi repo cùng lúc | Chỉ hỏng repo đã nâng |
| Ai điều khiển được build | Ai push được vào repo này | Repo ứng dụng tự duyệt trước khi nâng |
| Hợp với | Một người hoặc một team sở hữu tất cả | Nhiều team dùng chung pipeline |

Ở đây một người sở hữu cả 5 repo, nên SHA chỉ thêm việc mà không thêm an toàn. Khi có nhiều team: chuyển sang SHA hoặc bật branch protection cho repo này.

Action của bên thứ ba (`actions/checkout`, `cosign-installer`...) **luôn ghim SHA**: đó là code của người khác, và tag có thể bị đổi sang commit độc.

## Chỉ đóng image service có thay đổi

`backend-core-banking` ra 6 image. Pipeline luôn chạy toàn bộ test, nhưng chỉ đóng image cho service có file đổi. File dùng chung (`platform/`, `pom.xml`, `Dockerfile`, `.github/`) đổi thì đóng cả 6. Không chắc thì build thừa, không bỏ sót.

**Mốc so sánh là lần chạy xanh gần nhất**, không phải lần push trước. Nếu push 1 sửa `account` mà run fail, rồi push 2 chỉ sửa `ledger`, thì push 2 vẫn đóng cả hai. So với lần push trước thì `account` bị bỏ quên trong khi CI vẫn xanh.

**Bẫy `concurrency`:** GitHub chỉ giữ một run đang chờ trong mỗi group. Nếu mọi push vào `master` chung group, run sửa `account` có thể bị run sửa `ledger` thay thế, và `account` không bao giờ được đóng image. Vì vậy trên `master` mỗi run có group riêng.

## Khi CI đỏ mà không ai đổi code

Có CVE mới. Nếu nằm ở package OS: bấm **Run workflow** để build lại. Nếu nằm ở thư viện: nâng version.

## Nợ kỹ thuật

`identity-mfe` dùng Angular 19, không còn bản vá cho các lỗ hổng High. `ci.yml` của nó đặt `audit-blocking: false`. Không mở app này ra internet trước khi nâng Angular.
