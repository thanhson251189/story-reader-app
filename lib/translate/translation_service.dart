import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/models.dart';
import '../data/app_db.dart';
import 'ai_translator.dart';
import 'cjk_utils.dart';
import 'dict_manager.dart';
import 'glossary.dart';
import 'vietphrase_engine.dart';

enum TranslationMode { off, convert, ai, hybrid }

class TranslationSettings {
  final bool autoChinese;
  final TranslationMode defaultMode;
  final bool bilingual;
  final bool invertDe;
  final bool useLuatNhan;
  final bool filterParticles;
  final AiConfig aiConfig;

  const TranslationSettings({
    required this.autoChinese,
    required this.defaultMode,
    required this.bilingual,
    required this.invertDe,
    required this.useLuatNhan,
    required this.filterParticles,
    required this.aiConfig,
  });
}

class TranslationResult {
  final ChapterContent chapter;

  /// `'none'` | `'convert'` | `'ai'`
  final String engineUsed;
  final String? aiModel;
  final bool aiPending;
  final bool isChineseSource;

  const TranslationResult({
    required this.chapter,
    required this.engineUsed,
    this.aiModel,
    this.aiPending = false,
    this.isChineseSource = false,
  });
}

/// Điều phối dịch Hybrid (Convert Offline tức thì + AI LLM mượt + Cache + Prefetch + TTS).
class TranslationService {
  static const keyAutoChinese = 'translateAutoChinese';
  static const keyDefaultMode = 'translateDefaultMode';
  static const keyBilingual = 'translateBilingual';
  static const keyInvertDe = 'translateInvertDe';
  static const keyUseLuatNhan = 'translateUseLuatNhan';
  static const keyFilterParticles = 'translateFilterParticles';
  static const keyProvider = 'translateProvider';
  static const keyApiGemini = 'translateApiKeyGemini';
  static const keyApiDeepSeek = 'translateApiKeyDeepSeek';
  static const keyApiOpenAi = 'translateApiKeyOpenAi';
  static const keyBaseUrlOpenAi = 'translateBaseUrlOpenAi';
  static const keyModelGemini = 'translateModelGemini';
  static const keyModelDeepSeek = 'translateModelDeepSeek';
  static const keyModelOpenAi = 'translateModelOpenAi';
  static const keyStyle = 'translateStyle';
  static const keyCustomPrompt = 'translateCustomPrompt';

  static String storyModeKey(String storyUrl) =>
      'trMode:${normalizeChapterUrl(storyUrl)}';

  final AppDb db;
  final DictManager dict;
  late final VietPhraseEngine converter;
  final AiTranslator ai;

  final Map<String, Future<ChapterContent>> _inFlight = {};

  TranslationService({required this.db, DictManager? dict, AiTranslator? ai})
    : dict = dict ?? DictManager(),
      ai = ai ?? AiTranslator() {
    converter = VietPhraseEngine(this.dict);
  }

  static TranslationMode parseMode(String? raw) => switch (raw) {
    'off' => TranslationMode.off,
    'convert' => TranslationMode.convert,
    'ai' => TranslationMode.ai,
    'hybrid' => TranslationMode.hybrid,
    _ => TranslationMode.hybrid,
  };

  static String modeKey(TranslationMode m) => switch (m) {
    TranslationMode.off => 'off',
    TranslationMode.convert => 'convert',
    TranslationMode.ai => 'ai',
    TranslationMode.hybrid => 'hybrid',
  };

  static String modeLabel(TranslationMode m) => switch (m) {
    TranslationMode.off => 'Tắt (Gốc)',
    TranslationMode.convert => 'Convert Offline',
    TranslationMode.ai => 'AI Dịch',
    TranslationMode.hybrid => 'Hybrid (Convert + AI)',
  };

  static AiProvider parseProvider(String? raw) => switch (raw) {
    'deepseek' => AiProvider.deepseek,
    'openai' => AiProvider.openaiCompatible,
    _ => AiProvider.gemini,
  };

  static String providerKey(AiProvider p) => switch (p) {
    AiProvider.gemini => 'gemini',
    AiProvider.deepseek => 'deepseek',
    AiProvider.openaiCompatible => 'openai',
  };

  static TranslateStyle parseStyle(String? raw) => switch (raw) {
    'wuxia' => TranslateStyle.wuxia,
    'modern' => TranslateStyle.modern,
    'custom' => TranslateStyle.custom,
    _ => TranslateStyle.xianxia,
  };

  static String styleKey(TranslateStyle s) => switch (s) {
    TranslateStyle.xianxia => 'xianxia',
    TranslateStyle.wuxia => 'wuxia',
    TranslateStyle.modern => 'modern',
    TranslateStyle.custom => 'custom',
  };

