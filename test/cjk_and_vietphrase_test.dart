import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:story_reader/core/models.dart';
import 'package:story_reader/translate/cjk_utils.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/glossary.dart';
import 'package:story_reader/translate/vietphrase_engine.dart';

void main() {
  group('CjkUtils', () {
    test('nhận diện văn bản tiếng Trung và tiếng Việt chính xác', () {
      expect(
        CjkUtils.isChineseText('陆江仙熬夜猝死，残魂却附在了一面满是裂痕的青灰色铜镜上，飘落到了浩瀚无垠的修仙世界。'),
        isTrue,
      );
      expect(
        CjkUtils.isChineseText(
          'Lục Giang Tiên thức khuya đột tử, tàn hồn bám vào một chiếc gương đồng.',
        ),
        isFalse,
      );
      expect(CjkUtils.isChineseShort('第1章 初入'), isTrue);
      expect(CjkUtils.isChineseShort('Chương 1: Khởi đầu'), isFalse);
    });

    test('parseChineseNumber đọc được số Hán và số Ả Rập', () {
      expect(CjkUtils.parseChineseNumber('123'), 123);
      expect(CjkUtils.parseChineseNumber('一'), 1);
      expect(CjkUtils.parseChineseNumber('十二'), 12);
      expect(CjkUtils.parseChineseNumber('一百二十三'), 123);
      expect(CjkUtils.parseChineseNumber('两千零五'), 2005);
      expect(CjkUtils.parseChineseNumber('一万零三十'), 10030);
    });

    test('normalizeChapterHeading đổi 第...章 sang Chương ...', () {
      expect(CjkUtils.normalizeChapterHeading('第1665章 真王'), 'Chương 1665: 真王');
      expect(CjkUtils.normalizeChapterHeading('第一百二十三章 初入'), 'Chương 123: 初入');
      expect(CjkUtils.normalizeChapterHeading('第十二回 决战'), 'Hồi 12: 决战');
    });

    test('normalizePunctuation chuẩn hoá dấu câu Trung sang Việt', () {
      expect(CjkUtils.normalizePunctuation('你好，道友！“请留步”。'), '你好, 道友! "请留步".');
    });
  });

  group('CompactPhraseDict', () {
    test('fromMap và lookup hoạt động với cụm dài và Unicode Extension B', () {
      final dict = CompactPhraseDict.fromMap({
        '修仙': 'tu tiên',
        '修仙界': 'tu tiên giới',
        '𰶎': 'sáp',
      });
      expect(dict.entryCount, 3);
      expect(dict.lookup('修仙'), 'tu tiên');
      expect(dict.lookup('修仙界'), 'tu tiên giới');
      expect(dict.lookup('𰶎'), 'sáp');
      expect(dict.lookup('不存在'), isNull);
      expect(dict.maxRuneLenForFirstUnit('修'.codeUnitAt(0)), 3);
    });

    test(
      'compileToSortedFile & loadFromSortedFile đọc đúng nghĩa đầu',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('vp_dict_test_');
        addTearDown(() => tmpDir.delete(recursive: true));
        final raw = File(p.join(tmpDir.path, 'VietPhrase.txt'));
        final sorted = File(p.join(tmpDir.path, 'vp.sorted'));
        await raw.writeAsString(
          '\uFEFF# comment\n'
          '金丹=Kim Đan/viên đan vàng\n'
          '金丹期=Kim Đan kỳ\n'
          '灵石=linh thạch\n',
        );
        final n = await CompactPhraseDict.compileToSortedFile(
          raw.path,
          sorted.path,
        );
        expect(n, 3);
        final loaded = await CompactPhraseDict.loadFromSortedFile(sorted.path);
        expect(loaded.lookup('金丹'), 'Kim Đan');
        expect(loaded.lookup('金丹期'), 'Kim Đan kỳ');
        expect(loaded.lookup('灵石'), 'linh thạch');
      },
    );
  });

  group('VietPhraseEngine', () {
    test(
      'ưu tiên storyNames > globalNames > VietPhrase > core > phienAm & đảo 的',
      () {
        final dict = DictManager(
          phienAmOverride: const {
            '韩': 'hàn',
            '立': 'lập',
            '是': 'là',
            '宗': 'tông',
            '门': 'môn',
            '长': 'trưởng',
            '老': 'lão',
            '剑': 'kiếm',
          },
          coreOverride: CompactPhraseDict.fromMap({
            '宗门': 'tông môn',
            '长老': 'trưởng lão',
            '飞剑': 'phi kiếm',
          }),
          vietPhraseOverride: CompactPhraseDict.fromMap({'韩立': 'Hàn Lập (VP)'}),
        );
        final engine = VietPhraseEngine(dict);
        final chapter = ChapterContent(
          url: 'https://cn.test/1',
          title: '第十二章 韩立的飞剑',
          paragraphs: const ['韩立是宗门的长老。'],
        );
        final out = engine.convertChapter(
          chapter,
          glossary: const [
            GlossaryEntry(
              source: '韩立',
              target: 'Hàn Lập',
              storyUrl: 'https://cn.test',
            ),
            GlossaryEntry(source: '韩立', target: 'Hàn Lập Chung'),
          ],
        );
        expect(out.title, 'Chương 12: Phi kiếm của Hàn Lập');
        expect(out.paragraphs.length, 1);
        expect(out.paragraphs.first, contains('Hàn Lập'));
        expect(out.paragraphs.first, contains('trưởng lão của tông môn'));
      },
    );

    test('parseNamesTxt và exportNamesTxt giữ đúng định dạng', () {
      final list = parseNamesTxt(
        '# header\n韩立=Hàn Lập/Hàn Lão Ma\n青云宗=Thanh Vân Tông\n',
        storyUrl: 'https://cn.test/book',
      );
      expect(list.length, 2);
      expect(list.first.target, 'Hàn Lập');
      expect(exportNamesTxt(list), '韩立=Hàn Lập\n青云宗=Thanh Vân Tông\n');
    });
  });
}
