import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum LocalMtModelId { moxhi30, moxhi30Fp32, hachimi60qt, hachimi60qtFp16 }

class LocalMtFileSpec {
  final String remoteUrl;
  final String localName;
  final int minBytes;

  const LocalMtFileSpec({
    required this.remoteUrl,
    required this.localName,
    required this.minBytes,
  });
}

/// Thông tin một gói mô hình AI Dịch Offline (ONNX MarianMT).
class LocalMtPack {
  final LocalMtModelId modelId;
  final String id;
  final String title;
  final String shortName;
  final String description;
  final String attribution;
  final String sizeLabel;
  final String layout; // 'merged' | 'split'
  final String encoderFile;
  final String decoderFile;
  final String? decoderPastFile;
  final int decoderLayers;
  final int numHeads;
  final int headDim;
  final int startTokenId;
  final int eosTokenId;
  final List<LocalMtFileSpec> files;

  const LocalMtPack({
    required this.modelId,
    required this.id,
    required this.title,
    required this.shortName,
    required this.description,
    required this.attribution,
    required this.sizeLabel,
    required this.layout,
    required this.encoderFile,
    required this.decoderFile,
    required this.decoderPastFile,
    required this.decoderLayers,
    required this.numHeads,
    required this.headDim,
    required this.startTokenId,
    required this.eosTokenId,
    required this.files,
  });

  static LocalMtModelId parseId(String? raw) => switch (raw) {
    'moxhi30_fp32' || 'moxhi30_fp16' => LocalMtModelId.moxhi30Fp32,
    'hachimi60qt' => LocalMtModelId.hachimi60qt,
    'hachimi60qt_fp16' => LocalMtModelId.hachimi60qtFp16,
    _ => LocalMtModelId.moxhi30,
  };

  static String idKey(LocalMtModelId id) => switch (id) {
    LocalMtModelId.moxhi30 => 'moxhi30',
    LocalMtModelId.moxhi30Fp32 => 'moxhi30_fp32',
    LocalMtModelId.hachimi60qt => 'hachimi60qt',
    LocalMtModelId.hachimi60qtFp16 => 'hachimi60qt_fp16',
  };

  static LocalMtPack byId(LocalMtModelId id) => switch (id) {
    LocalMtModelId.moxhi30 => moxhi30,
    LocalMtModelId.moxhi30Fp32 => moxhi30Fp32,
    LocalMtModelId.hachimi60qt => hachimi60qt,
    LocalMtModelId.hachimi60qtFp16 => hachimi60qtFp16,
  };

  static LocalMtPack byIdKey(String? key) => byId(parseId(key));

