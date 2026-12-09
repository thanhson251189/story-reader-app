import 'dart:convert';
import 'dart:typed_data';

/// Tokenizer BPE tương thích MarianMT/SentencePiece thuần Dart:
/// hỗ trợ cả `tokenizer.json` (HuggingFace BPE) lẫn `source.spm`/`target.spm` protobuf.
class BpeTokenizer {
  final List<String> idToPiece;
  final Map<String, int> pieceToId;
  final Map<String, double> _pairMergeScores;
  final Map<String, double> _joinedMergeScores;
  final int padId;
  final int bosId;
  final int eosId;
  final int unkId;

  BpeTokenizer._(
    this._pairMergeScores,
    this._joinedMergeScores, {
    required this.idToPiece,
    required this.pieceToId,
    required this.padId,
    required this.bosId,
    required this.eosId,
    required this.unkId,
  });

  static final _byteTokenRe = RegExp(r'^<0x([0-9A-Fa-f]{2})>$');
  static final _multiSpaceRe = RegExp(r'\s+');

  /// Nạp từ file `tokenizer.json` của HuggingFace (`model.type == "BPE"`).
  factory BpeTokenizer.fromHuggingFaceJson(String jsonStr) {
    final decoded = jsonDecode(jsonStr);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('tokenizer.json không hợp lệ');
    }
    final model = decoded['model'];
    if (model is! Map<String, dynamic>) {
      throw const FormatException('tokenizer.json thiếu mục model');
    }
    final rawVocab = model['vocab'];
    if (rawVocab is! Map<String, dynamic> || rawVocab.isEmpty) {
      throw const FormatException('tokenizer.json thiếu vocab');
    }

    final pieceToId = <String, int>{};
    var maxId = -1;
    rawVocab.forEach((k, v) {
      final id = (v as num).toInt();
      pieceToId[k] = id;
      if (id > maxId) maxId = id;
    });

    final added = decoded['added_tokens'];
    if (added is List) {
      for (final item in added) {
        if (item is Map<String, dynamic>) {
          final content = item['content'] as String?;
          final id = (item['id'] as num?)?.toInt();
          if (content != null && id != null) {
            pieceToId[content] = id;
            if (id > maxId) maxId = id;
          }
        }
      }
    }

    final idToPiece = List<String>.filled(maxId + 1, '');
    pieceToId.forEach((k, id) {
      if (id >= 0 && id < idToPiece.length) {
        idToPiece[id] = k;
      }
    });

    final pairMergeScores = <String, double>{};
    final rawMerges = model['merges'];
    if (rawMerges is List) {
      for (var rank = 0; rank < rawMerges.length; rank++) {
        final entry = rawMerges[rank];
        String? a;
        String? b;
        if (entry is List && entry.length >= 2) {
          a = entry[0]?.toString();
          b = entry[1]?.toString();
        } else if (entry is String) {
          final sp = entry.indexOf(' ');
          if (sp > 0 && sp + 1 < entry.length) {
            a = entry.substring(0, sp);
            b = entry.substring(sp + 1);
          }
        }
        if (a != null && b != null) {
          pairMergeScores['$a\u0000$b'] = -rank.toDouble();
        }
      }
    }