  Future<TranslationSettings> loadSettings() async {
    final auto = (await db.getSetting(keyAutoChinese) ?? '1') == '1';
    final defaultMode = parseMode(await db.getSetting(keyDefaultMode));
    final bilingual = (await db.getSetting(keyBilingual) ?? '0') == '1';
    final invertDe = (await db.getSetting(keyInvertDe) ?? '1') == '1';
    final useLuatNhan = (await db.getSetting(keyUseLuatNhan) ?? '1') == '1';
    final filterParticles =
        (await db.getSetting(keyFilterParticles) ?? '1') == '1';
    final provider = parseProvider(await db.getSetting(keyProvider));
    final style = parseStyle(await db.getSetting(keyStyle));
    final customPrompt = await db.getSetting(keyCustomPrompt) ?? '';

    final apiKey = switch (provider) {
      AiProvider.gemini => await db.getSetting(keyApiGemini) ?? '',
      AiProvider.deepseek => await db.getSetting(keyApiDeepSeek) ?? '',
      AiProvider.openaiCompatible => await db.getSetting(keyApiOpenAi) ?? '',
    };
    final model = switch (provider) {
      AiProvider.gemini => _nonEmptyOr(
        await db.getSetting(keyModelGemini),
        AiConfig.defaultModel(provider),
      ),
      AiProvider.deepseek => _nonEmptyOr(
        await db.getSetting(keyModelDeepSeek),
        AiConfig.defaultModel(provider),
      ),
      AiProvider.openaiCompatible => _nonEmptyOr(
        await db.getSetting(keyModelOpenAi),
        AiConfig.defaultModel(provider),
      ),
    };
    final baseUrl = provider == AiProvider.openaiCompatible
        ? _nonEmptyOr(
            await db.getSetting(keyBaseUrlOpenAi),
            AiConfig.defaultBaseUrl(provider),
          )
        : AiConfig.defaultBaseUrl(provider);

    return TranslationSettings(
      autoChinese: auto,
      defaultMode: defaultMode,
      bilingual: bilingual,
      invertDe: invertDe,
      useLuatNhan: useLuatNhan,
      filterParticles: filterParticles,
      aiConfig: AiConfig(
        provider: provider,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        style: style,
        customPrompt: customPrompt,
      ),
    );
  }

  static String _nonEmptyOr(String? v, String fallback) =>
      (v != null && v.trim().isNotEmpty) ? v.trim() : fallback;

  Future<TranslationMode?> getStoryModeOverride(String storyUrl) async {
    final raw = await db.getSetting(storyModeKey(storyUrl));
    if (raw == null || raw.isEmpty) return null;
    return parseMode(raw);
  }

  Future<void> setStoryModeOverride(String storyUrl, TranslationMode? mode) =>
      db.setSetting(storyModeKey(storyUrl), mode == null ? '' : modeKey(mode));

  /// Xác định chế độ dịch thực tế áp dụng cho chương [raw] thuộc [storyUrl].
  Future<({TranslationMode mode, bool isChinese, TranslationSettings settings})>
  resolveMode(ChapterContent raw, {required String storyUrl}) async {
    final settings = await loadSettings();
    final isCn = CjkUtils.isChineseChapter(raw);
    final override = await getStoryModeOverride(storyUrl);
    if (override != null) {
      return (mode: override, isChinese: isCn, settings: settings);
    }
    if (!settings.autoChinese || !isCn) {
      return (mode: TranslationMode.off, isChinese: isCn, settings: settings);
    }
    return (mode: settings.defaultMode, isChinese: isCn, settings: settings);
  }

  /// Dịch phục vụ màn đọc: không chặn UI. Nếu chọn AI/Hybrid mà chưa có cache AI
  /// thì trả ngay bản Convert offline kèm `aiPending: true` để caller chạy AI ngầm.
  Future<TranslationResult> translateForReader(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    final resolved = await resolveMode(raw, storyUrl: storyUrl);
    final mode = resolved.mode;
    if (mode == TranslationMode.off) {
      return TranslationResult(
        chapter: raw,
        engineUsed: 'none',
        isChineseSource: resolved.isChinese,
      );
    }

    if (mode == TranslationMode.ai || mode == TranslationMode.hybrid) {
      final cachedAi = await db.getCachedTranslation(raw.url, engine: 'ai');
      if (cachedAi != null) {
        return TranslationResult(
          chapter: ChapterContent(
            url: raw.url,
            title: cachedAi.title,
            paragraphs: cachedAi.paragraphs,
            nextUrl: raw.nextUrl,
            prevUrl: raw.prevUrl,
          ),
          engineUsed: 'ai',
          aiModel: cachedAi.model,
          isChineseSource: resolved.isChinese,
        );
      }
    }

    await dict.ensureLoaded();
    final glossary = await db.getGlossary(storyUrl: storyUrl);
    final converted = converter.convertChapter(
      raw,
      glossary: glossary,
      invertDe: resolved.settings.invertDe,
      useLuatNhan: resolved.settings.useLuatNhan,
      filterParticles: resolved.settings.filterParticles,
    );
    final wantAi =
        (mode == TranslationMode.ai || mode == TranslationMode.hybrid) &&
        resolved.settings.aiConfig.hasKey;

    return TranslationResult(
      chapter: converted,
      engineUsed: 'convert',
      aiPending: wantAi,
      isChineseSource: resolved.isChinese,
    );
  }

