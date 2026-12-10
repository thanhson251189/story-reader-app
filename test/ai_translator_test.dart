import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/translate/ai_translator.dart';
import 'package:story_reader/translate/glossary.dart';
import 'package:story_reader/translate/vietphrase_engine.dart';

void main() {
  test('Gemini request dùng header x-goog-api-key, không lộ key ở URL, chèn đúng Glossary', () async {
    late Uri capturedUri;
    late Map<String, String> capturedHeaders;
    late Map<String, dynamic> capturedBody;

    final client = MockClient((req) async {
      capturedUri = req.url;
      capturedHeaders = req.headers;
      capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {
                    'text':
                        '<<<TITLE>>> Chương 1: Khởi đầu\n'
                        '<<<P0>>> Hàn Lập bước vào Thanh Vân Tông.\n'
                        '<<<P1>>> Linh khí nơi đây rất đậm đặc.',
                  },
                ],
              },
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final translator = AiTranslator(client: client);
    final raw = ChapterContent(
      url: 'https://cn.test/1',
      title: '第1章 初入',
      paragraphs: const ['韩立步入青云宗。', '这里的灵气非常浓郁。'],
      nextUrl: 'https://cn.test/2',
    );

    final out = await translator.translateChapter(
      raw,
      config: const AiConfig(
        provider: AiProvider.gemini,
        apiKey: 'SECRET_GEMINI_KEY',
        model: 'gemini-2.5-flash',
      ),
      glossary: const [
        GlossaryEntry(source: '韩立', target: 'Hàn Lập'),
        GlossaryEntry(source: '青云宗', target: 'Thanh Vân Tông'),
        GlossaryEntry(source: '不存在的人物', target: 'Không xuất hiện'),
      ],
    );

    expect(capturedUri.toString(), isNot(contains('SECRET_GEMINI_KEY')));
    expect(capturedHeaders['x-goog-api-key'], 'SECRET_GEMINI_KEY');
    final sysText =
        ((capturedBody['system_instruction'] as Map)['parts'] as List)
                .first['text']
            as String;
    expect(sysText, contains('韩立 -> Hàn Lập'));
    expect(sysText, contains('青云宗 -> Thanh Vân Tông'));
    expect(sysText, isNot(contains('不存在的人物')));

    final safety = capturedBody['safetySettings'] as List;
    expect(
      safety.every((s) => (s as Map)['threshold'] == 'BLOCK_NONE'),
      isTrue,
    );

    expect(out.title, 'Chương 1: Khởi đầu');
    expect(out.paragraphs, [
      'Hàn Lập bước vào Thanh Vân Tông.',
      'Linh khí nơi đây rất đậm đặc.',
    ]);
    expect(out.nextUrl, 'https://cn.test/2');
  });

  test('DeepSeek / OpenAI-compatible gọi /chat/completions và fallback khi thiếu marker', () async {
    late Uri capturedUri;
    late Map<String, String> capturedHeaders;

    final client = MockClient((req) async {
      capturedUri = req.url;
      capturedHeaders = req.headers;
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content':
                      'Chương 2: Quyết chiến\nĐoạn một dịch.\nĐoạn hai dịch.',
                },
              },
            ],
          }),
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final translator = AiTranslator(client: client);
    final out = await translator.translateChapter(
      ChapterContent(
        url: 'https://cn.test/2',
        title: '第2章 决战',
        paragraphs: const ['第一段。', '第二段。'],
      ),
      config: const AiConfig(
        provider: AiProvider.deepseek,
        apiKey: 'SECRET_DS_KEY',
        baseUrl: 'https://api.deepseek.com/v1',
        model: 'deepseek-chat',
      ),
    );

    expect(
      capturedUri.toString(),
      'https://api.deepseek.com/v1/chat/completions',
    );
    expect(capturedHeaders['Authorization'], 'Bearer SECRET_DS_KEY');
    expect(out.title, 'Chương 2: Quyết chiến');
    expect(out.paragraphs, ['Đoạn một dịch.', 'Đoạn hai dịch.']);
  });

  test(
    'lỗi 401/429 không làm lộ API key và extractGlossary parse JSON',
    () async {
      final errClient = MockClient(
        (req) async =>
            http.Response('{"error":{"message":"Invalid key"}}', 401),
      );
      final errTranslator = AiTranslator(client: errClient);
      await expectLater(
        () => errTranslator.testConnection(
          const AiConfig(
            provider: AiProvider.gemini,
            apiKey: 'MY_SUPER_SECRET_123',
            model: 'gemini-2.5-flash',
          ),
        ),
        throwsA(
          isA<TranslationException>().having(
            (e) => e.message,
            'message',
            allOf(contains('401'), isNot(contains('MY_SUPER_SECRET_123'))),
          ),
        ),
      );

      final glossClient = MockClient(
        (req) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content': '```json\n[{"source":"韩立","target":"Hàn Lập"},{"source":"七玄门","target":"Thất Huyền Môn"}]\n```',
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final glossTranslator = AiTranslator(client: glossClient);
      final extracted = await glossTranslator.extractGlossary(
        ChapterContent(
          url: 'https://cn.test/1',
          title: '第1章',
          paragraphs: const ['韩立加入七玄门。'],
        ),
        config: const AiConfig(
          provider: AiProvider.deepseek,
          apiKey: 'KEY',
          model: 'deepseek-chat',
        ),
        storyUrl: 'https://cn.test',
      );
      expect(extracted.length, 2);
      expect(extracted.first.source, '韩立');
      expect(extracted.first.target, 'Hàn Lập');
      expect(extracted.first.storyUrl, 'https://cn.test');
    },
  );

  test('truyền ngữ cảnh giữa các batch, prevChapterContext và PronounProfile', () async {
    final capturedPrompts = <String>[];
    var callIdx = 0;
    final client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final sys =
          ((body['system_instruction'] as Map)['parts'] as List).first['text']
              as String;
      final usr =
          (((body['contents'] as List).first as Map)['parts'] as List)
                  .first['text']
              as String;
      capturedPrompts.add('$sys\n---\n$usr');
      callIdx++;
      final text = callIdx == 1
          ? '<<<TITLE>>> Chương 2: Hành trình\n<<<P0>>> Hàn Lập bước ra khỏi sơn động.'
          : '<<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>\nlặp lại\n<<<END_CONTEXT>>>\n<<<P1>>> Hắn ngẩng đầu nhìn trời.';
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': text},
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

    final translator = AiTranslator(client: client);
    final longP0 = List.filled(2500, '韩').join();
    final longP1 = List.filled(2500, '立').join();
    final out = await translator.translateChapter(
      ChapterContent(
        url: 'https://cn.test/2',
        title: '第2章',
        paragraphs: [longP0, longP1],
      ),
      config: const AiConfig(
        provider: AiProvider.gemini,
        apiKey: 'KEY',
        model: 'gemini-2.5-flash',
      ),
      pronounProfile: PronounProfile.modern,
      prevChapterContext: 'Trước đó, Hàn Lập đã rời khỏi Thanh Vân Tông.',
    );

    expect(capturedPrompts.length, 2);
    expect(capturedPrompts[0], contains('tôi / bạn / cậu'));
    expect(capturedPrompts[0], contains('<<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>'));
    expect(capturedPrompts[0], contains('rời khỏi Thanh Vân Tông'));
    expect(capturedPrompts[1], contains('Hàn Lập bước ra khỏi sơn động.'));
    expect(out.paragraphs[0], 'Hàn Lập bước ra khỏi sơn động.');
    expect(out.paragraphs[1], 'Hắn ngẩng đầu nhìn trời.');
  });

  test(
    'tự động retry đoạn sót chữ Hán và ném lỗi nếu >50% đoạn vẫn lỗi sau retry',
    () async {
      // Trường hợp 1: retry vá thành công đoạn P1 bị sót chữ Hán.
      var reqCount = 0;
      final retryOkClient = MockClient((req) async {
        reqCount++;
        final reply = reqCount == 1
            ? '<<<TITLE>>> Chương 1\n<<<P0>>> Đoạn một hoàn chỉnh.\n<<<P1>>> 韩立继续修炼'
            : '<<<P1>>> Hàn Lập tiếp tục tu luyện.';
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': reply},
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final trOk = AiTranslator(client: retryOkClient);
      final okOut = await trOk.translateChapter(
        ChapterContent(
          url: 'https://cn.test/1',
          title: '第1章',
          paragraphs: const ['第一段。', '韩立继续修炼。'],
        ),
        config: const AiConfig(
          provider: AiProvider.deepseek,
          apiKey: 'KEY',
          model: 'deepseek-chat',
        ),
      );
      expect(reqCount, 2);
      expect(okOut.paragraphs[1], 'Hàn Lập tiếp tục tu luyện.');

      // Trường hợp 2: >50% đoạn vẫn sót chữ Hán sau retry -> ném TranslationException.
      final failClient = MockClient((req) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'choices': [
                {
                  'message': {
                    'content':
                        '<<<TITLE>>> Chương 1\n'
                        '<<<P0>>> Đoạn một.\n'
                        '<<<P1>>> 韩立不说话\n'
                        '<<<P2>>> 青云宗弟子\n'
                        '<<<P3>>> 天地灵气浓郁',
                  },
                },
              ],
            }),
          ),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final trFail = AiTranslator(client: failClient);
      await expectLater(
        () => trFail.translateChapter(
          ChapterContent(
            url: 'https://cn.test/1',
            title: '第1章',
            paragraphs: const ['第一段。', '第二段。', '第三段。', '第四段。'],
          ),
          config: const AiConfig(
            provider: AiProvider.deepseek,
            apiKey: 'KEY',
            model: 'deepseek-chat',
          ),
        ),
        throwsA(isA<TranslationException>()),
      );
    },
  );

  test('retry kẹp ngữ cảnh lân cận, phát hiện đoạn bị tóm tắt ngắn bất thường và vá tiêu đề sót chữ Hán', () async {
    final capturedUserPrompts = <String>[];
    var callCount = 0;
    final client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final msgs = body['messages'] as List;
      capturedUserPrompts.add((msgs[1] as Map)['content'] as String);
      callCount++;
      final reply = switch (callCount) {
        // Lượt 1: P1 (30 chữ Hán) bị tóm tắt còn "Ngắn.", TITLE còn sót chữ Hán.
        1 =>
          '<<<TITLE>>> Chương 1: 剑指苍穹\n'
              '<<<P0>>> Hàn Lập bước vào đại điện.\n'
              '<<<P1>>> Ngắn.\n'
              '<<<P2>>> Trưởng lão khẽ gật đầu.',
        // Lượt 2: retry P1 có kèm ngữ cảnh P0/P2.
        2 => '<<<P1>>> Hắn vận chuyển toàn thân linh lực, kiếm khí bùng phát khắp đại điện khiến mọi người kinh hãi.',
        // Lượt 3: retry tiêu đề còn sót chữ Hán.
        _ => '<<<TITLE>>> Chương 1: Kiếm chỉ thương khung',
      };
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'choices': [
              {
                'message': {'content': reply},
              },
            ],
          }),
        ),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });

    final translator = AiTranslator(client: client);
    final longP1 = List.filled(40, '剑').join();
    final out = await translator.translateChapter(
      ChapterContent(
        url: 'https://cn.test/1',
        title: '第1章 剑指苍穹',
        paragraphs: ['韩立步入大殿。', longP1, '长老微微点头。'],
      ),
      config: const AiConfig(
        provider: AiProvider.deepseek,
        apiKey: 'KEY',
        model: 'deepseek-chat',
      ),
    );

    expect(callCount, 3);
    // Lượt retry P1 phải chứa ngữ cảnh lân cận P0 & P2.
    expect(
      capturedUserPrompts[1],
      contains('<<<CONTEXT_ONLY_DO_NOT_TRANSLATE>>>'),
    );
    expect(capturedUserPrompts[1], contains('Hàn Lập bước vào đại điện.'));
    expect(capturedUserPrompts[1], contains('Trưởng lão khẽ gật đầu.'));
    expect(out.paragraphs[1], contains('kiếm khí bùng phát'));
    expect(out.title, 'Chương 1: Kiếm chỉ thương khung');
  });
}
