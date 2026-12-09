import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:story_reader/core/models.dart';
import 'package:story_reader/translate/ai_translator.dart';
import 'package:story_reader/translate/glossary.dart';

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
}
