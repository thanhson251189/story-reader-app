import 'package:flutter_test/flutter_test.dart';
import 'package:story_reader/adapters/adapter_repository.dart';
import 'package:story_reader/data/app_db.dart';
import 'package:story_reader/fetcher/web_fetcher.dart';
import 'package:story_reader/sources/builtin_chinese_sources.dart';
import 'package:story_reader/sources/registry.dart';

class _MemSettingsDb extends AppDb {
  final settings = <String, String>{};
  @override
  Future<String?> getSetting(String key) async => settings[key];
  @override
  Future<void> setSetting(String key, String value) async {
    settings[key] = value;
  }
}

void main() {
  test(
    'BuiltinChineseSources cài offline được cả 3 trang Trung và khớp URL',
    () async {
      final db = _MemSettingsDb();
      final repo = AdapterRepository([]);
      final reg = SourceRegistry(db, repo);

      expect(BuiltinChineseSources.entries.length, 3);
      for (final e in BuiltinChineseSources.entries) {
        await reg.install(e);
      }

      final sudugu = repo.forUrl('https://www.sudugu520.com/5/1946468.html');
      expect(sudugu, isNotNull);
      expect(sudugu!.mergeNextPage, isTrue);
      expect(sudugu.keepTocOrder, isTrue);
      expect(sudugu.cleanTitle('玄鉴仙族 > 第1665章 真王'), '第1665章 真王');

      final piaotia = repo.forUrl(
        'https://www.piaotia.com/bookinfo/1/1705.html',
      );
      expect(piaotia, isNotNull);
      expect(piaotia!.keepTocOrder, isTrue);
      expect(piaotia.paragraphBreak, 'line');
      expect(piaotia.selectors['tocLink'], contains('/html/'));

      final ixdzs8 = repo.forUrl('https://ixdzs8.com/read/12345/');
      expect(ixdzs8, isNotNull);
      expect(ixdzs8!.keepTocOrder, isTrue);
      expect(ixdzs8.selectors['tocPostUrl'], 'https://ixdzs8.com/novel/clist');
    },
  );

  test('WebFetcher.isContinuationPage nhận diện đúng trang tiếp theo của cùng chương', () {
    expect(
      WebFetcher.isContinuationPage(
        'https://www.sudugu520.com/5/1946468.html',
        'https://www.sudugu520.com/5/1946468-2.html',
        nextText: '下一页',
      ),
      isTrue,
    );
    expect(
      WebFetcher.isContinuationPage(
        'https://www.sudugu520.com/5/1946468.html',
        'https://www.sudugu520.com/5/1946468-2.html',
        nextText: '',
      ),
      isTrue,
    );
    expect(
      WebFetcher.isContinuationPage(
        'https://www.sudugu520.com/5/1946468-2.html',
        'https://www.sudugu520.com/5/1946469.html',
        nextText: '下一章',
      ),
      isFalse,
    );
  });

  test(
    'WebFetcher.parseStory với keepOrder=true giữ nguyên thứ tự mục lục',
    () {
      final map = {
        'title': 'Test',
        'chapters': [
          {'title': '第1章', 'url': 'https://www.sudugu520.com/5/99.html'},
          {'title': '第2章', 'url': 'https://www.sudugu520.com/5/14.html'},
          {'title': '第3章', 'url': 'https://www.sudugu520.com/5/70.html'},
        ],
      };
      final kept = WebFetcher.parseStory(map, keepOrder: true);
      expect(kept.chapters.map((c) => c.title).toList(), ['第1章', '第2章', '第3章']);
      final sorted = WebFetcher.parseStory(map, keepOrder: false);
      expect(sorted.chapters.map((c) => c.title).toList(), [
        '第2章',
        '第3章',
        '第1章',
      ]);
    },
  );
}