  /// Chạy AI dịch chương (có dedupe theo `norm_url` và lưu cache `chapter_translations`).
  Future<ChapterContent> translateWithAi(
    ChapterContent raw, {
    required String storyUrl,
    bool force = false,
  }) async {
    if (!force) {
      final cached = await db.getCachedTranslation(raw.url, engine: 'ai');
      if (cached != null) {
        return ChapterContent(
          url: raw.url,
          title: cached.title,
          paragraphs: cached.paragraphs,
          nextUrl: raw.nextUrl,
          prevUrl: raw.prevUrl,
        );
      }
    }
    final key = normalizeChapterUrl(raw.url);
    final existing = _inFlight[key];
    if (!force && existing != null) return existing;

    final fut = _runAiTranslation(raw, storyUrl: storyUrl);
    _inFlight[key] = fut;
    try {
      return await fut;
    } finally {
      if (_inFlight[key] == fut) _inFlight.remove(key);
    }
  }

  Future<ChapterContent> _runAiTranslation(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    final settings = await loadSettings();
    final glossary = await db.getGlossary(storyUrl: storyUrl);
    final translated = await ai.translateChapter(
      raw,
      config: settings.aiConfig,
      glossary: glossary,
    );
    await db.saveTranslation(
      raw.url,
      engine: 'ai',
      title: translated.title,
      paragraphs: translated.paragraphs,
      model: settings.aiConfig.model,
    );
    return translated;
  }

  /// Dịch cho TTS: nếu là AI/Hybrid và có key thì chờ bản AI (thường đã sẵn nhờ
  /// prefetch); nếu lỗi mạng/timeout/quota thì tự fallback sang Convert offline
  /// để người dùng nghe liên tục không bị đứt.
  Future<ChapterContent> translateForTts(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    final resolved = await resolveMode(raw, storyUrl: storyUrl);
    final mode = resolved.mode;
    if (mode == TranslationMode.off) return raw;

    if ((mode == TranslationMode.ai || mode == TranslationMode.hybrid) &&
        resolved.settings.aiConfig.hasKey) {
      try {
        return await translateWithAi(raw, storyUrl: storyUrl);
      } catch (e) {
        debugPrint('AI dịch TTS lỗi, dùng Convert dự phòng: $e');
      }
    }

    await dict.ensureLoaded();
    final glossary = await db.getGlossary(storyUrl: storyUrl);
    return converter.convertChapter(
      raw,
      glossary: glossary,
      invertDe: resolved.settings.invertDe,
      useLuatNhan: resolved.settings.useLuatNhan,
      filterParticles: resolved.settings.filterParticles,
    );
  }

  /// Dịch đón đầu trong nền khi prefetch hoặc tải truyện. Bỏ qua nhẹ nếu lỗi.
  Future<void> prefetchAiIfNeeded(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    try {
      final resolved = await resolveMode(raw, storyUrl: storyUrl);
      if (resolved.mode != TranslationMode.ai &&
          resolved.mode != TranslationMode.hybrid) {
        return;
      }
      if (!resolved.settings.aiConfig.hasKey) return;
      final cached = await db.getCachedTranslation(raw.url, engine: 'ai');
      if (cached != null) return;
      await translateWithAi(raw, storyUrl: storyUrl);
    } catch (e) {
      debugPrint('Prefetch dịch AI bỏ qua ${raw.url}: $e');
    }
  }

  /// Convert nhanh tiêu đề chương (offline) cho Mục lục.
  Future<String> convertTitleIfNeeded(
    String title, {
    required String storyUrl,
    List<GlossaryEntry>? glossaryCache,
  }) async {
    if (!CjkUtils.isChineseShort(title)) return title;
    final override = await getStoryModeOverride(storyUrl);
    if (override == TranslationMode.off) return title;
    if (override == null) {
      final auto = (await db.getSetting(keyAutoChinese) ?? '1') == '1';
      final defMode = parseMode(await db.getSetting(keyDefaultMode));
      if (!auto || defMode == TranslationMode.off) return title;
    }
    await dict.ensureLoaded();
    final glossary = glossaryCache ?? await db.getGlossary(storyUrl: storyUrl);
    final storyNames = <String, String>{};
    final globalNames = <String, String>{};
    for (final g in glossary) {
      if (g.isGlobal) {
        globalNames[g.source] = g.target;
      } else {
        storyNames[g.source] = g.target;
      }
    }
    final invertDe = (await db.getSetting(keyInvertDe) ?? '1') == '1';
    final useLuatNhan = (await db.getSetting(keyUseLuatNhan) ?? '1') == '1';
    final filterParticles =
        (await db.getSetting(keyFilterParticles) ?? '1') == '1';
    return converter.convertText(
      title,
      storyNames: storyNames,
      globalNames: globalNames,
      invertDe: invertDe,
      useLuatNhan: useLuatNhan,
      filterParticles: filterParticles,
      normalizeHeading: true,
    );
  }
}
