# ScreenTranslator

Ứng dụng dịch màn hình thời gian thực độc lập trên iOS (ReplayKit + Apple Vision OCR + Picture-in-Picture), gọi trực tiếp Google Dịch miễn phí mà không cần server trung gian hay AI local.

## Hướng dẫn build và sử dụng (3 bước)

1. **Build file `.ipa` tự động trên GitHub Actions**
   - Push mã nguồn lên nhánh `main` của repository GitHub (hoặc vào tab **Actions → Build Unsigned IPA → Run workflow**).
   - Chờ workflow hoàn tất và tải xuống artifact **`ScreenTranslator-IPA`** chứa file `ScreenTranslator.ipa`.

2. **Cài đặt lên iPhone bằng SideStore**
   - Tải `ScreenTranslator.ipa` về iPhone và mở bằng **SideStore** để cài đặt.
   - SideStore sẽ tự động ký lại Bundle ID và App Group (`ALTAppGroups`), ứng dụng tự nhận diện App Group mới mà không cần cấu hình thêm.

3. **Bật dịch màn hình thời gian thực**
   - Mở **ScreenTranslator**, chọn ngôn ngữ đích và chỉnh vùng quét OCR (mặc định quét phần phụ đề phía dưới màn hình).
   - Nhấn **Bật cửa sổ nổi PiP**, sau đó nhấn **Bắt đầu / Dừng quay màn hình (ReplayKit)** và chọn **ScreenTranslator Broadcast**.
   - Chuyển sang game, truyện tranh hoặc ứng dụng bất kỳ: văn bản trong vùng quét sẽ được nhận diện offline bằng Apple Vision và dịch trực tiếp qua Google Dịch lên cửa sổ PiP.
