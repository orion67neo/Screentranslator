# ScreenTranslator

Ứng dụng dịch màn hình thời gian thực độc lập trên iOS (ReplayKit + Apple Vision OCR + Picture-in-Picture), gọi trực tiếp Google Dịch miễn phí mà không cần server trung gian hay AI local.

## Hướng dẫn build và sử dụng (3 bước)

1. **Build file `.ipa` tự động trên GitHub Actions**
   - Push mã nguồn lên nhánh `main` của repository GitHub (hoặc vào tab **Actions → Build Unsigned IPA → Run workflow**).
   - Chờ workflow hoàn tất và tải xuống artifact **`ScreenTranslator-IPA`** chứa file `ScreenTranslator.ipa` (đã nhúng sẵn entitlements App Group).

2. **Cài đặt lên iPhone bằng SideStore**
   - Tải `ScreenTranslator.ipa` về iPhone và mở bằng **SideStore** để cài đặt *(lưu ý: không chọn "Remove App Extensions" để giữ `BroadcastExtension`)*.
   - SideStore sẽ tự động ký lại Bundle ID và App Group (`ALTAppGroups`), ứng dụng tự nhận diện App Group mới mà không cần cấu hình thêm.

3. **Chọn vùng dịch (bôi vùng) và bật dịch thời gian thực**
   - Mở **ScreenTranslator**, chọn ngôn ngữ đích và **Chế độ xoay màn hình** (`Tự động`, `Đứng`, `Nằm ngang Trái/Phải`).
   - Chạm và kéo trực tiếp lên khung chọn vùng để **bôi vùng cần dịch** cho cả màn hình đứng lẫn màn hình ngang (có thể chọn ảnh chụp màn hình game/truyện mẫu làm nền để căn chuẩn).
   - Nhấn **Bật cửa sổ nổi PiP**, sau đó nhấn **Bắt đầu / Dừng quay màn hình (ReplayKit)** rồi chuyển sang game hoặc truyện để dịch trực tiếp qua Google Dịch mà không cần PC.
