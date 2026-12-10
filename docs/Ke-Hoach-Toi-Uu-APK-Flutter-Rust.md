# Kế Hoạch Tối Ưu Toàn Diện Story Reader (APK Size + Flutter Perf + Rust Core)

> **Tài liệu bàn giao thực thi trực tiếp cho agent triển khai (Gemini Hydrogen).**
> Mỗi giai đoạn độc lập, có đầu vào/file mục tiêu, bước làm cụ thể, tiêu chí nghiệm thu (DoD) và ràng buộc giữ pass 100% bộ test hiện có (47 file test trong `test/`).

---

## Quyết định kiến trúc đã chốt

- **Bản phát hành Android:** Giữ **1 bản `full` duy nhất** (vẫn giữ Local MT / `onnxruntime-android`), tối ưu bằng `--split-per-abi` + R8/ProGuard + nén `.so` (`useLegacyPackaging = true`). Không tách thêm flavor `lite` để tránh phân mảnh UI/bảo trì khi bản `full` đã giảm về mức ~30–35 MB.
- **Kiến trúc Rust:** Áp dụng **Hybrid** — giữ nguyên Flutter cho UI và các Android native service (`flutter_inappwebview`, `flutter_tts`, `audio_service`, `just_audio`, `workmanager`, `sqflite`), chuyển lõi xử lý nặng CPU (`translate/`: từ điển, `VietPhraseEngine`, `LuatNhan`, `BpeTokenizer`) sang Rust qua `flutter_rust_bridge`.

---

## Tổng quan & Mục tiêu định lượng

| Hạng mục | Hiện trạng (`1.0.86`) | Mục tiêu sau tối ưu |
|---|---|---|
| Dung lượng APK (`arm64-v8a`, bản full) | **168 MB** (fat APK 3 ABI, `.so` không nén) | **≤ 35–38 MB** (split ABI + nén `.so` + R8/obfuscate) |
| Render chương dài trong `ReaderScreen` | `SingleChildScrollView + Column` (dựng hết 100% đoạn văn cùng lúc) + `setState` toàn màn hình khi TTS chạy / đổi chrome | Lazy render (`CustomScrollView` + `SliverList.builder`) + khoanh vùng rebuild bằng `ValueNotifier` / `RepaintBoundary` |
| Tác vụ nặng trên Main Thread | `VietPhraseEngine`, `BpeTokenizer`, parse HTML chạy đồng bộ trên UI Isolate | Giai đoạn 2: đẩy sang Dart `Isolate`; Giai đoạn 3: chuyển hẳn lõi `translate/` sang **Rust (`flutter_rust_bridge`)** |

