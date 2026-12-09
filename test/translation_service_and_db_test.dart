import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/data/backup.dart';
import 'package:story_reader/fetcher/chapter_prefetcher.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/translate/ai_translator.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/glossary.dart';
import 'package:story_reader/translate/translation_service.dart';

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<AppDb> freshDb(String name) async {
    final path = p.join(await getDatabasesPath(), name);
    if (await databaseFactory.databaseExists(path)) {
      await databaseFactory.deleteDatabase(path);
    }
    return AppDb(fileName: name);
  }

  DictManager fakeDict() => DictManager(
    phienAmOverride: const {'韩': 'hàn', '立': 'lập', '修': 'tu', '仙': 'tiên'},
    coreOverride: CompactPhraseDict.fromMap({'修仙': 'tu tiên'}),
  );

  test(
    'AppDb v10 lưu cache dịch, glossary và DataBackup không xuất API key',
    () async {
      final db = await freshDb('test_tr_db_backup.db');
      await db.setSetting(TranslationService.keyApiGemini, 'SECRET_GEMINI');
      await db.setSetting(TranslationService.keyApiDeepSeek, 'SECRET_DS');
      await db.setSetting(TranslationService.keyDefaultMode, 'hybrid');
      await db.upsertGlossaryBatch([
        const GlossaryEntry(
          source: '韩立',
          target: 'Hàn Lập',
          storyUrl: 'https://cn.test/b',
        ),
        const GlossaryEntry(source: '灵石', target: 'linh thạch'),
      ]);
      await db.saveTranslation(
        'https://cn.test/b/1.html',
        engine: 'ai',
        title: 'Chương 1',
        paragraphs: const ['Đoạn 1'],
        model: 'gemini-2.5-flash',
      );

      final cached = await db.getCachedTranslation('https://cn.test/b/1.html');
      expect(cached?.title, 'Chương 1');
      expect(cached?.paragraphs, ['Đoạn 1']);

      final exported = await DataBackup(db).export();
      final settings = exported['settings'] as List;
      expect(
        settings.any((r) => (r['key'] as String).startsWith('translateApiKey')),
        isFalse,
        reason: 'API key tuyệt đối không được đưa vào file sao lưu',
      );
      expect((exported['glossary'] as List).length, 2);

      final db2 = await freshDb('test_tr_db_backup_dst.db');
      await DataBackup(db2).import(exported);
      expect(await db2.getSetting(TranslationService.keyApiGemini), isNull);
      final g2 = await db2.getGlossary(storyUrl: 'https://cn.test/b');
      expect(g2.length, 2);

      await (await db.database).close();
      await (await db2.database).close();
    },
  );

  test(
    'Hybrid trả Convert ngay, dedupe AI và TTS fallback Convert khi AI lỗi',
    () async {
      final db = await freshDb('test_tr_hybrid.db');
      await db.setSetting(TranslationService.keyDefaultMode, 'hybrid');
      await db.setSetting(TranslationService.keyProvider, 'gemini');
      await db.setSetting(TranslationService.keyApiGemini, 'KEY_1');

      var aiCalls = 0;
      final okClient = MockClient((req) async {
        aiCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text':
                            '<<<TITLE>>> Chương 1: Tu tiên\n'
                            '<<<P0>>> Hàn Lập bắt đầu tu tiên.',
                      },
                    ],
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final svc = TranslationService(
        db: db,
        dict: fakeDict(),
        ai: AiTranslator(client: okClient),
      );
      final raw = ChapterContent(
        url: 'https://cn.test/b/1.html',
        title: '第1章 修仙',
        paragraphs: const ['韩立开始修仙了，这是一个漫长的修仙之路，充满了未知与危险。'],
        nextUrl: 'https://cn.test/b/2.html',
      );

      final readerRes = await svc.translateForReader(
        raw,
        storyUrl: 'https://cn.test/b',
      );
      expect(readerRes.engineUsed, 'convert');
      expect(readerRes.aiPending, isTrue);

      // Gọi song song 2 lần: chỉ 1 request AI được bắn ra nhờ dedupe _inFlight.
      final futures = await Future.wait([
        svc.translateWithAi(raw, storyUrl: 'https://cn.test/b'),
        svc.translateWithAi(raw, storyUrl: 'https://cn.test/b'),
      ]);
      expect(aiCalls, 1);
      expect(futures.first.paragraphs.first, 'Hàn Lập bắt đầu tu tiên.');

      // Lần mở sau lấy thẳng từ cache AI, không gọi lại API.
      final cachedRes = await svc.translateForReader(
        raw,
        storyUrl: 'https://cn.test/b',
      );
      expect(cachedRes.engineUsed, 'ai');
      expect(aiCalls, 1);

      // TTS khi AI lỗi (HTTP 500) phải fallback mượt sang Convert offline.
      final failSvc = TranslationService(
        db: db,
        dict: fakeDict(),
        ai: AiTranslator(
          client: MockClient((_) async => http.Response('err', 500)),
        ),
      );
      final raw2 = ChapterContent(
        url: 'https://cn.test/b/2.html',
        title: '第2章 修仙',
        paragraphs: const ['韩立继续修仙，前方山路漫漫，灵气虽然稀薄却依然坚持修炼下去。'],
      );
      final ttsOut = await failSvc.translateForTts(
        raw2,
        storyUrl: 'https://cn.test/b',
      );
      expect(ttsOut.title, contains('Chương 2'));
      expect(ttsOut.paragraphs.first, contains('tu tiên'));

      await (await db.database).close();
    },
  );

  test('ChapterPrefetcher gọi dịch sẵn AI cho cả sách local book:', () async {
    final db = await freshDb('test_tr_prefetch_book.db');
    await db.setSetting(TranslationService.keyDefaultMode, 'hybrid');
    await db.setSetting(TranslationService.keyProvider, 'gemini');
    await db.setSetting(TranslationService.keyApiGemini, 'KEY_2');

    await db.cacheChapter(
      ChapterContent(
        url: 'book:cn1:1',
        title: '第2章 修仙',
        paragraphs: const ['韩立继续修仙，天地灵气汇聚而来，丹田之中真元缓缓运转。'],
      ),
    );

    var aiCalls = 0;
    final svc = TranslationService(
      db: db,
      dict: fakeDict(),
      ai: AiTranslator(
        client: MockClient((_) async {
          aiCalls++;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'candidates': [
                  {
                    'content': {
                      'parts': [
                        {
                          'text':
                              '<<<TITLE>>> Chương 2: Tu tiên\n'
                              '<<<P0>>> Hàn Lập tiếp tục tu tiên.',
                        },
                      ],
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      ),
    );

    final prefetcher = ChapterPrefetcher(
      db: db,
      fetcher: WebFetcher(),
      adapters: AdapterRepository([]),
      gap: Duration.zero,
      translator: svc,
    );
    await prefetcher.prefetch('book:cn1:1');
    expect(aiCalls, 1);
    final cached = await db.getCachedTranslation('book:cn1:1');
    expect(cached?.paragraphs.first, 'Hàn Lập tiếp tục tu tiên.');

    await (await db.database).close();
  });
}
