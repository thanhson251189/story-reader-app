import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../core/providers.dart';
import 'ai_translator.dart';
import 'dict_manager.dart';
import 'glossary_screen.dart';
import 'translation_service.dart';

/// Màn cài đặt Công cụ dịch (AI LLM + Convert VietPhrase Offline + Glossary).
class TranslationSettingsScreen extends ConsumerStatefulWidget {
  const TranslationSettingsScreen({super.key});

  @override
  ConsumerState<TranslationSettingsScreen> createState() =>
      _TranslationSettingsScreenState();
}

enum _DictFileKind { vietPhrase, luatNhan, pronouns, phienAm }

class _TranslationSettingsScreenState
    extends ConsumerState<TranslationSettingsScreen> {
  bool _loading = true;
  bool _autoChinese = true;
  TranslationMode _defaultMode = TranslationMode.hybrid;
  bool _bilingual = false;
  bool _invertDe = true;
  bool _useLuatNhan = true;
  bool _filterParticles = true;

  AiProvider _provider = AiProvider.gemini;
  TranslateStyle _style = TranslateStyle.xianxia;

  final _apiKeyCtrl = TextEditingController();
  final _baseUrlCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  final _promptCtrl = TextEditingController();

  bool _obscureKey = true;
  bool _testingAi = false;
  String? _testOutput;

  bool _downloadingDict = false;
  double? _dictProgress;
  String? _dictStatusMsg;
  DictStatus? _dictStatus;
  int _glossaryCount = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    _baseUrlCtrl.dispose();
    _modelCtrl.dispose();
    _promptCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final svc = ref.read(translationServiceProvider);
    final db = ref.read(appDbProvider);
    final s = await svc.loadSettings();
    await svc.dict.ensureLoaded();
    final gCount = await db.glossaryCount();
    if (!mounted) return;
    setState(() {
      _autoChinese = s.autoChinese;
      _defaultMode = s.defaultMode;
      _bilingual = s.bilingual;
      _invertDe = s.invertDe;
      _useLuatNhan = s.useLuatNhan;
      _filterParticles = s.filterParticles;
      _provider = s.aiConfig.provider;
      _style = s.aiConfig.style;
      _apiKeyCtrl.text = s.aiConfig.apiKey;
      _baseUrlCtrl.text = s.aiConfig.baseUrl;
      _modelCtrl.text = s.aiConfig.model;
      _promptCtrl.text = s.aiConfig.customPrompt;
      _dictStatus = svc.dict.status;
      _glossaryCount = gCount;
      _loading = false;
    });
  }

  Future<void> _saveProviderFields(AiProvider target) async {
    final db = ref.read(appDbProvider);
    final key = _apiKeyCtrl.text.trim();
    final model = _modelCtrl.text.trim();
    switch (target) {
      case AiProvider.gemini:
        await db.setSetting(TranslationService.keyApiGemini, key);
        await db.setSetting(TranslationService.keyModelGemini, model);
      case AiProvider.deepseek:
        await db.setSetting(TranslationService.keyApiDeepSeek, key);
        await db.setSetting(TranslationService.keyModelDeepSeek, model);
      case AiProvider.openaiCompatible:
        await db.setSetting(TranslationService.keyApiOpenAi, key);
        await db.setSetting(TranslationService.keyModelOpenAi, model);
        await db.setSetting(
          TranslationService.keyBaseUrlOpenAi,
          _baseUrlCtrl.text.trim(),
        );
    }
  }

  Future<void> _switchProvider(AiProvider next) async {
    await _saveProviderFields(_provider);
    final db = ref.read(appDbProvider);
    await db.setSetting(
      TranslationService.keyProvider,
      TranslationService.providerKey(next),
    );
    final svc = ref.read(translationServiceProvider);
    final s = await svc.loadSettings();
    if (!mounted) return;
    setState(() {
      _provider = next;
      _apiKeyCtrl.text = s.aiConfig.apiKey;
      _baseUrlCtrl.text = s.aiConfig.baseUrl;
      _modelCtrl.text = s.aiConfig.model;
      _testOutput = null;
    });
  }

  AiConfig _currentConfig() => AiConfig(
    provider: _provider,
    apiKey: _apiKeyCtrl.text.trim(),
    baseUrl: _baseUrlCtrl.text.trim(),
    model: _modelCtrl.text.trim(),
    style: _style,
    customPrompt: _promptCtrl.text.trim(),
  );

  Future<void> _testAi() async {
    if (_testingAi) return;
    await _saveProviderFields(_provider);
    setState(() {
      _testingAi = true;
      _testOutput = null;
    });
    try {
      final svc = ref.read(translationServiceProvider);
      final out = await svc.ai.testConnection(_currentConfig());
      if (!mounted) return;
      setState(() => _testOutput = 'Kết nối OK: "$out"');
    } catch (e) {
      if (!mounted) return;
      setState(() => _testOutput = 'Lỗi: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _testingAi = false);
    }
  }

  Future<void> _downloadVietPhrase() async {
    if (_downloadingDict) return;
    setState(() {
      _downloadingDict = true;
      _dictProgress = 0;
      _dictStatusMsg = 'Đang chuẩn bị...';
    });
    try {
      final svc = ref.read(translationServiceProvider);
      final res = await svc.dict.downloadQuickTranslatorPack(
        onProgress: (p, msg) {
          if (!mounted) return;
          setState(() {
            _dictProgress = p;
            _dictStatusMsg = msg;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _dictStatus = svc.dict.status;
        _dictStatusMsg =
            'Đã cài bộ QuickTranslator: VietPhrase ${res.vietPhrase} · Luật Nhân ${res.luatNhan} · Names ${res.names}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _dictStatusMsg = 'Tải lỗi: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _downloadingDict = false);
    }
  }

  Future<void> _importDictFile(_DictFileKind kind) async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any);
      final path = picked?.path;
      if (path == null || !mounted) return;
      setState(() {
        _downloadingDict = true;
        _dictProgress = null;
        _dictStatusMsg = 'Đang xử lý file từ điển...';
      });
      final svc = ref.read(translationServiceProvider);
      final (count, label) = switch (kind) {
        _DictFileKind.vietPhrase => (
          await svc.dict.importVietPhraseFile(path),
          'VietPhrase',
        ),
        _DictFileKind.luatNhan => (
          await svc.dict.importLuatNhanFile(path),
          'Luật Nhân',
        ),
        _DictFileKind.pronouns => (
          await svc.dict.importPronounsFile(path),
          'Đại từ (Pronouns)',
        ),
        _DictFileKind.phienAm => (
          await svc.dict.importPhienAmFile(path),
          'Phiên âm',
        ),
      };
      if (!mounted) return;
      setState(() {
        _dictStatus = svc.dict.status;
        _dictStatusMsg = 'Đã nhập $label ($count mục)';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _dictStatusMsg = 'Nhập file lỗi: ${friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _downloadingDict = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = ref.read(appDbProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Công cụ dịch (Trung → Việt)')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                _section('Chế độ mặc định'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text('Tự nhận diện truyện tiếng Trung'),
                        subtitle: const Text(
                          'Tự dịch cả truyện web Trung lẫn file EPUB/TXT tiếng Trung',
                        ),
                        value: _autoChinese,
                        onChanged: (v) async {
                          setState(() => _autoChinese = v);
                          await db.setSetting(
                            TranslationService.keyAutoChinese,
                            v ? '1' : '0',
                          );
                        },
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Bộ máy mặc định',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<TranslationMode>(
                                segments: const [
                                  ButtonSegment(
                                    value: TranslationMode.hybrid,
                                    label: Text('Hybrid'),
                                  ),
                                  ButtonSegment(
                                    value: TranslationMode.ai,
                                    label: Text('AI'),
                                  ),
                                  ButtonSegment(
                                    value: TranslationMode.convert,
                                    label: Text('Convert'),
                                  ),
                                  ButtonSegment(
                                    value: TranslationMode.off,
                                    label: Text('Tắt'),
                                  ),
                                ],
                                selected: {_defaultMode},
                                onSelectionChanged: (s) async {
                                  final m = s.first;
                                  setState(() => _defaultMode = m);
                                  await db.setSetting(
                                    TranslationService.keyDefaultMode,
                                    TranslationService.modeKey(m),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Hybrid: mở chương tức thì bằng Convert offline, đồng thời '
                              'tự nâng cấp sang bản AI mượt trong nền (và nghe TTS bằng bản AI).',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text('Hiển thị song ngữ (Trung – Việt)'),
                        subtitle: const Text(
                          'Hiện câu gốc tiếng Trung nhỏ phía trên mỗi đoạn dịch',
                        ),
                        value: _bilingual,
                        onChanged: (v) async {
                          setState(() => _bilingual = v);
                          await db.setSetting(
                            TranslationService.keyBilingual,
                            v ? '1' : '0',
                          );
                        },
                      ),
                    ],
                  ),
                ),

                _section('AI Dịch (Gemini / DeepSeek / OpenAI)'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<AiProvider>(
                            segments: const [
                              ButtonSegment(
                                value: AiProvider.gemini,
                                label: Text('Gemini'),
                              ),
                              ButtonSegment(
                                value: AiProvider.deepseek,
                                label: Text('DeepSeek'),
                              ),
                              ButtonSegment(
                                value: AiProvider.openaiCompatible,
                                label: Text('OpenAI'),
                              ),
                            ],
                            selected: {_provider},
                            onSelectionChanged: (s) => _switchProvider(s.first),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _apiKeyCtrl,
                          obscureText: _obscureKey,
                          onChanged: (_) => _saveProviderFields(_provider),
                          decoration: InputDecoration(
                            labelText:
                                'API Key (${AiConfig.providerLabel(_provider)})',
                            hintText: 'Dán API key của bạn vào đây',
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureKey
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                              ),
                              onPressed: () =>
                                  setState(() => _obscureKey = !_obscureKey),
                            ),
                          ),
                        ),
                        if (_provider == AiProvider.openaiCompatible) ...[
                          const SizedBox(height: 12),
                          TextField(
                            controller: _baseUrlCtrl,
                            onChanged: (_) => _saveProviderFields(_provider),
                            decoration: const InputDecoration(
                              labelText: 'Base URL',
                              hintText: 'https://openrouter.ai/api/v1',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextField(
                          controller: _modelCtrl,
                          onChanged: (_) => _saveProviderFields(_provider),
                          decoration: const InputDecoration(labelText: 'Model'),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final m in AiConfig.suggestedModels(_provider))
                              ActionChip(
                                label: Text(m),
                                onPressed: () {
                                  _modelCtrl.text = m;
                                  unawaited(_saveProviderFields(_provider));
                                },
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<TranslateStyle>(
                          initialValue: _style,
                          decoration: const InputDecoration(
                            labelText: 'Văn phong dịch',
                          ),
                          items: [
                            for (final st in TranslateStyle.values)
                              DropdownMenuItem(
                                value: st,
                                child: Text(AiConfig.styleLabel(st)),
                              ),
                          ],
                          onChanged: (v) async {
                            if (v == null) return;
                            setState(() => _style = v);
                            await db.setSetting(
                              TranslationService.keyStyle,
                              TranslationService.styleKey(v),
                            );
                          },
                        ),
                        if (_style == TranslateStyle.custom) ...[
                          const SizedBox(height: 12),
                          TextField(
                            controller: _promptCtrl,
                            maxLines: 3,
                            onChanged: (v) => db.setSetting(
                              TranslationService.keyCustomPrompt,
                              v,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'System Prompt tuỳ chỉnh',
                              hintText: 'Mô tả văn phong, cách xưng hô bạn muốn AI áp dụng...',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: _testingAi ? null : _testAi,
                              icon: _testingAi
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.bolt),
                              label: const Text('Kiểm tra kết nối AI'),
                            ),
                          ],
                        ),
                        if (_testOutput != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            _testOutput!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: _testOutput!.startsWith('Lỗi:')
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                _section('Convert Offline (Chuẩn QuickTranslator)'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.menu_book_outlined),
                        title: const Text('Từ điển QuickTranslator & Hán-Việt'),
                        subtitle: Text(
                          'Hán-Việt: ${_dictStatus?.phienAmCount ?? 0} chữ · '
                          'Đại từ: ${_dictStatus?.pronounsCount ?? 0} · '
                          'Luật Nhân: ${_dictStatus?.luatNhanCount ?? 0}\n'
                          'Tiên hiệp core: ${_dictStatus?.coreCount ?? 0} · '
                          'VietPhrase: ${_dictStatus?.hasFullVietPhrase == true ? '${_dictStatus!.vietPhraseCount} cụm' : 'Chưa tải'} · '
                          'Names: ${_dictStatus?.communityNamesCount ?? 0}',
                        ),
                      ),
                      if (_downloadingDict)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LinearProgressIndicator(value: _dictProgress),
                              if (_dictStatusMsg != null) ...[
                                const SizedBox(height: 4),
                                Text(
                                  _dictStatusMsg!,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ],
                            ],
                          ),
                        )
                      else if (_dictStatusMsg != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _dictStatusMsg!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: _downloadingDict
                                  ? null
                                  : _downloadVietPhrase,
                              icon: const Icon(Icons.download_outlined),
                              label: Text(
                                _dictStatus?.hasFullPack == true
                                    ? 'Cập nhật gói QuickTranslator'
                                    : 'Tải gói QuickTranslator (~30MB)',
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _downloadingDict
                                  ? null
                                  : () => _importDictFile(
                                      _DictFileKind.vietPhrase,
                                    ),
                              icon: const Icon(Icons.folder_open_outlined),
                              label: const Text('Nhập VietPhrase.txt'),
                            ),
                            OutlinedButton(
                              onPressed: _downloadingDict
                                  ? null
                                  : () =>
                                        _importDictFile(_DictFileKind.luatNhan),
                              child: const Text('Nhập LuatNhan.txt'),
                            ),
                            OutlinedButton(
                              onPressed: _downloadingDict
                                  ? null
                                  : () =>
                                        _importDictFile(_DictFileKind.pronouns),
                              child: const Text('Nhập Pronouns.txt'),
                            ),
                            OutlinedButton(
                              onPressed: _downloadingDict
                                  ? null
                                  : () =>
                                        _importDictFile(_DictFileKind.phienAm),
                              child: const Text('Nhập PhienAm.txt'),
                            ),
                            if (_dictStatus?.hasFullPack == true)
                              TextButton(
                                onPressed: _downloadingDict
                                    ? null
                                    : () async {
                                        final svc = ref.read(
                                          translationServiceProvider,
                                        );
                                        await svc.dict
                                            .removeDownloadedVietPhrase();
                                        if (!mounted) return;
                                        setState(() {
                                          _dictStatus = svc.dict.status;
                                          _dictStatusMsg = 'Đã xoá gói tải thêm, giữ từ điển tích hợp';
                                        });
                                      },
                                child: const Text('Xoá gói đã tải'),
                              ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text(
                          'Áp dụng Luật Nhân (QuickTranslator)',
                        ),
                        subtitle: const Text(
                          'Đảo cấu trúc câu ("在...面前", "对...说", "...大人") cho tự nhiên hơn',
                        ),
                        value: _useLuatNhan,
                        onChanged: (v) async {
                          setState(() => _useLuatNhan = v);
                          await db.setSetting(
                            TranslationService.keyUseLuatNhan,
                            v ? '1' : '0',
                          );
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Lọc hư từ thừa (了, 着, 地, 得)'),
                        subtitle: const Text(
                          'Bỏ các trợ từ dư thừa để đọc và nghe TTS không bị dính chữ "liễu/trứ"',
                        ),
                        value: _filterParticles,
                        onChanged: (v) async {
                          setState(() => _filterParticles = v);
                          await db.setSetting(
                            TranslationService.keyFilterParticles,
                            v ? '1' : '0',
                          );
                        },
                      ),
                      SwitchListTile(
                        title: const Text('Đảo ngữ cơ bản (chữ "的")'),
                        subtitle: const Text(
                          'Đảo cụm sở hữu ngắn "A 的 B" → "B của A" cho dễ đọc',
                        ),
                        value: _invertDe,
                        onChanged: (v) async {
                          setState(() => _invertDe = v);
                          await db.setSetting(
                            TranslationService.keyInvertDe,
                            v ? '1' : '0',
                          );
                        },
                      ),
                    ],
                  ),
                ),

                _section('Tên riêng & Thuật ngữ'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: ListTile(
                    leading: const Icon(Icons.translate_outlined),
                    title: const Text('Từ điển tên riêng (Glossary / Names)'),
                    subtitle: Text(
                      _glossaryCount == 0
                          ? 'Chưa có mục nào — thêm tên nhân vật, tông môn để AI/Convert dịch nhất quán'
                          : '$_glossaryCount mục đang được lưu',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const GlossaryScreen(),
                        ),
                      );
                      await _load();
                    },
                  ),
                ),
              ],
            ),
    );
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.bold,
      ),
    ),
  );
}
