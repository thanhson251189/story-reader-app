import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/errors.dart';
import '../core/models.dart';
import '../data/app_db.dart';
import 'ai_translator.dart';
import 'cjk_utils.dart';
import 'dict_manager.dart';
import 'glossary.dart';
import 'local_mt_models.dart';
import 'local_mt_translator.dart';
import 'rust_translate_backend.dart';
import 'translate_backend.dart';
import 'vietphrase_engine.dart';

enum TranslationMode { off, convert, localAi, ai, hybrid }

class TranslationSettings {
  final bool autoChinese;
  final TranslationMode defaultMode;
  final bool bilingual;
  final bool invertDe;
  final bool useLuatNhan;
  final bool filterParticles;
  final PronounProfile pronounProfile;
  final LocalMtModelId localMtModel;
  final int localMtBeamWidth;
  final int translateAheadCount;
  final AiConfig aiConfig;

  const TranslationSettings({
    required this.autoChinese,
    required this.defaultMode,
    required this.bilingual,
    required this.invertDe,
    required this.useLuatNhan,
    required this.filterParticles,
    this.pronounProfile = PronounProfile.classic,
    this.localMtModel = LocalMtModelId.moxhi30,
    this.localMtBeamWidth = TranslationService.defaultLocalMtBeamWidth,
    this.translateAheadCount = TranslationService.defaultTranslateAhead,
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
  static const keyPronounProfile = 'translatePronounProfile';
  static const keyLocalMtModel = 'translateLocalMtModel';
  static const keyLocalMtBeamWidth = 'translateLocalMtBeamWidth';
  static const defaultLocalMtBeamWidth = 3;
  static const keyTranslateAheadCount = 'translateAheadCount';
  static const defaultTranslateAhead = 3;
  static const maxTranslateAhead = 20;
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

  static String storyPronounKey(String storyUrl) =>
      'trPronoun:${normalizeChapterUrl(storyUrl)}';

  final AppDb db;
  final DictManager dict;
  final TranslateCoreBackend coreBackend;
  late final VietPhraseEngine converter;
  final AiTranslator ai;
  final LocalMtManager localMtManager;
  late final LocalMtTranslator localMt;

  final Map<String, Future<ChapterContent>> _inFlight = {};

  TranslationService({
    required this.db,
    DictManager? dict,
    TranslateCoreBackend? coreBackend,
    AiTranslator? ai,
    LocalMtManager? localMtManager,
    LocalMtTranslator? localMt,
  }) : dict = dict ?? DictManager(),
       coreBackend = coreBackend ?? RustTranslateBackend(),
       ai = ai ?? AiTranslator(),
       localMtManager = localMtManager ?? LocalMtManager() {
    converter = VietPhraseEngine(this.dict);
    this.localMt =
        localMt ??
        LocalMtTranslator(
          manager: this.localMtManager,
          coreBackend: this.coreBackend,
        );
  }

  static TranslationMode parseMode(String? raw) => switch (raw) {
    'off' => TranslationMode.off,
    'convert' => TranslationMode.convert,
    'local_ai' => TranslationMode.localAi,
    'ai' => TranslationMode.ai,
    'hybrid' => TranslationMode.hybrid,
    _ => TranslationMode.hybrid,
  };

  static String modeKey(TranslationMode m) => switch (m) {
    TranslationMode.off => 'off',
    TranslationMode.convert => 'convert',
    TranslationMode.localAi => 'local_ai',
    TranslationMode.ai => 'ai',
    TranslationMode.hybrid => 'hybrid',
  };

  static String modeLabel(TranslationMode m) => switch (m) {
    TranslationMode.off => 'Tắt (Giữ nguyên)',
    TranslationMode.convert => 'Dịch nhanh (Từ điển)',
    TranslationMode.localAi => 'AI trên máy',
    TranslationMode.ai => 'AI trực tuyến',
    TranslationMode.hybrid => 'Tự động (Nhanh + Mượt)',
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

  static PronounProfile parsePronounProfile(String? raw) => switch (raw) {
    'modern' => PronounProfile.modern,
    'off' => PronounProfile.off,
    _ => PronounProfile.classic,
  };

  static String pronounProfileKey(PronounProfile p) => switch (p) {
    PronounProfile.classic => 'classic',
    PronounProfile.modern => 'modern',
    PronounProfile.off => 'off',
  };

  static String pronounProfileLabel(PronounProfile p) => switch (p) {
    PronounProfile.classic => 'Cổ trang (ta/ngươi/hắn)',
    PronounProfile.modern => 'Hiện đại (tôi/bạn/anh ấy)',
    PronounProfile.off => 'Tắt (theo VietPhrase)',
  };

  Future<TranslationSettings> loadSettings() async {
    final auto = (await db.getSetting(keyAutoChinese) ?? '1') == '1';
    final defaultMode = parseMode(await db.getSetting(keyDefaultMode));
    final bilingual = (await db.getSetting(keyBilingual) ?? '0') == '1';
    final invertDe = (await db.getSetting(keyInvertDe) ?? '1') == '1';
    final useLuatNhan = (await db.getSetting(keyUseLuatNhan) ?? '1') == '1';
    final filterParticles =
        (await db.getSetting(keyFilterParticles) ?? '1') == '1';
    final pronounProfile = parsePronounProfile(
      await db.getSetting(keyPronounProfile),
    );
    final localMtModel = LocalMtPack.parseId(
      await db.getSetting(keyLocalMtModel),
    );
    final rawBeam = int.tryParse(
      await db.getSetting(keyLocalMtBeamWidth) ?? '',
    );
    final localMtBeamWidth = (rawBeam ?? defaultLocalMtBeamWidth).clamp(1, 4);
    final rawAhead = int.tryParse(
      await db.getSetting(keyTranslateAheadCount) ?? '',
    );
    final translateAheadCount = (rawAhead ?? defaultTranslateAhead).clamp(
      0,
      maxTranslateAhead,
    );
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
      pronounProfile: pronounProfile,
      localMtModel: localMtModel,
      localMtBeamWidth: localMtBeamWidth,
      translateAheadCount: translateAheadCount,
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

  Future<PronounProfile?> getStoryPronounOverride(String storyUrl) async {
    final raw = await db.getSetting(storyPronounKey(storyUrl));
    if (raw == null || raw.isEmpty) return null;
    return parsePronounProfile(raw);
  }

  Future<void> setStoryPronounOverride(
    String storyUrl,
    PronounProfile? profile,
  ) => db.setSetting(
    storyPronounKey(storyUrl),
    profile == null ? '' : pronounProfileKey(profile),
  );

  Future<PronounProfile> resolvePronounProfile(
    String storyUrl,
    TranslationSettings settings,
  ) async => await getStoryPronounOverride(storyUrl) ?? settings.pronounProfile;

  /// Trả về gói AI Offline (Moxhi / Hachimi) ưu tiên đã cài trên máy, hoặc null nếu chưa cài.
  Future<LocalMtPack?> resolveInstalledLocalPack(
    TranslationSettings settings,
  ) async {
    final preferred = LocalMtPack.byId(settings.localMtModel);
    if (await localMtManager.isInstalled(preferred)) return preferred;
    return localMtManager.firstInstalledPack();
  }

  /// Xác định backend nâng cao đích (`'ai'` | `'local_mt'`) cho chế độ hiện tại.
  Future<({String engine, String model, LocalMtPack? pack})?>
  resolvePreferredTarget(
    TranslationMode mode,
    TranslationSettings settings,
  ) async {
    switch (mode) {
      case TranslationMode.ai:
        if (!settings.aiConfig.hasKey) return null;
        return (engine: 'ai', model: settings.aiConfig.model, pack: null);
      case TranslationMode.localAi:
        final pack = await resolveInstalledLocalPack(settings);
        if (pack == null) return null;
        return (engine: 'local_mt', model: pack.id, pack: pack);
      case TranslationMode.hybrid:
        if (settings.aiConfig.hasKey) {
          return (engine: 'ai', model: settings.aiConfig.model, pack: null);
        }
        final pack = await resolveInstalledLocalPack(settings);
        if (pack == null) return null;
        return (engine: 'local_mt', model: pack.id, pack: pack);
      case TranslationMode.off:
      case TranslationMode.convert:
        return null;
    }
  }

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

  /// Dịch phục vụ màn đọc: không chặn UI. Nếu có cache AI Cloud / AI Offline khớp model
  /// thì trả ngay; chưa có thì trả bản Convert offline kèm `aiPending: true`.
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

    final target = await resolvePreferredTarget(mode, resolved.settings);
    if (target != null) {
      final cached = await db.getCachedTranslation(
        raw.url,
        engine: target.engine,
      );
      final cacheMatches =
          cached != null &&
          (target.engine != 'local_mt' || cached.model == target.model);
      if (cacheMatches) {
        return TranslationResult(
          chapter: ChapterContent(
            url: raw.url,
            title: cached.title,
            paragraphs: cached.paragraphs,
            nextUrl: raw.nextUrl,
            prevUrl: raw.prevUrl,
          ),
          engineUsed: target.engine,
          aiModel: cached.model ?? target.model,
          isChineseSource: resolved.isChinese,
        );
      }
    }

    final glossary = await db.getGlossary(storyUrl: storyUrl);
    final pronounProfile = await resolvePronounProfile(
      storyUrl,
      resolved.settings,
    );
    final converted = await coreBackend.translateChapter(
      raw,
      dict: dict,
      glossary: glossary,
      options: TranslateChapterOptions(
        invertDe: resolved.settings.invertDe,
        useLuatNhan: resolved.settings.useLuatNhan,
        filterParticles: resolved.settings.filterParticles,
        pronounProfile: pronounProfile,
      ),
    );

    return TranslationResult(
      chapter: converted,
      engineUsed: 'convert',
      aiPending: target != null,
      isChineseSource: resolved.isChinese,
    );
  }

  /// Chạy AI Cloud dịch chương (có dedupe theo `norm_url` và lưu cache `chapter_translations`).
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
    final key = 'ai:${normalizeChapterUrl(raw.url)}';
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

  /// Chạy mô hình AI Offline ONNX (Moxhi / Hachimi) và lưu cache theo model id.
  Future<({ChapterContent chapter, String model})> translateWithLocalMt(
    ChapterContent raw, {
    String? storyUrl,
    bool force = false,
    LocalMtPack? packOverride,
  }) async {
    final settings = await loadSettings();
    final pack = packOverride ?? await resolveInstalledLocalPack(settings);
    if (pack == null) {
      throw const TranslationException(
        'Chưa tải mô hình AI Offline (MoxhiMT / HachimiMT) trong Cài đặt dịch.',
      );
    }
    if (!force) {
      final cached = await db.getCachedTranslation(raw.url, engine: 'local_mt');
      if (cached != null && cached.model == pack.id) {
        return (
          chapter: ChapterContent(
            url: raw.url,
            title: cached.title,
            paragraphs: cached.paragraphs,
            nextUrl: raw.nextUrl,
            prevUrl: raw.prevUrl,
          ),
          model: pack.id,
        );
      }
    }
    final key = 'local:${pack.id}:${normalizeChapterUrl(raw.url)}';
    final existing = _inFlight[key];
    if (!force && existing != null) {
      return (chapter: await existing, model: pack.id);
    }

    final fut = () async {
      await dict.ensureLoaded();
      final glossary = await db.getGlossary(storyUrl: storyUrl);
      final pronounProfile = storyUrl != null
          ? await resolvePronounProfile(storyUrl, settings)
          : settings.pronounProfile;
      final translated = await localMt.translateChapter(
        raw,
        pack: pack,
        glossary: glossary,
        fallbackConverter: converter,
        pronounProfile: pronounProfile,
        beamWidth: settings.localMtBeamWidth,
      );
      await db.saveTranslation(
        raw.url,
        engine: 'local_mt',
        title: translated.title,
        paragraphs: translated.paragraphs,
        model: pack.id,
      );
      return translated;
    }();
    _inFlight[key] = fut;
    try {
      return (chapter: await fut, model: pack.id);
    } finally {
      if (_inFlight[key] == fut) _inFlight.remove(key);
    }
  }

  /// Dịch chương bằng backend nâng cao đang chọn cho truyện (AI Cloud hoặc AI Offline ONNX).
  Future<({ChapterContent chapter, String engine, String model})>
  translateWithPreferredAi(
    ChapterContent raw, {
    required String storyUrl,
    bool force = false,
  }) async {
    final resolved = await resolveMode(raw, storyUrl: storyUrl);
    var target = await resolvePreferredTarget(resolved.mode, resolved.settings);
    if (target == null) {
      if (resolved.settings.aiConfig.hasKey) {
        target = (
          engine: 'ai',
          model: resolved.settings.aiConfig.model,
          pack: null,
        );
      } else {
        final pack = await resolveInstalledLocalPack(resolved.settings);
        if (pack != null) {
          target = (engine: 'local_mt', model: pack.id, pack: pack);
        }
      }
    }
    if (target == null) {
      throw const TranslationException(
        'Chưa nhập API Key AI Cloud hoặc tải gói AI Offline (Moxhi/Hachimi).',
      );
    }
    if (target.engine == 'ai') {
      final ch = await translateWithAi(raw, storyUrl: storyUrl, force: force);
      return (chapter: ch, engine: 'ai', model: target.model);
    }
    final res = await translateWithLocalMt(
      raw,
      storyUrl: storyUrl,
      force: force,
      packOverride: target.pack,
    );
    return (chapter: res.chapter, engine: 'local_mt', model: res.model);
  }

  Future<ChapterContent> _runAiTranslation(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    final settings = await loadSettings();
    final glossary = await db.getGlossary(storyUrl: storyUrl);
    final pronounProfile = await resolvePronounProfile(storyUrl, settings);
    String? prevChapterContext;
    if (raw.prevUrl != null && raw.prevUrl!.isNotEmpty) {
      final prevCached = await db.getCachedTranslation(
        raw.prevUrl!,
        engine: 'ai',
      );
      if (prevCached != null && prevCached.paragraphs.isNotEmpty) {
        final tail = prevCached.paragraphs
            .where((p) => p.trim().isNotEmpty)
            .toList();
        if (tail.isNotEmpty) {
          final start = tail.length > 5 ? tail.length - 5 : 0;
          final snippet = tail.sublist(start).join('\n');
          prevChapterContext = snippet.length > 850
              ? snippet.substring(snippet.length - 850)
              : snippet;
        }
      }
    }
    final translated = await ai.translateChapter(
      raw,
      config: settings.aiConfig,
      glossary: glossary,
      pronounProfile: pronounProfile,
      prevChapterContext: prevChapterContext,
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

  /// Dịch cho TTS: ưu tiên AI Cloud hoặc AI Offline nếu sẵn sàng; nếu lỗi thì
  /// fallback mượt sang Convert offline để nghe liên tục không bị đứt.
  Future<ChapterContent> translateForTts(
    ChapterContent raw, {
    required String storyUrl,
  }) async {
    final resolved = await resolveMode(raw, storyUrl: storyUrl);
    final mode = resolved.mode;
    if (mode == TranslationMode.off) return raw;

    final target = await resolvePreferredTarget(mode, resolved.settings);
    if (target != null) {
      try {
        final out = await translateWithPreferredAi(raw, storyUrl: storyUrl);
        return out.chapter;
      } catch (e) {
        debugPrint('AI dịch TTS lỗi, dùng Convert dự phòng: $e');
      }
    }

    final glossary = await db.getGlossary(storyUrl: storyUrl);
    final pronounProfile = await resolvePronounProfile(
      storyUrl,
      resolved.settings,
    );
    return coreBackend.translateChapter(
      raw,
      dict: dict,
      glossary: glossary,
      options: TranslateChapterOptions(
        invertDe: resolved.settings.invertDe,
        useLuatNhan: resolved.settings.useLuatNhan,
        filterParticles: resolved.settings.filterParticles,
        pronounProfile: pronounProfile,
      ),
    );
  }

  /// Dịch đón đầu trong nền khi prefetch hoặc tải truyện. Trả về `null` nếu
  /// ổn hoặc không cần dịch; trả về thông báo lỗi thân thiện nếu AI thất bại.
  Future<String?> prefetchAiIfNeeded(
    ChapterContent raw, {
    required String storyUrl,
    bool ignoreAheadLimit = false,
  }) async {
    try {
      final resolved = await resolveMode(raw, storyUrl: storyUrl);
      if (!ignoreAheadLimit && resolved.settings.translateAheadCount <= 0) {
        return null;
      }
      final target = await resolvePreferredTarget(
        resolved.mode,
        resolved.settings,
      );
      if (target == null) return null;
      final cached = await db.getCachedTranslation(
        raw.url,
        engine: target.engine,
      );
      if (cached != null &&
          (target.engine != 'local_mt' || cached.model == target.model)) {
        return null;
      }
      await translateWithPreferredAi(raw, storyUrl: storyUrl);
      return null;
    } catch (e) {
      debugPrint('Prefetch dịch AI bỏ qua ${raw.url}: $e');
      return friendlyError(e);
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
    final defaultPronoun = parsePronounProfile(
      await db.getSetting(keyPronounProfile),
    );
    final pronounProfile =
        await getStoryPronounOverride(storyUrl) ?? defaultPronoun;
    return converter.convertText(
      title,
      storyNames: storyNames,
      globalNames: globalNames,
      invertDe: invertDe,
      useLuatNhan: useLuatNhan,
      filterParticles: filterParticles,
      pronounProfile: pronounProfile,
      normalizeHeading: true,
    );
  }
}