  static const moxhi30 = LocalMtPack(
    modelId: LocalMtModelId.moxhi30,
    id: 'moxhi30',
    title: 'MoxhiMT-30 (Nhẹ · Đa thể loại)',
    shortName: 'MoxhiMT-30',
    description: 'Nhẹ, tốc độ cao, hợp cả truyện hiện đại lẫn cổ trang',
    attribution: 'DanVP · CC-BY-NC-4.0',
    sizeLabel: '~59 MB',
    layout: 'merged',
    encoderFile: 'encoder_model_quantized.onnx',
    decoderFile: 'decoder_model_merged_quantized.onnx',
    decoderPastFile: null,
    decoderLayers: 2,
    numHeads: 8,
    headDim: 56,
    startTokenId: 0,
    eosTokenId: 2,
    files: [
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/config.json',
        localName: 'config.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/tokenizer.json',
        localName: 'tokenizer.json',
        minBytes: 500000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/onnx/encoder_model_quantized.onnx',
        localName: 'encoder_model_quantized.onnx',
        minBytes: 10000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/onnx/decoder_model_merged_quantized.onnx',
        localName: 'decoder_model_merged_quantized.onnx',
        minBytes: 10000000,
      ),
    ],
  );

  // Dùng bản FP32 gốc thay vì file fp16 (file fp16 của DanVP/MoxhiMT-30-onnx được export
  // riêng cho WebGPU và lỗi Cast float16/float trên ONNX Runtime Android CPU).
  static const moxhi30Fp32 = LocalMtPack(
    modelId: LocalMtModelId.moxhi30Fp32,
    id: 'moxhi30_fp32',
    title: 'MoxhiMT-30 Gốc (FP32 · Chuẩn như bản Web)',
    shortName: 'MoxhiMT-30 FP32',
    description: 'Trọng số gốc không nén FP32, tương thích 100% Android CPU, mượt và sát nghĩa nhất (cần RAM ≥ 4GB)',
    attribution: 'DanVP · CC-BY-NC-4.0',
    sizeLabel: '~224 MB',
    layout: 'merged',
    encoderFile: 'encoder_model.onnx',
    decoderFile: 'decoder_model_merged.onnx',
    decoderPastFile: null,
    decoderLayers: 2,
    numHeads: 8,
    headDim: 56,
    startTokenId: 0,
    eosTokenId: 2,
    files: [
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/config.json',
        localName: 'config.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/tokenizer.json',
        localName: 'tokenizer.json',
        minBytes: 500000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/onnx/encoder_model.onnx',
        localName: 'encoder_model.onnx',
        minBytes: 80000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DanVP/MoxhiMT-30-onnx/resolve/main/onnx/decoder_model_merged.onnx',
        localName: 'decoder_model_merged.onnx',
        minBytes: 80000000,
      ),
    ],
  );

  static const hachimi60qt = LocalMtPack(
    modelId: LocalMtModelId.hachimi60qt,
    id: 'hachimi60qt',
    title: 'HachimiMT-60-QT (Tiên hiệp / Kiếm hiệp)',
    shortName: 'HachimiMT-60-QT',
    description:
        '60M tham số, xưng hô ta/ngươi/hắn/nàng và thuật ngữ tu chân rất sát',
    attribution: 'ngocdang83 & DungxND · CC-BY-4.0',
    sizeLabel: '~124 MB',
    layout: 'split',
    encoderFile: 'encoder_model.onnx',
    decoderFile: 'decoder_model.onnx',
    decoderPastFile: 'decoder_with_past_model.onnx',
    decoderLayers: 2,
    numHeads: 8,
    headDim: 72,
    startTokenId: 0,
    eosTokenId: 2,
    files: [
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/config.json',
        localName: 'config.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/onnx_meta.json',
        localName: 'onnx_meta.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/trim_meta.json',
        localName: 'trim_meta.json',
        minBytes: 10000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/source.spm',
        localName: 'source.spm',
        minBytes: 200000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/target.spm',
        localName: 'target.spm',
        minBytes: 200000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/encoder_model.onnx',
        localName: 'encoder_model.onnx',
        minBytes: 20000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/decoder_model.onnx',
        localName: 'decoder_model.onnx',
        minBytes: 15000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/q8/decoder_with_past_model.onnx',
        localName: 'decoder_with_past_model.onnx',
        minBytes: 15000000,
      ),
    ],
  );

  static const hachimi60qtFp16 = LocalMtPack(
    modelId: LocalMtModelId.hachimi60qtFp16,
    id: 'hachimi60qt_fp16',
    title: 'HachimiMT-60-QT FP16 (Chuẩn xác nhất)',
    shortName: 'HachimiMT-60-QT FP16',
    description: 'Độ chính xác 100% không nén (FP16), xưng hô và ngữ pháp tự nhiên nhất (cần máy RAM ≥ 4GB)',
    attribution: 'ngocdang83 & DungxND · CC-BY-4.0',
    sizeLabel: '~204 MB',
    layout: 'split',
    encoderFile: 'encoder_model.onnx',
    decoderFile: 'decoder_model.onnx',
    decoderPastFile: 'decoder_with_past_model.onnx',
    decoderLayers: 2,
    numHeads: 8,
    headDim: 72,
    startTokenId: 0,
    eosTokenId: 2,
    files: [
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/config.json',
        localName: 'config.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/onnx_meta.json',
        localName: 'onnx_meta.json',
        minBytes: 200,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/trim_meta.json',
        localName: 'trim_meta.json',
        minBytes: 10000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/source.spm',
        localName: 'source.spm',
        minBytes: 200000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/target.spm',
        localName: 'target.spm',
        minBytes: 200000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/encoder_model.onnx',
        localName: 'encoder_model.onnx',
        minBytes: 50000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/decoder_model.onnx',
        localName: 'decoder_model.onnx',
        minBytes: 30000000,
      ),
      LocalMtFileSpec(
        remoteUrl: 'https://huggingface.co/DungxND/HachimiMT-60-QT-ONNX/resolve/main/fp16/decoder_with_past_model.onnx',
        localName: 'decoder_with_past_model.onnx',
        minBytes: 30000000,
      ),
    ],
  );

  static const all = [moxhi30, moxhi30Fp32, hachimi60qt, hachimi60qtFp16];
}

