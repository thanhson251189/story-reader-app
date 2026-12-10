# libonnxruntime4j_jni.so gọi FindClass/GetMethodID trực tiếp theo tên lớp và chữ ký gốc
# của ai.onnxruntime.* (TensorInfo, OrtException, NodeInfo, OnnxTensor...). AAR của
# onnxruntime-android chỉ giữ TelemetryInitializer nên nếu để R8 rút gọn/đổi tên sẽ gây
# crash native (JNI fatal error / SIGABRT) ngay lần suy luận đầu tiên trên bản release.
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

# Native channels và engine của app
-keep class dev.storyreader.story_reader.** { *; }

# Giữ class của các plugin dùng reflection / background service / WebView
-keep class com.pichillilorenzo.flutter_inappwebview_android.** { *; }
-dontwarn com.pichillilorenzo.flutter_inappwebview_android.**
-keep class com.ryanheise.audioservice.** { *; }
-keep class androidx.work.** { *; }
-dontwarn androidx.work.**