    return BpeTokenizer._(
      pairMergeScores,
      const {},
      idToPiece: idToPiece,
      pieceToId: pieceToId,
      padId: pieceToId['<pad>'] ?? 0,
      bosId: pieceToId['<s>'] ?? 1,
      eosId: pieceToId['</s>'] ?? 2,
      unkId: pieceToId['<unk>'] ?? 3,
    );
  }

  /// Nạp trực tiếp từ bytes của file protobuf SentencePiece (`source.spm` / `target.spm`).
  factory BpeTokenizer.fromSentencePieceBytes(Uint8List bytes) {
    final pieces = <String>[];
    final scores = <double>[];
    final types = <int>[];

    final fields = _parseProtoFields(bytes, 0, bytes.length);
    for (final f in fields) {
      // Field 1 trong ModelProto: repeated SentencePiece pieces
      if (f.fieldNumber == 1 && f.wireType == 2 && f.bytes != null) {
        String piece = '';
        double score = 0.0;
        int type = 1;
        final sub = _parseProtoFields(f.bytes!, 0, f.bytes!.length);
        for (final sf in sub) {
          if (sf.fieldNumber == 1 && sf.wireType == 2 && sf.bytes != null) {
            piece = utf8.decode(sf.bytes!, allowMalformed: true);
          } else if (sf.fieldNumber == 2 &&
              sf.wireType == 5 &&
              sf.bytes != null) {
            final bd = ByteData.sublistView(sf.bytes!);
            score = bd.getFloat32(0, Endian.little);
          } else if (sf.fieldNumber == 3 && sf.wireType == 0) {
            type = sf.varint;
          }
        }
        pieces.add(piece);
        scores.add(score);
        types.add(type);
      }
    }

    if (pieces.isEmpty) {
      throw const FormatException('File .spm không chứa piece nào');
    }

    final pieceToId = <String, int>{};
    final joinedMergeScores = <String, double>{};
    for (var i = 0; i < pieces.length; i++) {
      final p = pieces[i];
      pieceToId.putIfAbsent(p, () => i);
      // Type 1 (NORMAL) có >= 2 ký tự là kết quả BPE merge kèm điểm ưu tiên.
      if (types[i] == 1 && p.runes.length > 1) {
        joinedMergeScores[p] = scores[i];
      }
    }

    return BpeTokenizer._(
      const {},
      joinedMergeScores,
      idToPiece: pieces,
      pieceToId: pieceToId,
      padId: pieceToId['<pad>'] ?? 3,
      bosId: pieceToId['<s>'] ?? 1,
      eosId: pieceToId['</s>'] ?? 2,
      unkId: pieceToId['<unk>'] ?? 0,
    );
  }

  /// Mã hoá văn bản sang chuỗi token IDs BPE (có gắn `</s>` ở cuối nếu [appendEos]).
  /// Tách theo khoảng trắng trước khi chạy BPE để khớp chính xác chuẩn
  /// `WhitespaceSplit + Metaspace` của MarianMT/SentencePiece.
  List<int> encode(String text, {bool appendEos = true, int maxTokens = 480}) {
    final normalized = _normalizeSentencePieceInput(text);
    if (normalized.isEmpty) return const [];

    final maxContent = appendEos
        ? (maxTokens - 1).clamp(1, maxTokens)
        : maxTokens;
    final out = <int>[];

    for (final word in normalized.split(' ')) {
      if (word.isEmpty || out.length >= maxContent) continue;
      final syms = <String>[
        '\u2581',
        for (final r in word.runes) String.fromCharCode(r),
      ];

      while (syms.length >= 2) {
        var bestIdx = -1;
        var bestScore = double.negativeInfinity;
        for (var i = 0; i < syms.length - 1; i++) {
          final a = syms[i];
          final b = syms[i + 1];
          final score =
              _pairMergeScores['$a\u0000$b'] ?? _joinedMergeScores['$a$b'];
          if (score != null && score > bestScore) {
            bestScore = score;
            bestIdx = i;
          }
        }
        if (bestIdx < 0) break;
        syms[bestIdx] = '${syms[bestIdx]}${syms[bestIdx + 1]}';
        syms.removeAt(bestIdx + 1);
      }

      for (final sym in syms) {
        if (out.length >= maxContent) break;
        final id = pieceToId[sym];
        if (id != null) {
          out.add(id);
          continue;
        }
        // Byte fallback `<0xNN>` theo chuẩn SentencePiece.
        final utfBytes = utf8.encode(sym);
        for (final b in utfBytes) {
          if (out.length >= maxContent) break;
          final hex = b.toRadixString(16).toUpperCase().padLeft(2, '0');
          out.add(pieceToId['<0x$hex>'] ?? unkId);
        }
      }
    }

    if (out.isEmpty) return const [];
    if (appendEos) {
      out.add(eosId);
    }
    return out;
  }

  /// Giải mã danh sách token IDs về chuỗi văn bản, gộp `<0xNN>` UTF-8 và xoá metaspace đầu.
  String decode(List<int> ids) {
    if (ids.isEmpty) return '';
    final out = StringBuffer();
    final byteBuf = <int>[];

    void flushBytes() {
      if (byteBuf.isEmpty) return;
      out.write(utf8.decode(byteBuf, allowMalformed: true));
      byteBuf.clear();
    }

    for (final id in ids) {
      if (id < 0 || id >= idToPiece.length) continue;
      if (id == padId || id == bosId || id == eosId || id == unkId) continue;
      final piece = idToPiece[id];
      if (piece.isEmpty ||
          piece == '<pad>' ||
          piece == '<s>' ||
          piece == '</s>' ||
          piece == '<unk>') {
        continue;
      }
      final m = _byteTokenRe.firstMatch(piece);
      if (m != null) {
        byteBuf.add(int.parse(m[1]!, radix: 16));
        continue;
      }
      flushBytes();
      out.write(piece);
    }
    flushBytes();

    var text = out.toString().replaceAll('\u2581', ' ');
    if (text.startsWith(' ')) {
      text = text.substring(1);
    }
    return text;
  }

  /// Chuẩn hoá NFKC cho dải fullwidth ASCII (`U+FF01..U+FF5E`, trừ `～` `U+FF5E`)
  /// và dấu ba chấm `…` khớp bảng Precompiled của SentencePiece/MarianMT, tránh rơi vào
  /// byte-fallback `<0xNN>` làm sai lệch bản dịch.
  static String _normalizeSentencePieceInput(String text) {
    final sb = StringBuffer();
    for (final r in text.runes) {
      if ((r >= 0x0001 && r <= 0x0008) ||
          r == 0x000B ||
          (r >= 0x000E && r <= 0x001F) ||
          r == 0x007F) {
        continue;
      }
      if (r == 0x3000 || r == 0x00A0 || r == 0xFEFF) {
        sb.write(' ');
      } else if (r == 0x2026) {
        sb.write('...');
      } else if (r >= 0xFF01 && r <= 0xFF5D) {
        sb.writeCharCode(r - 0xFEE0);
      } else {
        sb.writeCharCode(r);
      }
    }
    return sb.toString().replaceAll(_multiSpaceRe, ' ').trim();
  }

  static List<({int fieldNumber, int wireType, int varint, Uint8List? bytes})>
  _parseProtoFields(Uint8List buf, int start, int end) {
    final fields =
        <({int fieldNumber, int wireType, int varint, Uint8List? bytes})>[];
    var pos = start;
    while (pos < end) {
      final (tag, nextPos) = _readVarint(buf, pos, end);
      pos = nextPos;
      final fieldNum = tag >> 3;
      final wireType = tag & 0x07;
      switch (wireType) {
        case 0: // varint
          final (v, p2) = _readVarint(buf, pos, end);
          pos = p2;
          fields.add((
            fieldNumber: fieldNum,
            wireType: 0,
            varint: v,
            bytes: null,
          ));
        case 1: // 64-bit
          if (pos + 8 > end) return fields;
          fields.add((
            fieldNumber: fieldNum,
            wireType: 1,
            varint: 0,
            bytes: Uint8List.sublistView(buf, pos, pos + 8),
          ));
          pos += 8;
        case 2: // length-delimited
          final (len, p2) = _readVarint(buf, pos, end);
          pos = p2;
          if (len < 0 || pos + len > end) return fields;
          fields.add((
            fieldNumber: fieldNum,
            wireType: 2,
            varint: 0,
            bytes: Uint8List.sublistView(buf, pos, pos + len),
          ));
          pos += len;
        case 5: // 32-bit
          if (pos + 4 > end) return fields;
          fields.add((
            fieldNumber: fieldNum,
            wireType: 5,
            varint: 0,
            bytes: Uint8List.sublistView(buf, pos, pos + 4),
          ));
          pos += 4;
        default:
          return fields;
      }
    }
    return fields;
  }

  static (int, int) _readVarint(Uint8List buf, int pos, int end) {
    var shift = 0;
    var value = 0;
    while (pos < end) {
      final b = buf[pos++];
      value |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return (value, pos);
      shift += 7;
    }
    return (value, pos);
  }
}
