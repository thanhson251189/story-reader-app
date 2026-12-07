import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'models.dart';

/// Chuyển lỗi kỹ thuật thành câu tiếng Việt người thường, kèm gợi ý việc
/// cần làm. [interactive] = true ở những màn có sẵn nút "Thử lại" / "Mở WebView"
/// (như Màn đọc); ở thông báo nền/SnackBar ngắn thì để false để không chỉ dẫn
/// người dùng bấm nút không tồn tại trên màn hình.
String friendlyError(Object e, {bool interactive = false}) {
  if (e is IncompleteTocException) {
    return e.toString();
  }
  if (e is EmptyExtractException) {
    return interactive
        ? 'Không đọc được nội dung trang (nguồn có thể đổi giao diện hoặc cần '
              'đăng nhập). Bấm "Mở WebView" để kiểm tra trực tiếp trên trang.'
        : 'Không đọc được nội dung từ nguồn này (có thể nguồn đổi giao diện '
              'hoặc cần đăng nhập).';
  }
  if (e is ChallengeException) {
    return interactive
        ? 'Trang web đang chặn truy cập tự động. Bấm "Mở WebView", xác minh '
              'trên trang nếu có rồi bấm "Lấy nội dung".'
        : 'Trang web đang chặn truy cập tự động. Hãy mở trực tiếp truyện để '
              'xác minh qua WebView.';
  }
  if (e is TimeoutException) {
    return interactive
        ? 'Mạng chậm hoặc mất kết nối. Kiểm tra wifi/4G rồi bấm "Thử lại".'
        : 'Mạng chậm hoặc mất kết nối. Hãy kiểm tra wifi/4G rồi thử lại.';
  }
  if (e is SocketException) {
    return interactive
        ? 'Mất kết nối mạng. Kiểm tra wifi/4G rồi bấm "Thử lại".'
        : 'Mất kết nối mạng. Hãy kiểm tra wifi/4G.';
  }
  if (e is FileSystemException) {
    return 'Không đọc hoặc ghi được file trên máy. Kiểm tra lại file hoặc dung lượng trống.';
  }
  if (e is PlatformException) {
    final msg = (e.message ?? '').trim();
    return msg.isNotEmpty ? msg : 'Thiết bị từ chối thao tác này. Hãy thử lại.';
  }
  if (e is FormatException) {
    final msg = e.message.trim();
    // FormatException từ jsonDecode / XmlParser có message tiếng Anh kỹ thuật.
    if (msg.isEmpty ||
        msg.startsWith('Unexpected ') ||
        msg.startsWith('Invalid ') ||
        msg.contains('character') ||
        msg.contains('at line ') ||
        msg.contains('offset')) {
      return 'Định dạng dữ liệu hoặc file không hợp lệ.';
    }
    return msg;
  }
  var raw = e.toString();
  for (final prefix in const ['Exception: ', 'FormatException: ']) {
    if (raw.startsWith(prefix)) raw = raw.substring(prefix.length);
  }
  final http = RegExp(r'^HTTP (\d{3})$').firstMatch(raw);
  if (http != null) {
    final code = http.group(1)!;
    return switch (code) {
      '403' =>
        interactive
            ? 'Trang web từ chối truy cập (thường do chặn bot). Bấm "Thử lại", '
                  'không được thì bấm "Mở WebView".'
            : 'Trang web từ chối truy cập (thường do chặn truy cập tự động).',
      '404' => 'Không tìm thấy trang. Link có thể sai hoặc chương đã bị xoá.',
      '429' => 'Trang web tạm chặn vì tải quá nhanh. Chờ vài phút rồi thử lại.',
      _ =>
        code.startsWith('5')
            ? 'Trang web đang gặp sự cố máy chủ. Chờ một lát rồi thử lại.'
            : 'Trang web trả mã lỗi $code. Chờ một lát rồi thử lại.',
    };
  }
  if (raw.startsWith('Lỗi mạng:')) {
    return interactive
        ? 'Không mở được trang web. Kiểm tra wifi/4G rồi bấm "Thử lại".'
        : 'Không mở được trang web. Hãy kiểm tra kết nối wifi/4G.';
  }
  if (raw.contains('Chưa có adapter')) {
    return 'App chưa cài nguồn cho trang này. Mở "Nguồn truyện" để thêm hoặc cập nhật nguồn.';
  }
  return raw;
}
