# GitHub Push - DNT (v1.0.0)

Ứng dụng Android thay thế **GitHub Desktop** ngay trên điện thoại, chuyên dụng cho quy trình đẩy mã nguồn, gói ZIP dự án lên GitHub, theo dõi GitHub Actions & Release tự động, và trích xuất mã lỗi sẵn sàng dán cho AI sửa chữa.

## Tính năng chính
1. **Đẩy gói ZIP dự án trong 1 Commit nguyên tử (như GitHub Desktop)**:
   - Chọn file `.zip` trên điện thoại -> tự động giải nén, bỏ thư mục gốc trùng lặp, lọc file rác (`__pycache__`, `.DS_Store`, `build/`, ...).
   - So sánh SHA-1 với nhánh hiện tại trên GitHub để chỉ đẩy những file **Thêm mới (+)** và **Cập nhật (~)**, tùy chọn xóa file cũ không có trong ZIP.
   - Đẩy toàn bộ bằng 1 commit duy nhất (Git Tree API) để GitHub Actions chỉ chạy 1 lần.
2. **Đẩy 1 hoặc nhiều file lẻ / Quản lý Repo**:
   - Duyệt cây thư mục trên GitHub, chọn thư mục đích, đẩy file mới hoặc cập nhật file cũ, sửa trực tiếp file text hoặc xóa file.
   - Hỗ trợ tạo kho lưu trữ (Repository) mới ngay trên điện thoại.
3. **Theo dõi Build & Thông báo Release tự động**:
   - Tự động giám sát GitHub Actions sau khi push (kèm Foreground Service nền chống hệ thống tắt ứng dụng khi ẩn xuống).
   - Thông báo ngay khi **Release thành công** (kèm nút tải & cài trực tiếp file `.apk` nếu có) hoặc **Build thất bại**.
4. **Copy mã lỗi chuẩn cho AI sửa chữa**:
   - Tự động tải log của job/step bị lỗi, loại bỏ mã màu ANSI và log thừa, trích xuất chính xác dòng lỗi compiler (Flutter/Dart, Kotlin, Gradle, Python, YAML).
   - 1 chạm **Copy mã lỗi cho AI sửa** để dán thẳng vào khung chat AI nghiên cứu khắc phục.
5. **Tự động cập nhật APK trong ứng dụng**:
   - Ký sẵn bằng keystore cố định 25 năm, tự động tải nền bản phát hành mới từ GitHub Releases để cài đè không cần gỡ app cũ.

## Hướng dẫn tạo file APK bằng GitHub Actions
1. Tạo 1 repo trên GitHub (ví dụ: `ngoctusl/GitHub-Push-DNT`).
2. Giải nén và đẩy toàn bộ nội dung thư mục `GitHub-Push-DNT` lên nhánh `main`.
3. Vào tab **Actions** trên GitHub để xem tiến trình build; khi hoàn tất, vào mục **Releases** để tải file `GitHub-Push-DNT-v1.0.0.apk` cài lên điện thoại.
4. Mở ứng dụng, nhập **GitHub Personal Access Token (PAT)** (cấp quyền `repo` và `workflow`) để bắt đầu sử dụng.