**Môi trường máy hiện tại đã xác nhận:**
- Flutter SDK: `D:\dev\flutter\bin\flutter.bat`
- Rust toolchain: `rustc`, `cargo`, `rustup` đã cài sẵn tại `C:\Users\DELL\.cargo\bin\`
- Chưa cài: `flutter_rust_bridge_codegen`, `cargo-ndk` và các Rust Android targets (`aarch64-linux-android`, `armv7-linux-androideabi`, `x86_64-linux-android`) — cần cài ở đầu Giai đoạn 3.

---

## Giai đoạn 1: Tối ưu dung lượng APK (Nhanh, lợi nhuận cao nhất)

### Phân tích gốc rễ
Trong `story-reader-1.0.86.apk` (167.97 MB):
- `lib/x86_64/libonnxruntime.so`: **38.94 MB** (không nén)
- `lib/arm64-v8a/libonnxruntime.so`: **32.62 MB** (không nén)
- `lib/armeabi-v7a/libonnxruntime.so`: **23.06 MB** (không nén)
- `lib/*/libflutter.so` + `lib/*/libapp.so`: **~62 MB** cho 3 ABI (riêng `arm64-v8a` chỉ **20.72 MB**)

### Các việc cần làm
1. **Cập nhật `android/app/build.gradle.kts`:**
   - Bật `isMinifyEnabled = true` và `isShrinkResources = true` trong `buildTypes.release`.
   - Rà soát và bổ sung rule trong `android/app/proguard-rules.pro` để keep các class dùng reflection/JNI: `ai.onnxruntime.**`, `dev.storyreader.story_reader.OnnxMtEngine`, `com.pichillilorenzo.flutter_inappwebview_android.**`, `androidx.work.**`, `com.ryanheise.audioservice.**`.
   - Bật nén thư viện native trong `android { packaging { jniLibs { useLegacyPackaging = true } } }` để APK nén `libonnxruntime.so`, `libflutter.so`, `libapp.so` (giảm ~40–50% kích thước file `.apk` tải về).
2. **Tạo script build chuẩn `tool/build_release.ps1`:**
   - Chạy:
     ```powershell
     flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/debug-info
     ```
   - In bảng kích thước các file APK tạo ra (`arm64-v8a`, `armeabi-v7a`, `x86_64`) sau build để đối chiếu.
3. **Không tự ý xóa** các file `story-reader-1.0.*.apk` cũ ở thư mục root (chỉ báo nhắc người dùng nếu cần dọn).

### Tiêu chí nghiệm thu (DoD — Giai đoạn 1)
- [ ] `flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/debug-info` thành công không lỗi R8/ProGuard.
- [ ] File `app-arm64-v8a-release.apk` giảm từ **168 MB** xuống **≤ 38 MB**.
- [ ] `flutter analyze` và `flutter test` pass 100%.
- [ ] Kiểm tra cấu trúc bên trong `app-arm64-v8a-release.apk`: chỉ chứa `lib/arm64-v8a/`, các file `.so` đã được nén (`CompressedLength < Length`).

---

## Giai đoạn 2: Khử lag & tối ưu hiệu năng Flutter (UI + Background Isolate)

### Phân tích gốc rễ
- `lib/reader/reader_screen.dart` dài **3.410 dòng (~140 KB)**, có hơn **30 lệnh `setState()`** trực tiếp trên `_ReaderScreenState`.
- Dòng 2713–2775: Toàn bộ nội dung chương nằm trong `SingleChildScrollView` -> `SelectionArea` -> `Column(children: [..._paragraphWidgets(...)])`. Chương 300–500 đoạn văn bị layout & paint toàn bộ ngay khi mở, và mỗi lần TTS chuyển câu / hiện-ẩn chrome / flash đoạn văn đều gọi `setState()` dựng lại cả `Column`.
- `VietPhraseEngine` (`lib/translate/vietphrase_engine.dart`) và `BpeTokenizer` (`lib/translate/bpe_tokenizer.dart`) đang chạy đồng bộ trên Main Isolate.

### Các việc cần làm

#### 2.1. Khoanh vùng Rebuild trong `ReaderScreen`
1. **Tách trạng thái thay đổi tần suất cao ra `ValueNotifier`:**
   - Trạng thái TTS highlight (`activePara`, `chunkText`), `_chromeVisible`, `_flashPara` -> chuyển từ biến state + `setState()` sang `ValueNotifier` (nhớ `dispose()` đầy đủ).
   - Bọc thanh top/bottom chrome bằng `ValueListenableBuilder` + `RepaintBoundary` riêng biệt để ẩn/hiện thanh công cụ **không rebuild nội dung truyện**.
2. **Tách widget từng đoạn văn (`_ParagraphTile`):**
   - Mỗi đoạn văn chỉ lắng nghe đúng trạng thái liên quan đến index của chính nó (chỉ rebuild tối đa 2 đoạn khi TTS chuyển từ đoạn `i` sang `i+1`).
   - Bọc danh sách đoạn văn trong `RepaintBoundary`.
3. **Chuyển `SingleChildScrollView + Column` sang Lazy Sliver (`CustomScrollView` + `SliverList.builder`):**
   - Giữ nguyên `SelectionArea` bọc ngoài `CustomScrollView` và xác minh không phá vỡ menu bôi đen chữ (`test/reader_selection_test.dart`).
   - Đảm bảo cơ chế cuộn theo TTS (`test/reader_tts_follow_test.dart`) và nhảy tới kết quả tìm kiếm trong chương (`test/reader_search_test.dart`) hoạt động chính xác với lazy list.
4. **Tách module cho `lib/reader/reader_screen.dart`** (giữ nguyên hành vi nghiệp vụ):
   - Tách riêng `reader_chrome.dart`, `reader_settings_sheet.dart`, `reader_paragraph_list.dart` để file chính gọn dưới ~1.200 dòng.

#### 2.2. Đẩy tác vụ CPU nặng ra khỏi UI Thread (Dart Isolate) + Tạo Backend Abstraction
1. **Tạo interface `TranslateCoreBackend`** (ví dụ `lib/translate/translate_backend.dart`):
   - Tách rõ hợp đồng cho dịch VietPhrase (`translateChapter`) và BPE (`loadSpm`, `encode`, `decode`) để Giai đoạn 3 chỉ việc cắm `RustTranslateBackend` vào mà không sửa UI hay `TranslationService`.
2. **Chạy nặng trên background `Isolate`** trong `DartTranslateBackend`:
   - Đẩy `VietPhraseEngine` (dịch chương dài) và `BpeTokenizer` (load `.spm`/`tokenizer.json`, encode/decode) sang worker Isolate / `Isolate.run`.
   - Đẩy parse HTML chương dài (> 50 KB) sang `Isolate.run` nếu phát hiện chạy trên Main Isolate.

### Tiêu chí nghiệm thu (DoD — Giai đoạn 2)
- [ ] `flutter test` pass 100% toàn bộ 47 file test (đặc biệt: `reader_selection_test.dart`, `reader_tts_follow_test.dart`, `reader_search_test.dart`, `reader_chrome_layout_test.dart`, `cjk_and_vietphrase_test.dart`, `local_mt_test.dart`).
- [ ] `flutter analyze` sạch 0 warning/error.
- [ ] Khi ẩn/hiện chrome hoặc TTS chuyển đoạn, các đoạn văn không liên quan không bị rebuild.
- [ ] Dịch chương dài không block Main Isolate.

---

## Giai đoạn 3: Chuyển lõi dịch & Tokenizer sang Rust (`flutter_rust_bridge`)

### Phạm vi chuyển sang Rust

| Module Dart hiện tại | Chuyển sang Rust crate (`rust/`) | Lợi ích chính |
|---|---|---|
| `compact_phrase_dict.dart` + `dict_manager.dart` | `dict.rs` (Prefix lookup / Trie + `flate2` giải nén `.gz` trực tiếp trong Rust) | Nạp từ điển nhanh gấp 5–10x, giảm 60–70% RAM heap Dart |
| `vietphrase_engine.dart` + `luat_nhan.dart` + `cjk_utils.dart` + `glossary.dart` | `vietphrase.rs`, `luat_nhan.rs`, `cjk.rs` | Longest-match, lọc hư từ, đảo ngữ `的`, Luật Nhân chạy native, không GC pause |
| `bpe_tokenizer.dart` | `bpe.rs` (parse `.spm` protobuf + `tokenizer.json` + BPE merge) | Giảm mạnh bộ nhớ & thời gian encode/decode cho Local MT |

### Các bước triển khai chi tiết

#### Bước 3.1: Thiết lập Toolchain & Skeleton `flutter_rust_bridge`
1. Cài đặt công cụ (chạy 1 lần):
   ```powershell
   rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
   cargo install flutter_rust_bridge_codegen
   cargo install cargo-ndk
   ```
2. Khởi tạo crate `rust/` (`crate-type = ["cdylib", "staticlib"]`), cấu hình `flutter_rust_bridge.yaml` và tích hợp `cargokit` (hoặc Gradle task gọi `cargo ndk`) để `flutter build apk` tự compile `libstory_core.so` theo từng ABI.
3. Cấu hình tối ưu kích thước binary trong `rust/Cargo.toml`:
   ```toml
   [profile.release]
   opt-level = "z"
   lto = true
   codegen-units = 1
   panic = "abort"
   strip = true
   ```
   -> Mục tiêu `libstory_core.so` dưới **2 MB** cho mỗi ABI.

#### Bước 3.2: Thiết kế API ranh giới (FFI Contract)
Tạo `rust/src/api/translate.rs` — thiết kế API theo **batch/cả chương**, tuyệt đối không gọi FFI lặt vặt từng từ:
- `init_dicts(phien_am_gz: Vec<u8>, xianxia_core: Vec<u8>, pronouns_gz: Vec<u8>, luat_nhan_gz: Vec<u8>, custom_vp_path: Option<String>) -> Result<DictStats>`
- `translate_chapter(paragraphs: Vec<String>, options: TranslateOptions, glossary: Vec<GlossaryEntry>) -> Vec<String>`
- `bpe_load_spm(handle_id: String, bytes: Vec<u8>) -> Result<BpeMeta>`
- `bpe_load_hf_json(handle_id: String, json_str: String) -> Result<BpeMeta>`
- `bpe_encode(handle_id: String, text: String) -> Result<Vec<i32>>`
- `bpe_decode(handle_id: String, ids: Vec<i32>) -> Result<String>`

#### Bước 3.3: Port logic & Đối chiếu 1-1 bằng Golden Tests
1. Trích xuất test cases từ `test/cjk_and_vietphrase_test.dart`, `test/quick_translator_test.dart` và `test/local_mt_test.dart` thành bộ **golden test JSON** dùng chung giữa Dart và Rust.
2. Port lần lượt: `cjk.rs` -> `dict.rs` -> `luat_nhan.rs` -> `vietphrase.rs` -> `bpe.rs`.
3. Chạy `cargo test` đảm bảo output Rust khớp **100%** với bản Dart cũ trên toàn bộ golden test.

#### Bước 3.4: Tích hợp vào Flutter & Fallback an toàn
1. Implement `RustTranslateBackend` kế thừa `TranslateCoreBackend` (đã tạo ở Giai đoạn 2).
2. Giữ `DartTranslateBackend` làm fallback tự động khi môi trường test không load được dynamic library (hoặc khi bật cờ so sánh).
3. Viết benchmark ngắn (Dart vs Rust) đo thời gian nạp từ điển & dịch 10 chương dài.

### Tiêu chí nghiệm thu (DoD — Giai đoạn 3)
- [ ] `cargo test` pass 100%, `cargo clippy -- -D warnings` sạch, `cargo fmt --check` pass.
- [ ] `flutter test` pass 100% toàn bộ test suite.
- [ ] `flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/debug-info` đóng gói `libstory_core.so` (< 2.5 MB cho `arm64-v8a`) thành công.
- [ ] Benchmark xác nhận Rust nhanh hơn Dart tối thiểu **3–5x** ở bước nạp từ điển và dịch chương dài.

---

## Quy tắc thực thi cho Gemini Hydrogen

1. Thực hiện **tuần tự Giai đoạn 1 -> Giai đoạn 2 -> Giai đoạn 3**, không nhảy cóc và không gộp 2 giai đoạn vào cùng một commit.
2. Sau mỗi giai đoạn, bắt buộc chạy đủ lệnh kiểm chứng (`flutter analyze`, `flutter test`, và `cargo test` / `cargo clippy` ở Giai đoạn 3) rồi báo cáo kết quả định lượng (kích thước APK trước/sau, số test pass, kết quả benchmark) trước khi sang giai đoạn tiếp theo.
3. Không phá vỡ các test hiện có trong `test/`; nếu cần chỉnh test do đổi cấu trúc widget (ví dụ `SliverList`), phải chứng minh hành vi người dùng giữ nguyên 100%.