/// Quản lý tải, kiểm tra và xoá các gói mô hình AI Dịch Offline trên thiết bị.
class LocalMtManager {
  final String? baseDirOverride;
  final http.Client? client;

  LocalMtManager({this.baseDirOverride, this.client});

  Future<String> packDirPath(LocalMtPack pack) async {
    if (baseDirOverride != null) {
      return p.join(baseDirOverride!, 'local_mt', pack.id);
    }
    final dir = await getApplicationSupportDirectory();
    return p.join(dir.path, 'local_mt', pack.id);
  }

  Future<bool> isInstalled(LocalMtPack pack) async {
    try {
      final dir = await packDirPath(pack);
      for (final f in pack.files) {
        final file = File(p.join(dir, f.localName));
        if (!await file.exists()) return false;
        if (await file.length() < f.minBytes) return false;
      }
      return true;
    } catch (_) {
      // Môi trường test thuần Dart chưa khởi tạo path_provider binding.
      return false;
    }
  }

  Future<int> installedBytes(LocalMtPack pack) async {
    try {
      final dir = await packDirPath(pack);
      final d = Directory(dir);
      if (!await d.exists()) return 0;
      var total = 0;
      for (final f in pack.files) {
        final file = File(p.join(dir, f.localName));
        if (await file.exists()) {
          total += await file.length();
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  Future<LocalMtPack?> firstInstalledPack() async {
    for (final pack in LocalMtPack.all) {
      if (await isInstalled(pack)) return pack;
    }
    return null;
  }

  Future<void> downloadPack(
    LocalMtPack pack, {
    void Function(double? progress, String status)? onProgress,
  }) async {
    final dirPath = await packDirPath(pack);
    // Dọn thư mục moxhi30_fp16 cũ (nếu user đã tải ở v1.0.89) để không tốn ~114 MB rác.
    if (pack.modelId == LocalMtModelId.moxhi30Fp32) {
      final legacyDir = Directory(p.join(p.dirname(dirPath), 'moxhi30_fp16'));
      if (await legacyDir.exists()) {
        await legacyDir.delete(recursive: true).catchError((_) => legacyDir);
      }
    }
    final dir = Directory(dirPath);
    await dir.create(recursive: true);

    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
    try {
      final totalFiles = pack.files.length;
      for (var i = 0; i < totalFiles; i++) {
        final spec = pack.files[i];
        final dest = File(p.join(dirPath, spec.localName));
        if (await dest.exists() && await dest.length() >= spec.minBytes) {
          onProgress?.call(
            (i + 1) / totalFiles,
            'Đã có ${spec.localName} (${i + 1}/$totalFiles)',
          );
          continue;
        }
        final tmp = File('${dest.path}.tmp');
        try {
          onProgress?.call(
            i / totalFiles,
            'Đang kết nối ${spec.localName} (${i + 1}/$totalFiles)...',
          );
          final req = http.Request('GET', Uri.parse(spec.remoteUrl));
          req.headers['User-Agent'] = 'StoryReader-Android';
          final res = await httpClient
              .send(req)
              .timeout(const Duration(seconds: 40));
          if (res.statusCode != 200) {
            throw Exception('HTTP ${res.statusCode} khi tải ${spec.localName}');
          }
          final contentLen = res.contentLength ?? 0;
          var received = 0;
          final sink = tmp.openWrite();
          try {
            await for (final chunk in res.stream) {
              sink.add(chunk);
              received += chunk.length;
              final mb = (received / (1024 * 1024)).toStringAsFixed(1);
              final fileFrac = contentLen > 0
                  ? (received / contentLen).clamp(0.0, 1.0)
                  : 0.0;
              final overall = (i + fileFrac) / totalFiles;
              onProgress?.call(
                overall,
                'Đang tải ${spec.localName} ($mb MB · ${i + 1}/$totalFiles)...',
              );
            }
          } finally {
            await sink.close();
          }
          if (await tmp.length() < spec.minBytes) {
            throw Exception(
              'File ${spec.localName} tải về quá nhỏ (${await tmp.length()} bytes)',
            );
          }
          if (await dest.exists()) await dest.delete();
          await tmp.rename(dest.path);
        } catch (e) {
          if (await tmp.exists()) {
            await tmp.delete().catchError((_) => tmp);
          }
          rethrow;
        }
      }
      onProgress?.call(1.0, 'Đã cài xong ${pack.shortName}');
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  Future<void> deletePack(LocalMtPack pack) async {
    final dir = Directory(await packDirPath(pack));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
