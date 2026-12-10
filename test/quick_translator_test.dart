import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

    test('xử lý dấu ¦, lọc hư từ trước VietPhrase 1 chữ và bỏ "của" cuối câu', () {
      final parsed = CompactPhraseDict.fromText(
        '了=¦liễu¦rồi\n'
        '一上一下=lúc lên lúc xuống¦một trên một dưới\n',
      );
      expect(parsed.lookup('了'), '');
      expect(parsed.lookupAll('了'), ['liễu', 'rồi']);
      expect(parsed.lookup('一上一下'), 'lúc lên lúc xuống');
      expect(parsed.lookupAll('一上一下'), [
        'lúc lên lúc xuống',
        'một trên một dưới',
      ]);

      // Mô phỏng cache .sorted cũ vẫn còn raw `¦liễu¦rồi`.
      final legacyCache = CompactPhraseDict.fromMap(const {
        '了': '¦liễu¦rồi',
        '到': 'đến',
        '吗': 'sao',
        '着': 'trứ',
        '一定': 'nhất định',
        '能': 'có thể',
        '过': 'qua',
        '飞剑': 'phi kiếm',
        '韩立': 'Hàn Lập',
      });
      expect(legacyCache.lookup('了'), '');
      expect(legacyCache.lookupAll('了'), ['liễu', 'rồi']);

      final eng = VietPhraseEngine(
        DictManager(
          phienAmOverride: const {
            '到': 'đáo',
            '了': 'liễu',
            '吗': 'ma',
            '看': 'nhìn',
            '着': 'trứ',
            '的': 'đích',
          },
          coreOverride: CompactPhraseDict.empty,
          vietPhraseOverride: legacyCache,
        ),
      );

      final gotLine = eng.convertText('到了吗？', filterParticles: true);
      expect(gotLine, 'Đến sao?');
      expect(gotLine, isNot(contains('¦')));
      expect(gotLine, isNot(contains('liễu')));

      // Kể cả khi tắt lọc hư từ, `¦liễu¦rồi` có dấu dẫn đầu vẫn không ra chữ `liễu`.
      expect(eng.convertText('到了吗？', filterParticles: false), 'Đến sao?');

      // `着=trứ` trong VietPhrase 1 chữ phải bị lọc khi bật lọc hư từ.
      expect(eng.convertText('看着', filterParticles: true), 'Nhìn');

      // Chữ `的` cuối câu không có danh từ theo sau không được biến thành "của".
      expect(eng.convertText('一定能过的。'), 'Nhất định có thể qua.');
      // `A 的 B` vẫn đảo ngữ bình thường.
      expect(eng.convertText('韩立的飞剑'), 'Phi kiếm của Hàn Lập');
    });

    test(
      'decodeTextBytes & import hỗ trợ UTF-16 LE/BE BOM và UTF-8 BOM',
      () async {
        Uint16List utf16Units(String s) => Uint16List.fromList(s.codeUnits);

        Uint8List encodeUtf16LeBom(String s) {
          final units = utf16Units(s);
          final out = Uint8List(2 + units.length * 2);
          out[0] = 0xFF;
          out[1] = 0xFE;
          for (var i = 0; i < units.length; i++) {
            out[2 + i * 2] = units[i] & 0xFF;
            out[2 + i * 2 + 1] = (units[i] >> 8) & 0xFF;
          }
          return out;
        }

        Uint8List encodeUtf16BeBom(String s) {
          final units = utf16Units(s);
          final out = Uint8List(2 + units.length * 2);
          out[0] = 0xFE;
          out[1] = 0xFF;
          for (var i = 0; i < units.length; i++) {
            out[2 + i * 2] = (units[i] >> 8) & 0xFF;
            out[2 + i * 2 + 1] = units[i] & 0xFF;
          }
          return out;
        }

        final tmpDir = Directory.systemTemp.createTempSync('qt_utf16_test_');
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });

        const sample = '飞剑=phi kiếm\n到达=đến nơi\n';
        expect(
          CompactPhraseDict.decodeTextBytes(encodeUtf16LeBom(sample)),
          sample,
        );
        expect(
          CompactPhraseDict.decodeTextBytes(encodeUtf16BeBom(sample)),
          sample,
        );
        final utf8Bom = Uint8List.fromList([
          0xEF,
          0xBB,
          0xBF,
          ...utf8.encode(sample),
        ]);
        expect(CompactPhraseDict.decodeTextBytes(utf8Bom), sample);

        final vpSrc = File('${tmpDir.path}/vp_utf16le.txt');
        final vpOut = File('${tmpDir.path}/vp.sorted');
        vpSrc.writeAsBytesSync(encodeUtf16LeBom(sample));
        final count = await CompactPhraseDict.compileToSortedFile(
          vpSrc.path,
          vpOut.path,
        );
        expect(count, 2);
        final loaded = await CompactPhraseDict.loadFromSortedFile(vpOut.path);
        expect(loaded.lookup('飞剑'), 'phi kiếm');
        expect(loaded.lookup('到达'), 'đến nơi');

        final dm = DictManager(baseDirOverride: tmpDir.path);
        final lnSrc = File('${tmpDir.path}/luat_nhan_utf16.txt');
        lnSrc.writeAsBytesSync(encodeUtf16LeBom('在{0}面前=trước mặt {0}\n'));
        expect(await dm.importLuatNhanFile(lnSrc.path), 1);

        final paSrc = File('${tmpDir.path}/phien_am_utf16.txt');
        paSrc.writeAsBytesSync(encodeUtf16LeBom('飞=phi\n剑=kiếm\n'));
        expect(await dm.importPhienAmFile(paSrc.path), 2);
        expect(dm.phienAm['飞'], 'phi');
      },
    );

    test('PronounProfile (Cổ trang / Hiện đại / Tắt)', () {
      final dm = DictManager(
        phienAmOverride: const {
          '他': 'tha',
          '你': 'nhĩ',
          '这': 'giá',
          '很': 'ngận',
          '收': 'thâu',
          '门': 'môn',
          '祭': 'tế',
          '出': 'xuất',
          '飞': 'phi',
          '剑': 'kiếm',
        },
        pronounsOverride: CompactPhraseDict.fromText('你=ngươi\n他=hắn\n这=này\n'),
        communityNamesOverride: CompactPhraseDict.fromText(
          '青云宗=Thanh Vân Tông\n',
        ),
        vietPhraseOverride: CompactPhraseDict.fromText(
          '手机=di động\n'
          '事情=sự tình\n'
          '紧张=khẩn trương\n'
          '很=rất\n'
          '起来=lại\n'
          '祭出=tế ra\n'
          '飞剑=phi kiếm\n',
        ),
      );
      final eng = VietPhraseEngine(dm);

      final classicUrban = eng.convertText(
        '你把手机收起来，这事情很紧张',
        pronounProfile: PronounProfile.classic,
      );
      expect(classicUrban, contains('Ngươi'));
      expect(classicUrban, contains('di động'));
      expect(classicUrban, contains('sự tình'));
      expect(classicUrban, contains('khẩn trương'));

      final modernUrban = eng.convertText(
        '你把手机收起来，这事情很紧张',
        pronounProfile: PronounProfile.modern,
      );
      expect(modernUrban, startsWith('Bạn '));
      expect(modernUrban, contains('điện thoại'));
      expect(modernUrban, contains('chuyện'));
      expect(modernUrban, contains('lo lắng'));

      // Tắt xưng hô: không dùng Pronouns nhưng vẫn giữ Names cộng đồng.
      final offOut = eng.convertText(
        '他青云宗',
        pronounProfile: PronounProfile.off,
      );
      expect(offOut, 'Tha Thanh Vân Tông');

      expect(
        eng.convertText('他祭出飞剑', pronounProfile: PronounProfile.classic),
        'Hắn tế ra phi kiếm',
      );
      expect(
        eng.convertText('他祭出飞剑', pronounProfile: PronounProfile.modern),
        'Anh ấy tế ra phi kiếm',
      );
    });

    test(
      'Ngữ pháp cấu trúc (liên từ, 把, 比, 的 mở rộng) và giữ nguyên từ ghép',
      () {
        final eng = VietPhraseEngine(
          DictManager(
            phienAmOverride: const {
              '我': 'ngã',
              '他': 'tha',
              '不': 'bất',
              '强': 'mạnh',
              '走': 'đi',
              '看': 'nhìn',
              '去': 'đi',
              '门': 'cửa',
              '收': 'thu',
            },
            pronounsOverride: CompactPhraseDict.fromText('我=ta\n他=hắn\n'),
            vietPhraseOverride: CompactPhraseDict.fromText(
              '走=đi\n'
              '看=nhìn\n'
              '很强=rất mạnh\n'
              '不怕=không sợ\n'
              '如此=như thế\n'
              '下雨=trời mưa\n'
              '不去=không đi\n'
              '飞剑=phi kiếm\n'
              '祭出=tế ra\n'
              '起来=lại\n'
              '关上=đóng lại\n'
              '把握=nắm bắt\n'
              '机会=cơ hội\n'
              '非常=vô cùng\n'
              '强大=cường đại\n'
              '之前=trước đây\n'
              '厉害=lợi hại\n'
              '比赛=trận đấu\n'
              '开始=bắt đầu\n'
              '剑法=kiếm pháp\n'
              '韩立=Hàn Lập\n',
            ),
          ),
        );

        expect(eng.convertText('一边走一边看'), 'Vừa đi vừa nhìn');
        expect(
          eng.convertText('虽然他很强，但是我不怕'),
          'Tuy hắn rất mạnh, nhưng ta không sợ',
        );
        expect(
          eng.convertText('不仅如此，而且很强'),
          'Không chỉ như thế, mà còn rất mạnh',
        );
        expect(eng.convertText('因为下雨，所以不去'), 'Vì trời mưa, cho nên không đi');

        expect(eng.convertText('把飞剑祭出'), 'Tế ra phi kiếm');
        expect(
          eng.convertText('把手机收起来', pronounProfile: PronounProfile.modern),
          'Thu lại điện thoại',
        );
        expect(eng.convertText('把门关上'), 'Đóng lại cửa');
        expect(eng.convertText('把握机会'), 'Nắm bắt cơ hội');

        expect(eng.convertText('比韩立强大得多'), 'Cường đại hơn Hàn Lập nhiều');
        expect(eng.convertText('比之前厉害'), 'Lợi hại hơn trước đây');
        expect(eng.convertText('比他更强'), 'Càng mạnh hơn hắn');
        expect(eng.convertText('比赛开始'), 'Trận đấu bắt đầu');

        expect(eng.convertText('非常强大的剑法'), 'Kiếm pháp vô cùng cường đại');
        expect(eng.convertText('韩立的飞剑'), 'Phi kiếm của Hàn Lập');
      },
    );

    test(
      'mở rộng 将, 在...phương vị, X的时候, liên từ mới, tính từ 的 và khử lặp hư từ',
      () {
        final eng = VietPhraseEngine(
          DictManager(
            phienAmOverride: const {
              '他': 'tha',
              '说': 'nói',
              '话': 'lời',
              '在': 'tại',
              '意': 'ý',
            },
            pronounsOverride: CompactPhraseDict.fromText('他=hắn\n我=ta\n'),
            vietPhraseOverride: CompactPhraseDict.fromText(
              '不=không\n'
              '飞剑=phi kiếm\n'
              '祭出=tế ra\n'
              '将军=tướng quân\n'
              '房间=căn phòng\n'
              '山峰=đỉnh núi\n'
              '大殿=đại điện\n'
              '在意=để ý\n'
              '说话=nói chuyện\n'
              '黑色=màu đen\n'
              '长剑=trường kiếm\n'
              '很强=rất mạnh\n'
              '不怕=không sợ\n'
              '努力=nỗ lực\n'
              '成功=thành công\n'
              '敌人=kẻ địch\n'
              '朋友=bạn bè\n'
              '走=đi\n'
              '远=xa\n'
              '越来越=ngày càng\n'
              '强大=cường đại\n'
              '已经=đã\n'
              '离开=rời đi\n',
            ),
          ),
        );

        expect(eng.convertText('将飞剑祭出'), 'Tế ra phi kiếm');
        expect(eng.convertText('将军在房间里'), 'Tướng quân trong căn phòng');
        expect(eng.convertText('在山峰之上'), 'Trên đỉnh núi');
        expect(eng.convertText('在大殿之外'), 'Ngoài đại điện');
        expect(eng.convertText('他不在意'), 'Hắn không để ý');

        expect(eng.convertText('他说话的时候'), 'Khi hắn nói chuyện');
        expect(eng.convertText('在他说话的时候'), 'Khi hắn nói chuyện');

        expect(eng.convertText('虽然很强，但不怕'), 'Tuy rất mạnh, nhưng không sợ');
        expect(eng.convertText('只要努力，就成功'), 'Chỉ cần nỗ lực, thì thành công');
        expect(eng.convertText('只有努力，才成功'), 'Chỉ có nỗ lực, mới thành công');
        expect(
          eng.convertText('不是敌人，而是朋友'),
          'Không phải kẻ địch, mà là bạn bè',
        );
        expect(eng.convertText('越走越远'), 'Càng đi càng xa');
        expect(eng.convertText('越来越强大'), 'Ngày càng cường đại');

        expect(eng.convertText('黑色的长剑'), 'Trường kiếm màu đen');
        expect(eng.convertText('已经已经离开'), 'Đã rời đi');
      },
    );

    test('cải thiện ngữ pháp nâng cao: 对/向/朝, 连...都, 从...到, 如果...就, 除了...之外, 的 nhiều tầng và từ vựng hiện đại', () {
      final eng = VietPhraseEngine(
        DictManager(
          phienAmOverride: const {
            '他': 'tha',
            '我': 'ngã',
            '你': 'nhĩ',
            '对': 'đối',
            '向': 'hướng',
            '朝': 'triều',
            '连': 'liên',
            '从': 'tòng',
            '到': 'đáo',
            '很': 'ngận',
          },
          pronounsOverride: CompactPhraseDict.fromText(
            '他=hắn\n我=ta\n你=ngươi\n',
          ),
          vietPhraseOverride: CompactPhraseDict.fromText(
            '微笑=mỉm cười\n'
            '冲去=lao tới\n'
            '挥手=vẫy tay\n'
            '对手=đối thủ\n'
            '方向=phương hướng\n'
            '连忙=vội vàng\n'
            '从来=từ trước tới nay\n'
            '害怕=sợ hãi\n'
            '山脚=chân núi\n'
            '山顶=đỉnh núi\n'
            '失败=thất bại\n'
            '离开=rời đi\n'
            '没人=không ai\n'
            '知道=biết\n'
            '极其=cực kỳ\n'
            '强大=cường đại\n'
            '剑气=kiếm khí\n'
            '蓝色=màu xanh\n'
            '长剑=trường kiếm\n'
            '取出=lấy ra\n',
          ),
        ),
      );

      expect(
        eng.convertText('他对韩立微笑了', storyNames: const {'韩立': 'Hàn Lập'}),
        'Hắn mỉm cười với Hàn Lập',
      );
      expect(
        eng.convertText('他向韩立冲去', storyNames: const {'韩立': 'Hàn Lập'}),
        'Hắn lao tới về phía Hàn Lập',
      );
      // Không phá từ ghép bắt đầu bằng 对/向/连/从.
      expect(
        eng.convertText('对手方向连忙从来'),
        'Đối thủ phương hướng vội vàng từ trước tới nay',
      );
      expect(
        eng.convertText('连韩立都害怕', storyNames: const {'韩立': 'Hàn Lập'}),
        'Ngay cả Hàn Lập cũng sợ hãi',
      );
      expect(eng.convertText('从山脚到山顶'), 'Từ chân núi đến đỉnh núi');
      expect(eng.convertText('如果失败，就离开'), 'Nếu thất bại, thì rời đi');
      expect(eng.convertText('除了他之外，没人知道'), 'Ngoài hắn ra, không ai biết');
      // Chuỗi modifier 2 tầng trước `的`.
      expect(eng.convertText('极其强大的剑气'), 'Kiếm khí cực kỳ cường đại');
      // Câu chữ 把 có 2 tầng `的`.
      expect(
        eng.convertText('把韩立的蓝色的长剑取出', storyNames: const {'韩立': 'Hàn Lập'}),
        'Lấy ra trường kiếm màu xanh của Hàn Lập',
      );
      // Từ vựng hiện đại mở rộng.
      expect(
        eng.convertText('我坐地铁去酒店喝奶茶', pronounProfile: PronounProfile.modern),
        contains('tàu điện ngầm'),
      );
      expect(
        eng.convertText('我坐地铁去酒店喝奶茶', pronounProfile: PronounProfile.modern),
        contains('khách sạn'),
      );
      expect(
        eng.convertText('我坐地铁去酒店喝奶茶', pronounProfile: PronounProfile.modern),
        contains('trà sữa'),
      );
      // Chuyển Phồn thể -> Giản thể trước khi khớp từ điển VietPhrase & Glossary.
      expect(
        eng.convertText('他對韓立微笑了', storyNames: const {'韩立': 'Hàn Lập'}),
        'Hắn mỉm cười với Hàn Lập',
      );
      expect(eng.convertText('連失敗都害怕'), 'Ngay cả thất bại cũng sợ hãi');
    });
  });
}
