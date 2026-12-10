import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/translate/batch_story_translator.dart';
import 'package:story_reader/translate/bpe_tokenizer.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/glossary.dart';
import 'package:story_reader/translate/local_mt_models.dart';
import 'package:story_reader/translate/local_mt_translator.dart';
import 'package:story_reader/translate/t2s.dart';
import 'package:story_reader/translate/translation_service.dart';
import 'package:story_reader/translate/vietphrase_engine.dart';

class _FakeLocalMtBackend implements LocalMtBackend {
  final Map<List<int>, List<int>> Function(Map<String, Object?> args)
  onTranslate;
  Map<String, Object?>? lastLoadedArgs;
  int? lastBeamWidth;
  int unloadCalls = 0;

  _FakeLocalMtBackend(this.onTranslate);

  @override
  Future<bool> loadModel(Map<String, Object?> args) async {
    lastLoadedArgs = args;
    return true;
  }

  @override
  Future<List<List<int>>> translateBatch(
    List<List<int>> sequences,
    int maxNewTokens, {
    int beamWidth = 3,
  }) async {
    lastBeamWidth = beamWidth;
    final map = onTranslate(lastLoadedArgs ?? const {});
    return [
      for (final seq in sequences)
        map.entries
            .firstWhere(
              (e) => _listEquals(e.key, seq),
              orElse: () => const MapEntry(<int>[], <int>[]),
            )
            .value,
    ];
  }

  @override
  Future<void> unloadModel() async {
    unloadCalls++;
  }

