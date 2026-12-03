# ScreenTranslator

Ứng dụng dịch màn hình và âm thanh livestream thời gian thực độc lập trên iOS (ReplayKit + Apple Vision OCR + Apple Speech + Picture-in-Picture), gọi trực tiếp Google Dịch miễn phí mà không cần server trung gian hay AI local.

## Hướng dẫn build và sử dụng (3 bước)

1. **Build file `.ipa` tự động trên GitHub Actions**
   - Push mã nguồn lên nhánh `main` của repository GitHub (hoặc vào tab **Actions → Build Unsigned IPA → Run workflow**).
   - Chờ workflow hoàn tất và tải xuống artifact **`ScreenTranslator-IPA`** chứa file `ScreenTranslator.ipa` (đã nhúng sẵn entitlements App Group và quyền `Speech.framework`).

2. **Cài đặt lên iPhone bằng SideStore**
   - Tải `ScreenTranslator.ipa` về iPhone và mở bằng **SideStore** để cài đặt *(lưu ý: không chọn "Remove App Extensions" để giữ `BroadcastExtension`)*.
   - SideStore sẽ tự động ký lại Bundle ID và App Group (`ALTAppGroups`), ứng dụng tự nhận diện App Group mới mà không cần cấu hình thêm.

3. **Chọn chế độ dịch và bật dịch thời gian thực**
   - **Chế độ Quét chữ (OCR):** Chọn ngôn ngữ đích, chế độ xoay màn hình (`Tự động`, `Đứng`, `Nằm ngang Trái/Phải`), rồi kéo từng cạnh khung chọn vùng dịch cho game/truyện.
   - **Chế độ Nghe Livestream (Audio):** Chuyển tab sang **Nghe Livestream (Audio)**, chọn ngôn ngữ giọng nói nguồn (`ja-JP`, `en-US`, `zh-CN`, `ko-KR`), bấm **Cấp quyền Nhận diện giọng nói** ngay trong app trước khi quay.
   - Nhấn **Bật cửa sổ nổi PiP**, sau đó nhấn **Bắt đầu / Dừng quay màn hình (ReplayKit)** rồi chuyển sang game, truyện tranh hoặc livestream/video không phụ đề để xem bản dịch trực tiếp trên cửa sổ nổi PiP.
