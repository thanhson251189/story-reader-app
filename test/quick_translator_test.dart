import 'package:flutter_test/flutter_test.dart';
import 'package:story_reader/translate/compact_phrase_dict.dart';
import 'package:story_reader/translate/dict_manager.dart';
import 'package:story_reader/translate/luat_nhan.dart';
import 'package:story_reader/translate/vietphrase_engine.dart';

void main() {
  group('CompactPhraseDict nhiều nghĩa (/)', () {
    test('lookup trả nghĩa đầu tiên, lookupAll trả đầy đủ các nghĩa', () {
      final dict = CompactPhraseDict.fromText(
        '# QT\n'
        '你们=các ngươi/các người/mọi người\n'
        '他=hắn/anh ta/y\n',
      );
      expect(dict.lookup('你们'), 'các ngươi');
      expect(dict.lookupAll('你们'), ['các ngươi', 'các người', 'mọi người']);
      expect(dict.lookup('他'), 'hắn');
      expect(dict.lookupAll('他'), ['hắn', 'anh ta', 'y']);
      expect(dict.lookupAll('不存在'), isEmpty);
    });
  });

  group('LuatNhanEngine & VietPhraseEngine chuẩn QuickTranslator', () {
    DictManager qtDict() => DictManager(
      phienAmOverride: const {
        '韩': 'hàn',
        '立': 'lập',
        '走': 'tẩu',
        '了': 'liễu',
        '着': 'trứ',
        '看': 'khán',
        '道': 'đạo',
        '友': 'hữu',
      },
      pronounsOverride: CompactPhraseDict.fromText(
        '他=hắn\n你们=các ngươi/các bạn\n',
      ),
      communityNamesOverride: CompactPhraseDict.fromText(
        '青云宗=Thanh Vân Tông\n',
      ),
      vietPhraseOverride: CompactPhraseDict.fromText(
        '道友=đạo hữu/bạn đạo\n走=đi\n看=nhìn\n',
      ),
      luatNhanOverride: LuatNhanEngine.parse(
        '在{0}的面前=trước mặt {0}\n'
        '对{0}说着=nói với {0}\n'
        '{0}大人={0} đại nhân\n'
        '{0}自己=chính {0}\n',
      ),
    );

    test('Luật Nhân khớp prefix+suffix và suffix sau Name/Pronoun', () {
      final engine = VietPhraseEngine(qtDict());
      expect(
        engine.convertText(
          '在韩立的面前，他自己对青云宗说着，韩立大人。',
          storyNames: const {'韩立': 'Hàn Lập'},
        ),
        'Trước mặt Hàn Lập, chính hắn nói với Thanh Vân Tông, Hàn Lập đại nhân.',
      );
    });

    test('Lọc hư từ thừa 了/着 khi bật filterParticles', () {
      final engine = VietPhraseEngine(qtDict());
      // Nếu 走 không có trong VietPhrase hoặc rơi về phienAm, 了 đứng sau sẽ bị lọc.
      final dictOnlyPa = DictManager(
        phienAmOverride: const {
          '走': 'tẩu',
          '了': 'liễu',
          '看': 'khán',
          '着': 'trứ',
        },
      );
      final eng2 = VietPhraseEngine(dictOnlyPa);
      expect(eng2.convertText('走了', filterParticles: true), 'Tẩu');
      expect(eng2.convertText('走了', filterParticles: false), 'Tẩu liễu');
      expect(engine.convertText('看着', filterParticles: true), 'Nhìn');
    });

    test('alternativeMeanings gộp và khử trùng nghĩa từ các lớp từ điển', () {
      final engine = VietPhraseEngine(qtDict());
      final alts = engine.alternativeMeanings(
        '道友',
        storyNames: const {'道友': 'Đạo hữu thân mến'},
      );
      expect(alts, ['Đạo hữu thân mến', 'đạo hữu', 'bạn đạo']);
      // Chú ý: khử trùng chính xác theo chuỗi (viết hoa khác nhau được giữ riêng).
    });
  });
}