  static bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

Uint8List _buildMinimalSpmProto(
  List<(String piece, double score, int type)> items,
) {
  final out = BytesBuilder(copy: false);

  void writeVarint(BytesBuilder b, int v) {
    var val = v;
    while (true) {
      if ((val & ~0x7F) == 0) {
        b.addByte(val);
        break;
      }
      b.addByte((val & 0x7F) | 0x80);
      val >>>= 7;
    }
  }

  for (final item in items) {
    final sub = BytesBuilder(copy: false);
    final pBytes = utf8.encode(item.$1);
    sub.addByte((1 << 3) | 2);
    writeVarint(sub, pBytes.length);
    sub.add(pBytes);

    final fBytes = ByteData(4)..setFloat32(0, item.$2, Endian.little);
    sub.addByte((2 << 3) | 5);
    sub.add(fBytes.buffer.asUint8List());

    sub.addByte((3 << 3) | 0);
    writeVarint(sub, item.$3);

    final subBytes = sub.takeBytes();
    out.addByte((1 << 3) | 2);
    writeVarint(out, subBytes.length);
    out.add(subBytes);
  }
  return out.takeBytes();
}

Future<void> _seedFakePackFiles(String rootDir, LocalMtPack pack) async {
  final dir = Directory(p.join(rootDir, 'local_mt', pack.id));
  await dir.create(recursive: true);

  for (final spec in pack.files) {
    final file = File(p.join(dir.path, spec.localName));
    if (spec.localName == 'tokenizer.json') {
      await file.writeAsString(
        jsonEncode({
          'model': {
            'type': 'BPE',
            'vocab': {
              '<pad>': 0,
              '<s>': 1,
              '</s>': 2,
              '<unk>': 3,
              '\u2581': 4,
              '修': 5,
              '仙': 6,
              '\u2581修仙': 7,
              '\u2581T': 8,
              'u': 9,
              '\u2581tiên': 10,
              '\u2581Tu': 11,
            },
            'merges': [
              ['\u2581', '修'],
              ['\u2581修', '仙'],
              ['\u2581', 'T'],
              ['\u2581T', 'u'],
            ],
          },
        }),
      );
    } else if (spec.localName == 'source.spm' ||
        spec.localName == 'target.spm') {
      await file.writeAsBytes(
        _buildMinimalSpmProto([
          ('<unk>', 0.0, 2),
          ('<s>', 0.0, 3),
          ('</s>', 0.0, 3),
          ('<pad>', 0.0, 3),
          for (var b = 0; b < 256; b++)
            (
              '<0x${b.toRadixString(16).toUpperCase().padLeft(2, '0')}>',
              0.0,
              6,
            ),
          ('\u2581', -10.0, 1),
          ('道', -11.0, 1),
          ('友', -12.0, 1),
          ('\u2581道友', -1.0, 1),
          ('\u2581đạo', -2.0, 1),
          ('\u2581hữu', -3.0, 1),
        ]),
      );
    } else if (spec.localName == 'trim_meta.json') {
      await file.writeAsString(
        jsonEncode({'keep_ids': List<int>.generate(266, (i) => i)}),
      );
    } else {
      await file.writeAsBytes(Uint8List(spec.minBytes + 16));
    }
    final curLen = await file.length();
    if (curLen < spec.minBytes &&
        !spec.localName.endsWith('.json') &&
        !spec.localName.endsWith('.spm')) {
      await file.writeAsBytes(Uint8List(spec.minBytes + 16));
    } else if (curLen < spec.minBytes && spec.localName == 'trim_meta.json') {
      await file.writeAsString(
        jsonEncode({'keep_ids': List<int>.generate(3000, (i) => i)}),
      );
    } else if (curLen < spec.minBytes && spec.localName == 'tokenizer.json') {
      final padded = <String, int>{
        '<pad>': 0,
        '<s>': 1,
        '</s>': 2,
        '<unk>': 3,
        '\u2581': 4,
        '修': 5,
        '仙': 6,
        '\u2581修仙': 7,
        '\u2581T': 8,
        'u': 9,
        '\u2581tiên': 10,
        '\u2581Tu': 11,
      };
      for (var i = 12; i < 60000; i++) {
        padded['p_$i'] = i;
      }
      await file.writeAsString(
        jsonEncode({
          'model': {
            'type': 'BPE',
            'vocab': padded,
            'merges': [
              ['\u2581', '修'],
              ['\u2581修', '仙'],
              ['\u2581', 'T'],
              ['\u2581T', 'u'],
            ],
          },
        }),
      );
    } else if (curLen < spec.minBytes &&
        (spec.localName == 'source.spm' || spec.localName == 'target.spm')) {
      await file.writeAsBytes(
        _buildMinimalSpmProto([
          ('<unk>', 0.0, 2),
          ('<s>', 0.0, 3),
          ('</s>', 0.0, 3),
          ('<pad>', 0.0, 3),
          for (var b = 0; b < 256; b++)
            (
              '<0x${b.toRadixString(16).toUpperCase().padLeft(2, '0')}>',
              0.0,
              6,
            ),
          ('\u2581', -10.0, 1),
          ('道', -11.0, 1),
          ('友', -12.0, 1),
          ('\u2581道', -5.0, 1),
          ('\u2581道友', -1.0, 1),
          ('\u2581đạo', -2.0, 1),
          ('\u2581hữu', -3.0, 1),
          for (var k = 0; k < 20000; k++) ('k_$k', -100.0 - k, 1),
        ]),
      );
    }
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('BpeTokenizer', () {
    test('fromHuggingFaceJson encode BPE merges, <0xNN> fallback & decode', () {
      final tok = BpeTokenizer.fromHuggingFaceJson(
        jsonEncode({
          'model': {
            'type': 'BPE',
            'vocab': {
              '<pad>': 0,
              '<s>': 1,
              '</s>': 2,
              '<unk>': 3,
              '<0xC3>': 4,
              '<0xA1>': 5,
              '\u2581': 6,
              '修': 7,
              '仙': 8,
              '\u2581修': 9,
              '\u2581修仙': 10,
              'X': 11,
              '\u2581X': 12,
            },
            'merges': [
              ['\u2581', '修'],
              ['\u2581修', '仙'],
              '\u2581 X',
            ],
          },
        }),
      );

      final ids = tok.encode('修仙 X');
      expect(ids, [10, 12, 2]);
      expect(tok.decode([1, 10, 4, 5, 2, 0]), '修仙á');
    });

    test(
      'chuẩn hoá dấu câu fullwidth Trung sang halfwidth ASCII trước khi BPE',
      () {
        final tok = BpeTokenizer.fromHuggingFaceJson(
          jsonEncode({
            'model': {
              'type': 'BPE',
              'vocab': {
                '<pad>': 0,
                '<s>': 1,
                '</s>': 2,
                '<unk>': 3,
                '\u2581': 4,
                '修': 5,
                '仙': 6,
                '\u2581修仙': 7,
                ',': 8,
                '!': 9,
                '.': 10,
              },
              'merges': [
                ['\u2581', '修'],
                ['\u2581修', '仙'],
              ],
            },
          }),
        );

        // `，` (U+FF0C) -> `,`, `！` (U+FF01) -> `!`, `…` (U+2026) -> `...`
        expect(tok.encode('修仙，！…'), [7, 8, 9, 10, 10, 10, 2]);
      },
    );

    test(
      'fromSentencePieceBytes giải mã protobuf BPE & encode/decode khớp',
      () {
        final spmBytes = _buildMinimalSpmProto([
          ('<unk>', 0.0, 2),
          ('<s>', 0.0, 3),
          ('</s>', 0.0, 3),
          ('<pad>', 0.0, 3),
          for (var b = 0; b < 256; b++)
            (
              '<0x${b.toRadixString(16).toUpperCase().padLeft(2, '0')}>',
              0.0,
              6,
            ),
          ('\u2581', -10.0, 1),
          ('道', -11.0, 1),
          ('友', -12.0, 1),
          ('\u2581道', -5.0, 1),
          ('\u2581道友', -1.0, 1),
          ('\u2581đạo', -2.0, 1),
          ('\u2581hữu', -3.0, 1),
        ]);
        final tok = BpeTokenizer.fromSentencePieceBytes(spmBytes);
        final encoded = tok.encode('道友');
        expect(encoded.last, 2);
        expect(tok.decode(encoded), '道友');
        expect(
          tok.decode([
            tok.pieceToId['\u2581đạo']!,
            tok.pieceToId['\u2581hữu']!,
            2,
          ]),
          'đạo hữu',
        );
      },
    );

    test('encode tách theo khoảng trắng, không merge vượt biên từ', () {
      final tok = BpeTokenizer.fromHuggingFaceJson(
        jsonEncode({
          'model': {
            'type': 'BPE',
            'vocab': {
              '<pad>': 0,
              '<s>': 1,
              '</s>': 2,
              '<unk>': 3,
              '\u2581': 4,
              'a': 5,
              'b': 6,
              '\u2581a': 7,
              '\u2581b': 8,
              'a\u2581': 9,
              'a\u2581b': 10,
            },
            'merges': [
              ['a', '\u2581'],
              ['a\u2581', 'b'],
              ['\u2581', 'a'],
              ['\u2581', 'b'],
            ],
          },
        }),
      );
      expect(tok.encode('a b'), [7, 8, 2]);
    });
  });

  group('LocalMtTranslator & BatchStoryTranslator', () {
    test('dịch được cả MoxhiMT-30 (merged) & HachimiMT-60-QT (split) và giữ 1-1 số đoạn', () async {
      final tmpDir = Directory.systemTemp.createTempSync('local_mt_test_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      await _seedFakePackFiles(tmpDir.path, LocalMtPack.moxhi30);
      await _seedFakePackFiles(tmpDir.path, LocalMtPack.hachimi60qt);

      final manager = LocalMtManager(baseDirOverride: tmpDir.path);
      expect(await manager.isInstalled(LocalMtPack.moxhi30), isTrue);
      expect(await manager.isInstalled(LocalMtPack.hachimi60qt), isTrue);

      final backend = _FakeLocalMtBackend((args) {
        if (args['layout'] == 'merged') {
          return {
            [7, 2]: [11, 10, 2],
          };
        }
        return {
          [264, 2]: [265, 266, 2],
        };
      });
      final translator = LocalMtTranslator(manager: manager, backend: backend);

      final chMoxhi = await translator.translateChapter(
        ChapterContent(
          url: 'https://cn.test/b/1',
          title: '第1章 修仙',
          paragraphs: const ['---', '修仙'],
          nextUrl: 'https://cn.test/b/2',
        ),
        pack: LocalMtPack.moxhi30,
      );
      expect(backend.lastLoadedArgs?['layout'], 'merged');
      expect(chMoxhi.title, 'Chương 1: Tu tiên');
      expect(chMoxhi.paragraphs, ['---', 'Tu tiên']);
      expect(chMoxhi.nextUrl, 'https://cn.test/b/2');

      final chHachimi = await translator.translateChapter(
        ChapterContent(
          url: 'https://cn.test/b/2',
          title: '第2章 道友',
          paragraphs: const ['道友'],
        ),
        pack: LocalMtPack.hachimi60qt,
      );
      expect(backend.lastLoadedArgs?['layout'], 'split');
      expect((backend.lastLoadedArgs?['keepIds'] as List?)?.isNotEmpty, isTrue);
      expect(chHachimi.title, 'Chương 2: Đạo hữu');
      expect(chHachimi.paragraphs, ['Đạo hữu']);
    });

    test('splitForModel chia đoạn dài theo giới hạn <= 140 chữ Hán', () {
      final longSentence =
          '${List.filled(60, '修仙').join('，')}。${List.filled(40, '问道').join('，')}。';
      final parts = LocalMtTranslator.splitForModel(longSentence);
      expect(parts.length, greaterThanOrEqualTo(2));
      for (final p in parts) {
        final cjk = p.runes.where((r) => r >= 0x4E00 && r <= 0x9FFF).length;
        expect(cjk, lessThanOrEqualTo(140));
      }
    });

    test(
      'BatchStoryTranslator dịch N chương kế, toàn bộ TOC và dừng khi huỷ',
      () async {
        final dbName = 'test_batch_mt.db';
        final dbPath = p.join(await getDatabasesPath(), dbName);
        if (await databaseFactory.databaseExists(dbPath)) {
          await databaseFactory.deleteDatabase(dbPath);
        }
        final db = AppDb(fileName: dbName);
        addTearDown(() async => (await db.database).close());

        final tmpDir = Directory.systemTemp.createTempSync('batch_mt_test_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        await _seedFakePackFiles(tmpDir.path, LocalMtPack.moxhi30);

        final manager = LocalMtManager(baseDirOverride: tmpDir.path);
        final backend = _FakeLocalMtBackend(
          (_) => {
            [7, 2]: [11, 10, 2],
          },
        );
        await db.setSetting(TranslationService.keyDefaultMode, 'local_ai');
        await db.setSetting(TranslationService.keyLocalMtModel, 'moxhi30');

        final toc = [
          for (var i = 1; i <= 4; i++)
            ChapterRef(title: '第$i章 修仙', url: 'book:b1:$i'),
        ];
        await db.saveToc('book:b1', toc);
        for (var i = 1; i <= 4; i++) {
          await db.cacheChapter(
            ChapterContent(
              url: 'book:b1:$i',
              title: '第$i章 修仙',
              paragraphs: const ['修仙修仙修仙修仙修仙修仙修仙修仙修仙修仙修仙'],
              nextUrl: i < 4 ? 'book:b1:${i + 1}' : null,
            ),
          );
        }

        final svc = TranslationService(
          db: db,
          localMtManager: manager,
          localMt: LocalMtTranslator(manager: manager, backend: backend),
        );
        final batch = BatchStoryTranslator(
          db: db,
          fetcher: WebFetcher(),
          adapters: AdapterRepository([]),
          translator: svc,
          webGap: Duration.zero,
        );

        // Dịch 2 chương kế tiếp tính từ chương 2 (chương 2 & 3).
        final p1 = await batch.translateStory(
          storyUrl: 'book:b1',
          currentChapterUrl: 'book:b1:2',
          maxChapters: 2,
        );
        expect(p1.translated, 2);
        expect(
          await db.getCachedTranslation('book:b1:2', engine: 'local_mt'),
          isNotNull,
        );
        expect(
          await db.getCachedTranslation('book:b1:3', engine: 'local_mt'),
          isNotNull,
        );
        expect(
          await db.getCachedTranslation('book:b1:1', engine: 'local_mt'),
          isNull,
        );

        // Dịch toàn bộ truyện -> bỏ qua 2 chương đã có, dịch 2 chương còn lại (1 & 4).
        final p2 = await batch.translateStory(
          storyUrl: 'book:b1',
          currentChapterUrl: 'book:b1:2',
          maxChapters: null,
        );
        expect(p2.skipped, 2);
        expect(p2.translated, 2);

        // Huỷ giữa chừng với force=true.
        final cancel = BatchTranslateCancelToken();
        var saw = 0;
        final p3 = await batch.translateStory(
          storyUrl: 'book:b1',
          currentChapterUrl: 'book:b1:1',
          maxChapters: null,
          force: true,
          cancelToken: cancel,
          onProgress: (_) {
            saw++;
            if (saw == 1) cancel.cancel();
          },
        );
        expect(p3.done, 1);
      },
    );

    test('splitForModel giữ dấu đóng ngoặc cùng câu kết thúc và nhận diện gói FP16', () {
      final dialog =
          '“${List.filled(139, '修').join('')}！”他说道。“${List.filled(40, '仙').join('')}。”';
      final chunks = LocalMtTranslator.splitForModel(dialog);
      expect(chunks.length, greaterThanOrEqualTo(2));
      expect(chunks.first, endsWith('！”'));

      expect(
        LocalMtPack.parseId('hachimi60qt_fp16'),
        LocalMtModelId.hachimi60qtFp16,
      );
      final fp16 = LocalMtPack.byId(LocalMtModelId.hachimi60qtFp16);
      expect(fp16.layout, 'split');
      expect(fp16.files.any((f) => f.remoteUrl.contains('/fp16/')), isTrue);
    });

    test('translateChapter sửa Glossary, vá chữ Hán lọt qua Convert và truyền beamWidth', () async {
      final tmpDir = Directory.systemTemp.createTempSync('local_mt_post_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final dir = Directory(p.join(tmpDir.path, 'local_mt', 'moxhi30'));
      await dir.create(recursive: true);
      for (final spec in LocalMtPack.moxhi30.files) {
        final file = File(p.join(dir.path, spec.localName));
        if (spec.localName == 'tokenizer.json') {
          final extra = <String, int>{
            '<pad>': 0,
            '<s>': 1,
            '</s>': 2,
            '<unk>': 3,
            '\u2581': 4,
            '韩': 5,
            '立': 6,
            '修': 7,
            '仙': 8,
            '道': 9,
            '友': 10,
            '\u2581hàn': 11,
            '\u2581lập': 12,
            '\u2581bước': 13,
            '\u2581vào': 14,
            '\u2581修仙': 15,
            '\u2581韩': 16,
            '\u2581修': 17,
            '\u2581道': 18,
            '走': 19,
            '进': 20,
          };
          for (var i = 21; i < 60000; i++) {
            extra['t_$i'] = i;
          }
          await file.writeAsString(
            jsonEncode({
              'model': {'type': 'BPE', 'vocab': extra, 'merges': []},
            }),
          );
        } else {
          await file.writeAsBytes(Uint8List(spec.minBytes + 8));
        }
      }

      final manager = LocalMtManager(baseDirOverride: tmpDir.path);
      final tokJson = await File(p.join(dir.path, 'tokenizer.json'))
          .readAsString();
      final tok = BpeTokenizer.fromHuggingFaceJson(tokJson);
      final seq1 = tok.encode('韩立走进修仙');
      final seq2 = tok.encode('道友修仙');

      final backend = _FakeLocalMtBackend(
        (_) => {
          // Model dịch 'hàn lập bước vào 修仙' -> thiếu viết hoa Glossary + sót '修仙'.
          seq1: [11, 12, 13, 14, 15, 2],
          // Model dịch sót quá nhiều chữ Hán (rơi về rỗng -> fallback toàn bộ bằng Convert).
          seq2: [2],
        },
      );

      final fallback = VietPhraseEngine(
        DictManager(
          phienAmOverride: const {
            '韩': 'hàn',
            '立': 'lập',
            '修': 'tu',
            '仙': 'tiên',
            '道': 'đạo',
            '友': 'hữu',
          },
          coreOverride: CompactPhraseDict.fromMap({
            '修仙': 'tu tiên',
            '道友': 'đạo hữu',
          }),
        ),
      );

      final translator = LocalMtTranslator(manager: manager, backend: backend);
      final out = await translator.translateChapter(
        ChapterContent(
          url: 'https://cn.test/1',
          title: '第1章',
          paragraphs: const ['韩立走进修仙', '道友修仙'],
        ),
        pack: LocalMtPack.moxhi30,
        glossary: const [GlossaryEntry(source: '韩立', target: 'Hàn Lập')],
        fallbackConverter: fallback,
        beamWidth: 4,
      );

      expect(backend.lastBeamWidth, 4);
      expect(out.paragraphs[0], 'Hàn Lập bước vào tu tiên');
      expect(out.paragraphs[1], 'Đạo hữu tu tiên');
    });

    test('Glossary hậu kỳ thay đúng khi ONNX dịch nghĩa đen theo VietPhrase/Core và vá đoạn bị cắt quá ngắn', () async {
      final tmpDir = Directory.systemTemp.createTempSync('local_mt_gloss_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final dir = Directory(p.join(tmpDir.path, 'local_mt', 'moxhi30'));
      await dir.create(recursive: true);
      for (final spec in LocalMtPack.moxhi30.files) {
        final file = File(p.join(dir.path, spec.localName));
        if (spec.localName == 'tokenizer.json') {
          final vocab = <String, int>{
            '<pad>': 0,
            '<s>': 1,
            '</s>': 2,
            '<unk>': 3,
            '\u2581': 4,
            '林': 5,
            '风': 6,
            '走': 7,
            '进': 8,
            '\u2581林': 9,
            '\u2581rừng': 10,
            '\u2581gió': 11,
            '\u2581bước': 12,
            '\u2581vào': 13,
            '\u2581ok': 14,
            '修': 15,
            '仙': 16,
            '\u2581修': 17,
          };
          for (var i = 18; i < 60000; i++) {
            vocab['t_$i'] = i;
          }
          await file.writeAsString(
            jsonEncode({
              'model': {'type': 'BPE', 'vocab': vocab, 'merges': []},
            }),
          );
        } else {
          await file.writeAsBytes(Uint8List(spec.minBytes + 8));
        }
      }

      final manager = LocalMtManager(baseDirOverride: tmpDir.path);
      final tok = BpeTokenizer.fromHuggingFaceJson(
        await File(p.join(dir.path, 'tokenizer.json')).readAsString(),
      );
      final seqLiteral = tok.encode('林风走进');
      final longSource = '修仙修仙修仙修仙修仙修仙修仙'; // 14 chữ Hán
      final seqTooShort = tok.encode(longSource);

      final backend = _FakeLocalMtBackend(
        (_) => {
          // Model dịch nghĩa đen "rừng gió bước vào" thay vì tên riêng "Lâm Phong".
          seqLiteral: [10, 11, 12, 13, 2],
          // Model bị cắt cụt còn đúng "ok" cho nguồn 14 chữ Hán -> phải fallback Convert.
          seqTooShort: [14, 2],
        },
      );

      final fallback = VietPhraseEngine(
        DictManager(
          phienAmOverride: const {
            '林': 'lâm',
            '风': 'phong',
            '修': 'tu',
            '仙': 'tiên',
          },
          vietPhraseOverride: CompactPhraseDict.fromMap({
            '林风': 'rừng gió',
            '修仙': 'tu tiên',
          }),
        ),
      );

      final translator = LocalMtTranslator(manager: manager, backend: backend);
      final out = await translator.translateChapter(
        ChapterContent(
          url: 'https://cn.test/1',
          title: '第1章',
          paragraphs: ['林风走进', longSource],
        ),
        pack: LocalMtPack.moxhi30,
        glossary: const [GlossaryEntry(source: '林风', target: 'Lâm Phong')],
        fallbackConverter: fallback,
      );

      expect(out.paragraphs[0], 'Lâm Phong bước vào');
      expect(out.paragraphs[1], contains('Tu tiên'));
    });

    test('chuyển Phồn thể -> Giản thể trước khi encode ONNX và nhận diện MoxhiMT-30 FP16', () async {
      // Kiểm tra trực tiếp câu Phồn thể thực tế từ truyện.
      expect(
        TradToSimp.convert('第2章 學校：張羽的時鐘聲與試卷不斷書寫'),
        '第2章 学校：张羽的时钟声与试卷不断书写',
      );
      expect(TradToSimp.convert('已经简体'), '已经简体');

      expect(LocalMtPack.parseId('moxhi30_fp32'), LocalMtModelId.moxhi30Fp32);
      expect(LocalMtPack.parseId('moxhi30_fp16'), LocalMtModelId.moxhi30Fp32);
      final moxhiFp32 = LocalMtPack.byId(LocalMtModelId.moxhi30Fp32);
      expect(moxhiFp32.layout, 'merged');
      expect(moxhiFp32.encoderFile, 'encoder_model.onnx');
      expect(moxhiFp32.decoderFile, 'decoder_model_merged.onnx');

      final tmpDir = Directory.systemTemp.createTempSync('local_mt_t2s_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      await _seedFakePackFiles(tmpDir.path, LocalMtPack.moxhi30);

      final manager = LocalMtManager(baseDirOverride: tmpDir.path);
      final tok = BpeTokenizer.fromHuggingFaceJson(
        await File(p.join(tmpDir.path, 'local_mt', 'moxhi30', 'tokenizer.json'))
            .readAsString(),
      );
      // Nguồn là chữ Phồn thể `學校` nhưng backend chỉ nhận token Giản thể `学校`.
      final seqSimp = tok.encode('学校');
      final backend = _FakeLocalMtBackend(
        (_) => {
          seqSimp: [11, 10, 2],
        },
      );
      final translator = LocalMtTranslator(manager: manager, backend: backend);
      final out = await translator.translateChapter(
        ChapterContent(
          url: 'https://cn.test/t2s/1',
          title: '第1章 學校',
          paragraphs: const ['學校'],
        ),
        pack: LocalMtPack.moxhi30,
      );
      expect(out.title, 'Chương 1: Tu tiên');
      expect(out.paragraphs, ['Tu tiên']);
    });
  });
}
