import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/src/rust/api/translate.dart' as rust_api;
import 'package:story_reader/src/rust/frb_generated.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/luat_nhan.dart';
import 'package:story_reader/translate/vietphrase_engine.dart';

void main() {
  test('Benchmark Dart vs Rust: nạp từ điển và dịch 10 chương dài', () async {
    final dllFile = File('story_core.dll');
    if (!dllFile.existsSync()) {
      markTestSkipped('Chưa có story_core.dll trên host Windows');
      return;
    }

    await RustLib.init(
      externalLibrary: ExternalLibrary.open(dllFile.absolute.path),
    );

    final phienAmGz = File('assets/dict/chinese_phien_am.txt.gz')
        .readAsBytesSync();
    final coreBytes = File('assets/dict/xianxia_core.txt').readAsBytesSync();
    final pronounsGz = File('assets/dict/pronouns.txt.gz').readAsBytesSync();
    final luatNhanGz = File('assets/dict/luat_nhan.txt.gz').readAsBytesSync();

    // 1. Benchmark nạp từ điển
    final swDartLoad = Stopwatch()..start();
    final phienAmRaw = utf8.decode(
      gzip.decode(phienAmGz),
      allowMalformed: true,
    );
    final phienAmMap = <String, String>{};
    for (final line in phienAmRaw.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#')) continue;
      final eq = t.indexOf('=');
      if (eq > 0) {
        phienAmMap[t.substring(0, eq).trim()] = t.substring(eq + 1).trim();
      }
    }
    final coreDict = CompactPhraseDict.fromText(utf8.decode(coreBytes));
    final pronounsDict = CompactPhraseDict.fromText(
      utf8.decode(gzip.decode(pronounsGz), allowMalformed: true),
    );
    final luatNhan = LuatNhanEngine.parse(
      utf8.decode(gzip.decode(luatNhanGz), allowMalformed: true),
    );
    swDartLoad.stop();

    final swRustLoad = Stopwatch()..start();
    final stats = await rust_api.initDicts(
      phienAmGz: phienAmGz,
      xianxiaCore: coreBytes,
      pronounsGz: pronounsGz,
      luatNhanGz: luatNhanGz,
    );
    swRustLoad.stop();

    // Kiểm tra BPE encode/decode chạy thật qua Rust FFI (không rơi về Dart).
    const sampleHfJson =
        '{"model":{"type":"BPE","vocab":{"<pad>":0,"<s>":1,"</s>":2,"<unk>":3,'
        '"\\u2581":4,"h":5,"i":6,"\\u2581h":7,"\\u2581hi":8,"<0x21>":9},'
        '"merges":["\\u2581 h","\\u2581h i"]}}';
    await rust_api.bpeLoadHfJson(handleId: 'bench_bpe', jsonStr: sampleHfJson);
    final bpeIds = await rust_api.bpeEncodeBatch(
      handleId: 'bench_bpe',
      texts: const ['hi!'],
    );
    expect(bpeIds.single.toList(), [8, 9, 2]);
    final bpeText = await rust_api.bpeDecodeBatch(
      handleId: 'bench_bpe',
      sequences: bpeIds,
    );
    expect(bpeText.single, 'hi!');

    expect(stats.phienAmCount.toInt(), greaterThan(1000));
    expect(stats.coreCount.toInt(), equals(coreDict.entryCount));

    // 2. Benchmark dịch 10 chương dài (mỗi chương 150 đoạn ~ 4500 chữ Hán)
    final dict = DictManager(
      phienAmOverride: phienAmMap,
      coreOverride: coreDict,
      pronounsOverride: pronounsDict,
      luatNhanOverride: luatNhan,
    );
    final engine = VietPhraseEngine(dict);
    final paragraphs = List.generate(
      150,
      (i) => '第${i + 1}段：韩立在青云门之中修炼剑法，天空乌云密布，灵气汹涌澎湃，心中却十分平静。',
    );
    final rawChapter = ChapterContent(
      url: 'https://bench.test/c/1',
      title: '第一百二十三章 剑指苍穹',
      paragraphs: paragraphs,
    );

    final swDartTrans = Stopwatch()..start();
    for (var ch = 0; ch < 10; ch++) {
      engine.convertChapter(rawChapter);
    }
    swDartTrans.stop();

    final swRustTrans = Stopwatch()..start();
    final opts = rust_api.TranslateOptsDto(
      invertDe: true,
      useLuatNhan: true,
      filterParticles: true,
      pronounProfile: 0,
    );
    for (var ch = 0; ch < 10; ch++) {
      await rust_api.translateChapter(
        title: rawChapter.title,
        paragraphs: rawChapter.paragraphs,
        options: opts,
        glossary: const [],
      );
    }
    swRustTrans.stop();

    // ignore: avoid_print
    print(
      'BENCHMARK_RESULT|load_dart_ms=${swDartLoad.elapsedMilliseconds}'
      '|load_rust_ms=${swRustLoad.elapsedMilliseconds}'
      '|trans_dart_ms=${swDartTrans.elapsedMilliseconds}'
      '|trans_rust_ms=${swRustTrans.elapsedMilliseconds}',
    );
    expect(
      swRustTrans.elapsedMilliseconds,
      lessThan(swDartTrans.elapsedMilliseconds),
    );
  });
}
