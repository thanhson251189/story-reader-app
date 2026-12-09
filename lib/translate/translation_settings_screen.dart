import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../core/providers.dart';
import 'ai_translator.dart';
import 'dict_manager.dart';
import 'glossary_screen.dart';
import 'local_mt_models.dart';
import 'translation_service.dart';
import 'vietphrase_engine.dart';

/// Màn cài đặt Công cụ dịch (AI LLM + Convert VietPhrase Offline + Glossary).
class TranslationSettingsScreen extends ConsumerStatefulWidget {
  const TranslationSettingsScreen({super.key});

  @override
  ConsumerState<TranslationSettingsScreen> createState() =>
      _TranslationSettingsScreenState();
}

enum _DictFileKind { vietPhrase, luatNhan, pronouns, phienAm, names }

class _TranslationSettingsScreenState
    extends ConsumerState<TranslationSettingsScreen> {
  bool _loading = true;
  bool _autoChinese = true;
  TranslationMode _defaultMode = TranslationMode.hybrid;
  bool _bilingual = false;
  bool _invertDe = true;
  bool _useLuatNhan = true;
  bool _filterParticles = true;
  PronounProfile _pronounProfile = PronounProfile.classic;
  LocalMtModelId _localMtModel = LocalMtModelId.moxhi30;
  int _localMtBeamWidth = TranslationService.defaultLocalMtBeamWidth;
  int _translateAheadCount = TranslationService.defaultTranslateAhead;

  final Map<LocalMtModelId, bool> _localMtInstalled = {};
  final Map<LocalMtModelId, int> _localMtBytes = {};
  LocalMtModelId? _downloadingLocalMt;
  double? _localMtProgress;
  String? _localMtStatusMsg;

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
    final localInstalled = <LocalMtModelId, bool>{};
    final localBytes = <LocalMtModelId, int>{};
    for (final pack in LocalMtPack.all) {
      localInstalled[pack.modelId] = await svc.localMtManager.isInstalled(pack);
      localBytes[pack.modelId] = await svc.localMtManager.installedBytes(pack);
    }
    if (!mounted) return;
    setState(() {
      _autoChinese = s.autoChinese;
      _defaultMode = s.defaultMode;
      _bilingual = s.bilingual;
      _invertDe = s.invertDe;
      _useLuatNhan = s.useLuatNhan;
      _filterParticles = s.filterParticles;
      _pronounProfile = s.pronounProfile;
      _localMtModel = s.localMtModel;
      _localMtBeamWidth = s.localMtBeamWidth;
      _translateAheadCount = s.translateAheadCount;
      _localMtInstalled
        ..clear()
        ..addAll(localInstalled);
      _localMtBytes
        ..clear()
        ..addAll(localBytes);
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
        _DictFileKind.names => (
          await svc.dict.importCommunityNamesFile(path),
          'Names cộng đồng',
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

  Future<void> _downloadLocalMt(LocalMtPack pack) async {
    if (_downloadingLocalMt != null) return;
    setState(() {
      _downloadingLocalMt = pack.modelId;
      _localMtProgress = 0;
      _localMtStatusMsg = 'Đang chuẩn bị tải ${pack.shortName}...';
    });
    try {
      final svc = ref.read(translationServiceProvider);
      final db = ref.read(appDbProvider);
      await svc.localMtManager.downloadPack(
        pack,
        onProgress: (p, msg) {
          if (!mounted) return;
          setState(() {
            _localMtProgress = p;
            _localMtStatusMsg = msg;
          });
        },
      );
      final installed = await svc.localMtManager.isInstalled(pack);
      final bytes = await svc.localMtManager.installedBytes(pack);
      // Tự chọn gói vừa tải làm mặc định cho AI Offline.
      await db.setSetting(
        TranslationService.keyLocalMtModel,
        LocalMtPack.idKey(pack.modelId),
      );
      if (!mounted) return;
      setState(() {
        _localMtInstalled[pack.modelId] = installed;
        _localMtBytes[pack.modelId] = bytes;
        _localMtModel = pack.modelId;
        _localMtStatusMsg = 'Đã cài xong ${pack.shortName}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(
        () => _localMtStatusMsg =
            'Tải ${pack.shortName} lỗi: ${friendlyError(e)}',
      );
    } finally {
      if (mounted) setState(() => _downloadingLocalMt = null);
    }
  }

  Future<void> _deleteLocalMt(LocalMtPack pack) async {
    if (_downloadingLocalMt != null) return;
    final svc = ref.read(translationServiceProvider);
    if (_localMtModel == pack.modelId) {
      await svc.localMt.unload().catchError((_) {});
    }
    await svc.localMtManager.deletePack(pack);
    if (!mounted) return;
    setState(() {
      _localMtInstalled[pack.modelId] = false;
      _localMtBytes[pack.modelId] = 0;
      _localMtStatusMsg = 'Đã xoá ${pack.shortName}';
    });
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
                              'Cách dịch mặc định',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  for (final m in const [
                                    (TranslationMode.hybrid, 'Tự động'),
                                    (TranslationMode.localAi, 'AI trên máy'),
                                    (TranslationMode.ai, 'AI trực tuyến'),
                                    (TranslationMode.convert, 'Dịch nhanh'),
                                    (TranslationMode.off, 'Tắt'),
                                  ])
                                    ChoiceChip(
                                      label: Text(m.$2),
                                      selected: _defaultMode == m.$1,
                                      onSelected: (_) async {
                                        setState(() => _defaultMode = m.$1);
                                        await db.setSetting(
                                          TranslationService.keyDefaultMode,
                                          TranslationService.modeKey(m.$1),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Tự động: mở chương ngay bằng từ điển, rồi tự nâng cấp bằng AI (trực tuyến nếu có mã, hoặc AI trên máy nếu đã tải).',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Tự động dịch trước chương kế tiếp',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                for (final n in const [0, 1, 3, 5, 10])
                                  ChoiceChip(
                                    label: Text(
                                      n == 0 ? 'Tắt (0)' : '$n chương',
                                    ),
                                    selected: _translateAheadCount == n,
                                    onSelected: (_) async {
                                      setState(() => _translateAheadCount = n);
                                      await db.setSetting(
                                        TranslationService
                                            .keyTranslateAheadCount,
                                        '$n',
                                      );
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Khi bạn đọc chương hiện tại, máy sẽ âm thầm dịch sẵn số chương kế tiếp đã chọn (cả AI Offline lẫn AI Cloud).',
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

                _section('AI dịch không cần mạng (tải về máy)'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      for (var i = 0; i < LocalMtPack.all.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        Builder(
                          builder: (_) {
                            final pack = LocalMtPack.all[i];
                            final installed =
                                _localMtInstalled[pack.modelId] ?? false;
                            final bytes = _localMtBytes[pack.modelId] ?? 0;
                            final mb = (bytes / (1024 * 1024)).toStringAsFixed(
                              1,
                            );
                            final isBusy = _downloadingLocalMt == pack.modelId;
                            final isSelected = _localMtModel == pack.modelId;
                            return Padding(
                              padding: const EdgeInsets.fromLTRB(
                                12,
                                10,
                                12,
                                10,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: InkWell(
                                          onTap: () async {
                                            setState(
                                              () =>
                                                  _localMtModel = pack.modelId,
                                            );
                                            await db.setSetting(
                                              TranslationService
                                                  .keyLocalMtModel,
                                              pack.id,
                                            );
                                          },
                                          child: Row(
                                            children: [
                                              Icon(
                                                isSelected
                                                    ? Icons.radio_button_checked
                                                    : Icons.radio_button_off,
                                                color: isSelected
                                                    ? theme.colorScheme.primary
                                                    : theme
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      pack.title,
                                                      style: theme
                                                          .textTheme
                                                          .titleSmall,
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      '${pack.description}\n'
                                                      '${pack.attribution} · '
                                                      '${installed ? 'Đã tải ($mb MB)' : 'Chưa tải (${pack.sizeLabel})'}',
                                                      style: theme
                                                          .textTheme
                                                          .bodySmall,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (!installed)
                                        FilledButton.tonalIcon(
                                          onPressed: _downloadingLocalMt != null
                                              ? null
                                              : () => _downloadLocalMt(pack),
                                          icon: const Icon(
                                            Icons.download_outlined,
                                            size: 18,
                                          ),
                                          label: const Text('Tải'),
                                        )
                                      else
                                        IconButton(
                                          tooltip: 'Xoá mô hình',
                                          onPressed: _downloadingLocalMt != null
                                              ? null
                                              : () => _deleteLocalMt(pack),
                                          icon: const Icon(
                                            Icons.delete_outline,
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (isBusy) ...[
                                    const SizedBox(height: 8),
                                    LinearProgressIndicator(
                                      value: _localMtProgress,
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                      if (_localMtStatusMsg != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _localMtStatusMsg!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Chất lượng dịch AI trên máy',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<int>(
                                segments: const [
                                  ButtonSegment(
                                    value: 3,
                                    label: Text('Chuẩn xác (Beam)'),
                                  ),
                                  ButtonSegment(
                                    value: 1,
                                    label: Text('Nhanh (Tiết kiệm pin)'),
                                  ),
                                ],
                                selected: {_localMtBeamWidth == 1 ? 1 : 3},
                                onSelectionChanged: (s) async {
                                  final val = s.first;
                                  setState(() => _localMtBeamWidth = val);
                                  await db.setSetting(
                                    TranslationService.keyLocalMtBeamWidth,
                                    '$val',
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Beam Search giúp câu dịch tự nhiên, tránh lặp từ và đúng ngữ pháp hơn.',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                _section('AI dịch trực tuyến (dùng mã riêng)'),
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
                                'Mã khoá API (${AiConfig.providerLabel(_provider)})',
                            hintText: 'Dán mã khoá của bạn vào đây',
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
                              labelText: 'Địa chỉ máy chủ (nâng cao)',
                              hintText: 'https://openrouter.ai/api/v1',
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextField(
                          controller: _modelCtrl,
                          onChanged: (_) => _saveProviderFields(_provider),
                          decoration: const InputDecoration(
                            labelText: 'Phiên bản AI',
                          ),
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
                              labelText: 'Hướng dẫn văn phong riêng',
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

                _section('Từ điển dịch nhanh (không cần mạng)'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.menu_book_outlined),
                        title: const Text('Gói từ điển dịch nhanh'),
                        subtitle: Text(
                          _dictStatus?.hasFullVietPhrase == true
                              ? 'Đã tải đầy đủ (${_dictStatus!.vietPhraseCount} cụm · ${_dictStatus!.communityNamesCount} tên riêng)'
                              : 'Đang dùng từ điển gọn có sẵn — bấm Tải gói đầy đủ để dịch sát nghĩa hơn',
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
                                    ? 'Cập nhật gói từ điển'
                                    : 'Tải gói từ điển đầy đủ (~30MB)',
                              ),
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
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Xưng hô mặc định',
                              style: theme.textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: SegmentedButton<PronounProfile>(
                                segments: const [
                                  ButtonSegment(
                                    value: PronounProfile.classic,
                                    label: Text('Cổ trang'),
                                  ),
                                  ButtonSegment(
                                    value: PronounProfile.modern,
                                    label: Text('Hiện đại'),
                                  ),
                                  ButtonSegment(
                                    value: PronounProfile.off,
                                    label: Text('Tắt'),
                                  ),
                                ],
                                selected: {_pronounProfile},
                                onSelectionChanged: (s) async {
                                  final p = s.first;
                                  setState(() => _pronounProfile = p);
                                  await db.setSetting(
                                    TranslationService.keyPronounProfile,
                                    TranslationService.pronounProfileKey(p),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Có thể đổi riêng từng truyện ngay tại menu Dịch trong màn đọc.',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      ExpansionTile(
                        title: const Text('Tuỳ chọn nâng cao'),
                        subtitle: const Text(
                          'Nhập file từ điển lẻ & tinh chỉnh ngữ pháp',
                        ),
                        initiallyExpanded: false,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Hán-Việt: ${_dictStatus?.phienAmCount ?? 0} · '
                                  'Đại từ: ${_dictStatus?.pronounsCount ?? 0} · '
                                  'Luật Nhân: ${_dictStatus?.luatNhanCount ?? 0} · '
                                  'Tiên hiệp: ${_dictStatus?.coreCount ?? 0}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: _downloadingDict
                                          ? null
                                          : () => _importDictFile(
                                              _DictFileKind.vietPhrase,
                                            ),
                                      icon: const Icon(
                                        Icons.folder_open_outlined,
                                      ),
                                      label: const Text('Nhập VietPhrase.txt'),
                                    ),
                                    OutlinedButton(
                                      onPressed: _downloadingDict
                                          ? null
                                          : () => _importDictFile(
                                              _DictFileKind.luatNhan,
                                            ),
                                      child: const Text('Nhập LuatNhan.txt'),
                                    ),
                                    OutlinedButton(
                                      onPressed: _downloadingDict
                                          ? null
                                          : () => _importDictFile(
                                              _DictFileKind.pronouns,
                                            ),
                                      child: const Text('Nhập Pronouns.txt'),
                                    ),
                                    OutlinedButton(
                                      onPressed: _downloadingDict
                                          ? null
                                          : () => _importDictFile(
                                              _DictFileKind.phienAm,
                                            ),
                                      child: const Text('Nhập PhienAm.txt'),
                                    ),
                                    OutlinedButton(
                                      onPressed: _downloadingDict
                                          ? null
                                          : () => _importDictFile(
                                              _DictFileKind.names,
                                            ),
                                      child: const Text('Nhập Names.txt'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          SwitchListTile(
                            title: const Text(
                              'Áp dụng Luật Nhân (QuickTranslator)',
                            ),
                            subtitle: const Text(
                              'Đảo cấu trúc câu ("在...面前", "把...", "比...", "一边...一边...", "虽然...但是...") cho tự nhiên hơn',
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
                    ],
                  ),
                ),

                _section('Tên riêng & Thuật ngữ'),
                Card(
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  child: ListTile(
                    leading: const Icon(Icons.translate_outlined),
                    title: const Text('Từ điển tên riêng (nhân vật, địa danh)'),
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
