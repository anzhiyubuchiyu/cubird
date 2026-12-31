import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../assistant/assistant_service.dart';
import '../assistant/assistant_settings_dialogs.dart';
import 'ai_display_helpers.dart';

/// Pi 原生供应商编辑页：编辑连接信息、`auth.json` 凭据与逐模型协议/地址。
///
/// 不在供应商层级暴露「默认接口协议」字段，每个模型直接选择自己的生效协议；
/// 既有 `models.json` 中的供应商级 `api` 以及 `compat`、`headers`、`modelOverrides`、
/// `samplingParams`、`cost`、`auth.json` 的 `env` 与 OAuth 字段均原样保留。
class AiProviderEditorPage extends StatefulWidget {
  const AiProviderEditorPage({
    super.key,
    required this.service,
    required this.onCancel,
    required this.onSaved,
    this.provider,
    this.resolved,
    this.initialApiKey = '',
    this.authSource = PiAuthSource.none,
    this.canDelete = true,
    this.onDeleted,
  });

  final AssistantService service;
  final VoidCallback onCancel;
  final VoidCallback onSaved;
  final VoidCallback? onDeleted;

  /// `models.json` 中已有的供应商条目；新建或仅在 `auth.json`/环境变量中就绪的内置供应商为 null。
  final PiProviderEntry? provider;

  /// 合并后的供应商视图（用于支持编辑仅存在于 `auth.json` / 环境变量 / 默认配置中的内置供应商）。
  final PiResolvedProvider? resolved;

  /// `auth.json` 或 `models.json` 中的当前密钥原文（不含进程环境变量值）。
  final String initialApiKey;
  final PiAuthSource authSource;
  final bool canDelete;

  @override
  State<AiProviderEditorPage> createState() => _AiProviderEditorPageState();
}

class _AiProviderEditorPageState extends State<AiProviderEditorPage> {
  late final TextEditingController _id;
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _apiKey;
  late final TextEditingController _defaultModelId;
  late bool _authHeader;
  final List<_ModelDraft> _models = <_ModelDraft>[];
  final ScrollController _scroll = ScrollController();

  bool _obscureKey = true;
  bool _saving = false;
  bool _deleting = false;
  bool _testing = false;
  bool _loadingModels = false;
  String? _testingModelId;
  String? _error;
  String? _testMessage;
  String? _testError;

  bool get _creating => widget.provider == null && widget.resolved == null;
  String get _effectiveId => _id.text.trim().isNotEmpty
      ? _id.text.trim()
      : (widget.provider?.id ?? widget.resolved?.id ?? '');
  PiBuiltinProvider? get _builtin =>
      widget.resolved?.builtin ?? lookupPiBuiltinProvider(_effectiveId);
  bool get _isBuiltin => _builtin != null;
  bool get _isOAuth =>
      widget.authSource == PiAuthSource.authJsonOAuth ||
      _effectiveId == 'openai-codex';

  String get _fallbackProviderApi {
    final String fromEntry = widget.provider?.api?.trim() ?? '';
    if (fromEntry.isNotEmpty) return fromEntry;
    final String fromResolved = widget.resolved?.effectiveApi.trim() ?? '';
    if (fromResolved.isNotEmpty) return fromResolved;
    final String fromBuiltin = _builtin?.defaultApi.trim() ?? '';
    if (fromBuiltin.isNotEmpty) return fromBuiltin;
    return 'openai-completions';
  }

  @override
  void initState() {
    super.initState();
    final PiProviderEntry? p = widget.provider;
    final PiResolvedProvider? r = widget.resolved;
    _id = TextEditingController(text: p?.id ?? r?.id ?? '');
    _name = TextEditingController(text: p?.name ?? '');
    _baseUrl = TextEditingController(text: p?.baseUrl ?? '');
    _apiKey = TextEditingController(text: widget.initialApiKey);
    _defaultModelId = TextEditingController(
      text: r?.isDefaultProvider == true
          ? (widget.service.cachedPiSnapshot?.settings.defaultModel ?? '')
          : '',
    );
    _authHeader = p?.authHeader ?? false;
    final String inherited = _fallbackProviderApi;
    if (p != null && p.models.isNotEmpty) {
      for (final PiModelEntry model in p.models) {
        _models.add(_ModelDraft.fromEntry(model, fallbackApi: inherited));
      }
    } else if (_creating) {
      _models.add(_ModelDraft.empty(api: inherited));
    }
  }

  @override
  void dispose() {
    _id.dispose();
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _defaultModelId.dispose();
    _scroll.dispose();
    for (final _ModelDraft draft in _models) {
      draft.dispose();
    }
    super.dispose();
  }

  void _providerIdChanged(String value) {
    setState(() {
      _error = null;
      if (_isBuiltin && _models.length == 1 && _models.first.isBlank) {
        _models.removeLast().dispose();
      } else if (!_isBuiltin && _models.isEmpty) {
        _models.add(_ModelDraft.empty(api: _fallbackProviderApi));
      }
    });
  }

  void _addModel([String id = '']) {
    if (id.isNotEmpty &&
        _models.length == 1 &&
        _models.first.id.text.trim().isEmpty) {
      setState(() => _models.first.id.text = id);
      return;
    }
    final String seedApi = _models.isNotEmpty
        ? _models.last.api
        : _fallbackProviderApi;
    setState(() => _models.add(_ModelDraft.empty(id: id, api: seedApi)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: AppDuration.fast,
          curve: AppDuration.easeStandard,
        );
      }
    });
  }

  void _removeModel(int index) {
    setState(() {
      final _ModelDraft removed = _models.removeAt(index);
      removed.dispose();
    });
  }

  String get _probeBaseUrl {
    final String entered = _baseUrl.text.trim();
    if (entered.isNotEmpty) return entered;
    return widget.resolved?.effectiveBaseUrl ?? _builtin?.defaultBaseUrl ?? '';
  }

  String _modelEffectiveApi(_ModelDraft? draft) {
    final String own = draft?.api.trim() ?? '';
    return own.isNotEmpty ? own : _fallbackProviderApi;
  }

  String _modelEffectiveBaseUrl(_ModelDraft? draft) {
    final String own = draft?.baseUrl.text.trim() ?? '';
    return own.isNotEmpty ? own : _probeBaseUrl;
  }

  Future<void> _fetchModels({bool fromPi = false}) async {
    final String providerId = _effectiveId;
    final String baseUrl = _probeBaseUrl;
    if (!fromPi && baseUrl.isEmpty) {
      setState(() => _error = '请先填写服务地址');
      return;
    }
    setState(() {
      _loadingModels = true;
      _error = null;
    });
    try {
      final String rawKey = _apiKey.text.trim();
      final bool keyChanged = _creating
          ? rawKey.isNotEmpty
          : rawKey != widget.initialApiKey.trim();
      final String catalogApi = _models.isNotEmpty
          ? _models.first.api
          : _fallbackProviderApi;
      final List<String> fetched = fromPi
          ? await widget.service.listPiChatModels(providerId)
          : await widget.service.listProviderModels(
              _probeConfig('', api: catalogApi, baseUrl: baseUrl),
              apiKeyOverride: (_isOAuth || !keyChanged) ? null : rawKey,
            );
      if (!mounted || providerId != _effectiveId) return;
      if (fetched.isEmpty) {
        setState(() => _error = '当前供应商没有可选的聊天模型。');
        return;
      }
      setState(() => _loadingModels = false);
      final String? picked = await showNotemarkDialog<String>(
        context: context,
        builder: (BuildContext context) => AssistantModelPickerDialog(
          models: fetched,
          current: fromPi ? _defaultModelId.text.trim() : '',
        ),
      );
      if (picked == null || picked.trim().isEmpty || !mounted) return;
      if (fromPi) {
        _defaultModelId.text = picked;
        return;
      }
      final bool exists = _models.any((m) => m.id.text.trim() == picked.trim());
      if (!exists) _addModel(picked.trim());
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '获取模型列表失败：$error');
    } finally {
      if (mounted && _loadingModels) setState(() => _loadingModels = false);
    }
  }

  AiProviderConfig _probeConfig(
    String model, {
    required String api,
    required String baseUrl,
  }) => AiProviderConfig(
    providerId: _effectiveId.isEmpty ? 'custom' : _effectiveId,
    api: api,
    protocol: aiProtocolFromPiApi(api),
    baseUrl: baseUrl,
    model: model,
    apiKey: _apiKey.text.trim(),
  );

  Future<void> _testConnection([_ModelDraft? target]) async {
    final _ModelDraft? draft =
        target ??
        _models.where((m) => m.id.text.trim().isNotEmpty).firstOrNull;
    final String modelId = draft?.id.text.trim().isNotEmpty == true
        ? draft!.id.text.trim()
        : _defaultModelId.text.trim();
    final String api = _modelEffectiveApi(draft);
    final String baseUrl = _modelEffectiveBaseUrl(draft);
    if (baseUrl.isEmpty || modelId.isEmpty) {
      setState(() {
        _testMessage = null;
        _testError = '请先确认服务地址并填写至少一个模型 ID';
      });
      return;
    }
    setState(() {
      _testing = true;
      _testingModelId = modelId;
      _error = null;
      _testMessage = null;
      _testError = null;
    });
    try {
      final PiModelEntry? savedModel = widget.provider?.modelById(modelId);
      final String savedEffectiveApi = savedModel == null
          ? ''
          : (savedModel.api?.trim().isNotEmpty == true
                ? savedModel.api!.trim()
                : _fallbackProviderApi);
      final bool modelMatchesSaved =
          _isBuiltin ||
          (savedModel != null &&
              api == savedEffectiveApi &&
              (draft?.baseUrl.text.trim() ?? '') ==
                  (savedModel.baseUrl?.trim() ?? ''));
      final String reply = await widget.service.testProviderConnection(
        _probeConfig(modelId, api: api, baseUrl: baseUrl),
        usePiFiles:
            !_creating &&
            _baseUrl.text.trim() == (widget.provider?.baseUrl ?? '') &&
            _apiKey.text.trim() == widget.initialApiKey.trim() &&
            _authHeader == (widget.provider?.authHeader ?? false) &&
            modelMatchesSaved,
      );
      if (!mounted) return;
      setState(
        () => _testMessage =
            '连接正常 · $modelId（${piApiShortLabel(api)}）：$reply',
      );
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _testError =
              '连接失败 · $modelId（${piApiShortLabel(api)}）：$error',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _testing = false;
          _testingModelId = null;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final String id = _id.text.trim();
    if (id.isEmpty) {
      setState(() => _error = '请填写供应商 ID，例如 openai、anthropic 或自定义网关名');
      return;
    }
    if (id.contains('/')) {
      setState(() => _error = '供应商 ID 不能包含斜杠 /');
      return;
    }
    if (_creating &&
        widget.service.cachedPiSnapshot?.configuredProviders.any(
              (item) => item.id == id,
            ) ==
            true) {
      setState(() => _error = '供应商 ID「$id」已存在，请返回列表编辑。');
      return;
    }
    final String existingProviderApi = widget.provider?.api?.trim() ?? '';
    final List<PiModelEntry> parsedModels = <PiModelEntry>[];
    final Set<String> seenIds = <String>{};
    for (int i = 0; i < _models.length; i++) {
      final ({PiModelEntry? entry, String? error}) result = _models[i].toEntry(
        existingProviderApi: existingProviderApi,
      );
      if (result.error != null) {
        setState(() => _error = '模型 ${i + 1}：${result.error}');
        return;
      }
      final PiModelEntry entry = result.entry!;
      if (!seenIds.add(entry.id)) {
        setState(() => _error = '模型 ID 重复：${entry.id}');
        return;
      }
      parsedModels.add(entry);
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final PiProviderEntry base = widget.provider ?? PiProviderEntry(id: id);
      final bool isBuiltinId = lookupPiBuiltinProvider(id) != null;
      final bool hasModelsPatch =
          !isBuiltinId ||
          widget.provider != null ||
          _name.text.trim().isNotEmpty ||
          _baseUrl.text.trim().isNotEmpty ||
          _authHeader ||
          parsedModels.isNotEmpty;
      final String rawKeyInput = _apiKey.text.trim();
      final bool keyUnchanged = rawKeyInput == widget.initialApiKey.trim();
      final String? keyToSave = (_isOAuth || keyUnchanged) ? null : rawKeyInput;
      final String explicitDefaultModel = _defaultModelId.text.trim();
      if (_creating &&
          !hasModelsPatch &&
          keyToSave == null &&
          explicitDefaultModel.isEmpty) {
        setState(() {
          _saving = false;
          _error = '请从 Pi 目录选择模型，或填写连接设置。';
        });
        return;
      }

      if (hasModelsPatch || keyToSave != null) {
        // 保留既有 models.json 的供应商级 api，新建时不写入该字段。
        final PiProviderEntry entry = base.copyWith(
          id: id,
          name: _name.text.trim(),
          clearName: _name.text.trim().isEmpty,
          baseUrl: _baseUrl.text.trim(),
          clearBaseUrl: _baseUrl.text.trim().isEmpty,
          authHeader: _authHeader,
          clearAuthHeader: !_authHeader && base.authHeader == null,
          models: parsedModels,
        );
        await widget.service.savePiProvider(
          entry,
          apiKey: keyToSave,
          makeDefaultFirstModel: _creating && parsedModels.isNotEmpty,
          createOnly: _creating,
        );
      }

      if (isBuiltinId &&
          parsedModels.isEmpty &&
          explicitDefaultModel.isNotEmpty &&
          (widget.resolved?.isDefaultProvider != true ||
              explicitDefaultModel !=
                  widget.service.cachedPiSnapshot?.settings.defaultModel)) {
        await widget.service.setPiDefaultModel(
          providerId: id,
          modelId: explicitDefaultModel,
        );
      }
      if (!mounted) return;
      setState(() => _saving = false);
      widget.onSaved();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = '保存失败：$error';
      });
    }
  }

  Future<void> _delete() async {
    final String? providerId = widget.provider?.id ?? widget.resolved?.id;
    final String displayName =
        widget.provider?.displayName ??
        widget.resolved?.displayName ??
        providerId ??
        '';
    if (providerId == null || _saving || _deleting) return;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除这个 Pi 供应商？'),
        content: Text(
          '将从 models.json 移除「$displayName」，并清理 auth.json 中的 API Key（保留 OAuth 凭据）。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _error = null;
    });
    try {
      await widget.service.deletePiProvider(providerId);
      if (!mounted) return;
      setState(() => _deleting = false);
      (widget.onDeleted ?? widget.onSaved)();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _deleting = false;
        _error = '删除失败：$error';
      });
    }
  }

  Widget? _deleteAction(BuildContext context) {
    if (_creating || !widget.canDelete) return null;
    return TextButton.icon(
      key: const ValueKey<String>('ai-provider-delete'),
      onPressed: _saving || _deleting ? null : _delete,
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.error,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      ),
      icon: const LucideIcon('trash-2', size: 15),
      label: Text(_deleting ? '删除中…' : '删除供应商'),
    );
  }

  String _keyHelperText() {
    if (_isOAuth) return '由 Pi 管理登录凭据';
    return switch (widget.authSource) {
      PiAuthSource.authJsonEnv => '使用 auth.json 中的环境变量',
      PiAuthSource.authJsonCommand => '使用 auth.json 中的命令',
      PiAuthSource.authJsonEnvOnly => '使用 auth.json 中的环境配置',
      PiAuthSource.modelsJsonEnv => '使用 models.json 中的环境变量',
      PiAuthSource.modelsJsonCommand => '使用 models.json 中的命令',
      PiAuthSource.processEnv => '留空使用 ${widget.resolved?.authDetail}',
      PiAuthSource.authJsonApiKey => '保存在 auth.json，清空后保存可移除密钥',
      PiAuthSource.modelsJsonLiteral => '保存在 models.json，修改后写入 auth.json',
      _ => r'密钥写入 auth.json，也可填写 $ENV 或命令引用',
    };
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String title = _creating
        ? '新建供应商'
        : (widget.resolved?.displayName ??
              widget.provider?.displayName ??
              _effectiveId);
    final bool busy = _saving || _deleting;
    final String? feedback = _error ?? _testError ?? _testMessage;
    final Set<String> activeProtocols = <String>{
      for (final _ModelDraft draft in _models)
        if (_modelEffectiveApi(draft).isNotEmpty) _modelEffectiveApi(draft),
    };
    return Column(
      key: const ValueKey<String>('ai-provider-editor'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _frame(
          vertical: AppSpacing.md,
          Row(
            spacing: AppSpacing.sm,
            children: <Widget>[
              IconButton(
                tooltip: '返回模型列表',
                onPressed: busy ? null : widget.onCancel,
                icon: const LucideIcon('arrow-left', size: 18),
              ),
              Expanded(
                child: Row(
                  spacing: AppSpacing.sm,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    if (!_creating && widget.authSource.isConfigured)
                      Text(widget.authSource.label, style: _monoMuted(theme)),
                    if (activeProtocols.length > 1)
                      NotemarkNumeric(
                        '${activeProtocols.length} 种协议',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.primary,
                          fontSize: AppTextSize.footnote,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
              if (_deleteAction(context) case final Widget action) action,
            ],
          ),
        ),
        const AiHairlineRule(),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: IgnorePointer(
            ignoring: busy,
            child: NotemarkScrollbar(
              controller: _scroll,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.xxl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: AppLayout.wide),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _connectionSection(),
                        const SizedBox(height: AppSpacing.xxl),
                        const AiHairlineRule(),
                        const SizedBox(height: AppSpacing.xl),
                        _modelHeader(),
                        const SizedBox(height: AppSpacing.md),
                        _modelList(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (feedback != null)
          _frame(
            vertical: AppSpacing.sm,
            NotemarkBanner(
              tone: _error == null && _testError == null
                  ? NotemarkTone.success
                  : NotemarkTone.danger,
              message: feedback,
            ),
          ),
        const AiHairlineRule(),
        _frame(
          vertical: AppSpacing.md,
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              TextButton.icon(
                key: const ValueKey<String>('provider-test-connection'),
                onPressed: busy || _testing ? null : () => _testConnection(),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onSurface,
                ),
                icon: _testing && _testingModelId == null
                    ? _progress()
                    : const LucideIcon('activity', size: 15),
                label: Text(_testing ? '测试中…' : '测试连接'),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                spacing: AppSpacing.sm,
                children: <Widget>[
                  TextButton(
                    onPressed: busy ? null : widget.onCancel,
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    key: const ValueKey<String>('provider-save'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(88, 36),
                      visualDensity: VisualDensity.standard,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: busy || _loadingModels ? null : _save,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _frame(Widget content, {double vertical = AppSpacing.lg}) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: vertical,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppLayout.wide),
          child: SizedBox(width: double.infinity, child: content),
        ),
      ),
    );
  }

  Widget _progress() => const SizedBox.square(
    dimension: 15,
    child: CircularProgressIndicator(strokeWidth: 2),
  );

  TextStyle? _monoMuted(ThemeData theme) => theme.textTheme.bodySmall?.copyWith(
    fontFamily: NotemarkTheme.monoFont,
    fontFamilyFallback: NotemarkTheme.monoFallback,
    fontSize: AppTextSize.footnote,
    color: theme.colorScheme.onSurfaceVariant,
    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
  );

  TextStyle? get _codeStyle => Theme.of(context).textTheme.bodySmall?.copyWith(
    fontFamily: NotemarkTheme.monoFont,
    fontFamilyFallback: NotemarkTheme.monoFallback,
    fontSize: AppTextSize.callout,
    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
  );

  Widget _field(String label, Widget input, {String? help}) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: AppTextSize.footnote,
            fontWeight: FontWeight.w600,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        input,
        if (help != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            help,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: AppTextSize.footnote,
            ),
          ),
        ],
      ],
    );
  }

  InputDecoration _input(String hint, {Widget? suffix}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return InputDecoration(
      hintText: hint,
      isDense: false,
      visualDensity: VisualDensity.standard,
      suffixIcon: suffix,
      suffixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      filled: true,
      fillColor: context.surfaces.subtle,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      constraints: BoxConstraints.tightFor(
        height:
            (MediaQuery.textScalerOf(context).scale(13) * 1.5 + AppSpacing.lg)
                .clamp(38.0, double.infinity),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        borderSide: BorderSide(color: scheme.onSurface.withValues(alpha: 0.07)),
      ),
    );
  }

  Widget _pair(Widget left, Widget right, {required bool stack}) {
    if (stack) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.lg,
        children: <Widget>[left, right],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: AppSpacing.lg,
      children: <Widget>[
        Expanded(child: left),
        Expanded(child: right),
      ],
    );
  }

  Widget _connectionSection() {
    final ThemeData theme = Theme.of(context);
    final PiBuiltinProvider? builtin = _builtin;
    final PiAuthEntry? authEntry =
        widget.service.cachedPiSnapshot?.auth[_effectiveId];
    final List<String> preserved = <String>[
      ...?widget.provider?.extra.keys,
      if (authEntry?.hasEnv == true) 'auth.env',
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool stack = constraints.maxWidth < 536;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.lg,
          children: <Widget>[
            Row(
              spacing: AppSpacing.sm,
              children: <Widget>[
                Text(
                  '连接',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (builtin != null)
                  Flexible(
                    child: Text(
                      'Pi 内置 · ${builtin.name}',
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
            _pair(
              _field(
                '供应商 ID',
                TextField(
                  key: const ValueKey<String>('provider-id'),
                  controller: _id,
                  readOnly: !_creating,
                  style: _codeStyle,
                  onChanged: _creating ? _providerIdChanged : null,
                  decoration: _input(
                    '例如 my-gateway',
                    suffix: _creating
                        ? null
                        : const LucideIcon('lock', size: 15),
                  ),
                ),
              ),
              _field(
                '显示名称',
                TextField(
                  key: const ValueKey<String>('provider-name'),
                  controller: _name,
                  style: theme.textTheme.bodyMedium,
                  decoration: _input(builtin?.name ?? '选填，默认使用供应商 ID'),
                ),
              ),
              stack: stack,
            ),
            _field(
              '服务地址',
              TextField(
                key: const ValueKey<String>('provider-base-url'),
                controller: _baseUrl,
                style: _codeStyle,
                decoration: _input(
                  builtin?.defaultBaseUrl.isNotEmpty == true
                      ? builtin!.defaultBaseUrl
                      : 'https://example.com/v1',
                ),
              ),
            ),
            _pair(
              _field(
                _isOAuth ? '登录凭据' : 'API Key',
                TextField(
                  key: const ValueKey<String>('provider-api-key'),
                  controller: _apiKey,
                  obscureText: _obscureKey,
                  readOnly: _isOAuth,
                  enableSuggestions: false,
                  autocorrect: false,
                  style: _codeStyle,
                  decoration: _input(
                    _isOAuth ? 'OAuth' : '密钥或变量引用',
                    suffix: _isOAuth
                        ? const LucideIcon('shield-check', size: 15)
                        : IconButton(
                            key: const ValueKey<String>(
                              'provider-api-key-visibility',
                            ),
                            tooltip: _obscureKey ? '显示密钥' : '隐藏密钥',
                            onPressed: () =>
                                setState(() => _obscureKey = !_obscureKey),
                            icon: LucideIcon(
                              _obscureKey ? 'eye' : 'eye-off',
                              size: 15,
                            ),
                          ),
                  ),
                ),
                help: _keyHelperText(),
              ),
              Padding(
                padding: EdgeInsets.only(top: stack ? 0 : 22),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        onTap: () =>
                            setState(() => _authHeader = !_authHeader),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Bearer 鉴权头',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                '在 Authorization 中发送密钥',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: AppTextSize.footnote,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    AiCompactSwitch(
                      value: _authHeader,
                      onChanged: (bool value) =>
                          setState(() => _authHeader = value),
                    ),
                  ],
                ),
              ),
              stack: stack,
            ),
            if (preserved.isNotEmpty)
              Text(
                '原样保留  ·  ${preserved.join(', ')}',
                style: _monoMuted(theme),
              ),
          ],
        );
      },
    );
  }

  Widget _modelHeader() {
    final ThemeData theme = Theme.of(context);
    final bool useCatalog = _isBuiltin && _models.isEmpty;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.sm,
          children: <Widget>[
            Text(
              '聊天模型',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (_models.isNotEmpty)
              NotemarkNumeric(
                '${_models.length}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            TextButton.icon(
              key: const ValueKey<String>('provider-fetch-models'),
              onPressed: _loadingModels
                  ? null
                  : () => _fetchModels(fromPi: useCatalog),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.onSurfaceVariant,
              ),
              icon: _loadingModels
                  ? _progress()
                  : const LucideIcon('list', size: 15),
              label: Text(useCatalog ? '从 Pi 目录选择' : '从接口添加'),
            ),
            OutlinedButton.icon(
              key: const ValueKey<String>('provider-add-model'),
              onPressed: () => _addModel(),
              icon: const LucideIcon('plus', size: 15),
              label: const Text('添加模型'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _modelList() {
    if (_models.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: _isBuiltin
            ? _field(
                '内置模型 ID',
                TextField(
                  key: const ValueKey<String>('provider-default-model'),
                  controller: _defaultModelId,
                  style: _codeStyle,
                  decoration: _input('填写 Pi 内置模型 ID'),
                ),
                help: '填写后设为新会话默认模型，留空沿用当前设置。',
              )
            : Text(
                '暂无聊天模型，可点「从接口添加」或「添加模型」。',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const AiHairlineRule(),
        for (final (int index, _ModelDraft draft)
            in _models.indexed) ...<Widget>[
          _modelEntry(index, draft),
          const AiHairlineRule(),
        ],
      ],
    );
  }

  Widget _modelEntry(int index, _ModelDraft draft) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final bool hasBaseUrlOverride = draft.baseUrl.text.trim().isNotEmpty;
    final bool isTestingThis =
        _testing &&
        _testingModelId == draft.id.text.trim() &&
        draft.id.text.trim().isNotEmpty;

    final String currentApi = draft.api.trim().isEmpty
        ? _fallbackProviderApi
        : draft.api.trim();
    final List<({String value, String label})> apiItems =
        <({String value, String label})>[
          ...piApiOptions,
          if (!piApiOptions.any((item) => item.value == currentApi))
            (value: currentApi, label: currentApi),
        ];

    final Widget protocolSelect = DropdownButtonFormField<String>(
      key: ValueKey<String>('provider-model-api-$index-$currentApi'),
      initialValue: currentApi,
      isExpanded: true,
      style: theme.textTheme.bodySmall?.copyWith(
        fontSize: AppTextSize.footnote,
        color: scheme.onSurface,
      ),
      icon: const LucideIcon('chevron-down', size: 14),
      decoration: _input('接口协议'),
      items: <DropdownMenuItem<String>>[
        for (final option in apiItems)
          DropdownMenuItem<String>(
            value: option.value,
            child: Text(option.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (String? value) {
        if (value == null) return;
        setState(() => draft.api = value);
      },
    );

    final Widget testBtn = IconButton(
      key: ValueKey<String>('provider-model-test-$index'),
      tooltip: '测试此模型连接',
      onPressed: _saving || _deleting || _testing
          ? null
          : () => _testConnection(draft),
      icon: isTestingThis
          ? _progress()
          : LucideIcon('activity', size: 15, color: muted),
    );
    final Widget advBtn = IconButton(
      key: ValueKey<String>('provider-model-advanced-$index'),
      tooltip: draft.showAdvanced ? '收起覆盖设置' : '独立地址与保留项',
      onPressed: () =>
          setState(() => draft.showAdvanced = !draft.showAdvanced),
      icon: LucideIcon(
        draft.showAdvanced ? 'chevron-up' : 'sliders-horizontal',
        size: 15,
        color: hasBaseUrlOverride ? scheme.primary : muted,
      ),
    );
    final Widget remove = IconButton(
      key: ValueKey<String>('provider-model-remove-$index'),
      tooltip: '移除模型',
      onPressed: () => _removeModel(index),
      icon: LucideIcon('trash-2', size: 15, color: muted),
    );

    final Widget capabilities = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.xs,
      children: <Widget>[
        _capability('文本', draft.textInput, (bool v) => draft.textInput = v),
        _capability('图片', draft.imageInput, (bool v) => draft.imageInput = v),
        _capability('推理', draft.reasoning, (bool v) => draft.reasoning = v),
      ],
    );

    return Material(
      key: ObjectKey(draft),
      color: Colors.transparent,
      child: Padding(
        key: ValueKey<String>('provider-model-card-$index'),
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool wide =
                constraints.maxWidth >= 820 &&
                MediaQuery.textScalerOf(context).scale(13) <= 16;

            Widget input(
              String label,
              String name,
              TextEditingController controller,
              String hint,
            ) {
              return _field(
                label,
                Semantics(
                  label: label,
                  child: TextField(
                    key: ValueKey<String>('provider-model-$name-$index'),
                    controller: controller,
                    style: name == 'name'
                        ? theme.textTheme.bodySmall
                        : _codeStyle,
                    decoration: _input(hint),
                  ),
                ),
              );
            }

            final Widget advancedBlock = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpacing.sm,
              children: <Widget>[
                _field(
                  '独立服务地址（选填，覆盖供应商地址）',
                  TextField(
                    key: ValueKey<String>('provider-model-base-url-$index'),
                    controller: draft.baseUrl,
                    style: _codeStyle,
                    onChanged: (_) => setState(() {}),
                    decoration: _input(
                      _probeBaseUrl.isNotEmpty
                          ? '默认继承 $_probeBaseUrl'
                          : 'https://example.com/v1',
                    ),
                  ),
                ),
                if (draft.base.extra.isNotEmpty)
                  Text(
                    '原样保留  ·  ${draft.base.extra.keys.join(', ')}',
                    style: _monoMuted(theme),
                  ),
              ],
            );

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpacing.md,
              children: <Widget>[
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    spacing: AppSpacing.md,
                    children: <Widget>[
                      Expanded(
                        flex: 3,
                        child: input('模型 ID', 'id', draft.id, '模型 ID'),
                      ),
                      Expanded(
                        flex: 2,
                        child: input('显示名称', 'name', draft.name, '选填'),
                      ),
                      SizedBox(
                        width: 192,
                        child: _field('接口协议', protocolSelect),
                      ),
                      SizedBox(
                        width: 92,
                        child: input(
                          '上下文',
                          'context',
                          draft.contextWindow,
                          '128000',
                        ),
                      ),
                      SizedBox(
                        width: 92,
                        child: input(
                          '最大输出',
                          'max-tokens',
                          draft.maxTokens,
                          '16384',
                        ),
                      ),
                    ],
                  )
                else ...<Widget>[
                  _pair(
                    input('模型 ID', 'id', draft.id, '模型 ID'),
                    input('显示名称', 'name', draft.name, '选填'),
                    stack: constraints.maxWidth < 400,
                  ),
                  _pair(
                    _field('接口协议', protocolSelect),
                    _pair(
                      input('上下文', 'context', draft.contextWindow, '128000'),
                      input('最大输出', 'max-tokens', draft.maxTokens, '16384'),
                      stack: false,
                    ),
                    stack: constraints.maxWidth < 500,
                  ),
                ],
                Row(
                  children: <Widget>[
                    Expanded(child: capabilities),
                    if (hasBaseUrlOverride && !draft.showAdvanced)
                      Padding(
                        padding: const EdgeInsets.only(right: AppSpacing.sm),
                        child: Text(
                          '独立地址',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: AppTextSize.footnote,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    testBtn,
                    advBtn,
                    remove,
                  ],
                ),
                if (draft.showAdvanced)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: advancedBlock,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _capability(String label, bool value, ValueChanged<bool> update) {
    void toggle() => setState(() => update(!value));
    return InkWell(
      onTap: toggle,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Checkbox(
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            value: value,
            onChanged: (_) => toggle(),
          ),
          Text(label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

class _ModelDraft {
  _ModelDraft({
    required this.base,
    required this.id,
    required this.name,
    required this.api,
    required this.baseUrl,
    required this.contextWindow,
    required this.maxTokens,
    required this.textInput,
    required this.imageInput,
    required this.reasoning,
    required this.showAdvanced,
  });

  final PiModelEntry base;
  final TextEditingController id;
  final TextEditingController name;
  String api;
  final TextEditingController baseUrl;
  final TextEditingController contextWindow;
  final TextEditingController maxTokens;
  bool textInput;
  bool imageInput;
  bool reasoning;
  bool showAdvanced;

  bool get isBlank =>
      id.text.isEmpty &&
      name.text.isEmpty &&
      baseUrl.text.isEmpty &&
      contextWindow.text == '128000' &&
      maxTokens.text == '16384' &&
      textInput &&
      imageInput &&
      !reasoning;

  factory _ModelDraft.empty({
    String id = '',
    String api = 'openai-completions',
  }) => _ModelDraft(
    base: PiModelEntry(id: id),
    id: TextEditingController(text: id),
    name: TextEditingController(),
    api: api,
    baseUrl: TextEditingController(),
    contextWindow: TextEditingController(text: '128000'),
    maxTokens: TextEditingController(text: '16384'),
    textInput: true,
    imageInput: true,
    reasoning: false,
    showAdvanced: false,
  );

  factory _ModelDraft.fromEntry(
    PiModelEntry entry, {
    required String fallbackApi,
  }) {
    final String ownBaseUrl = entry.baseUrl?.trim() ?? '';
    final String ownApi = entry.api?.trim() ?? '';
    return _ModelDraft(
      base: entry,
      id: TextEditingController(text: entry.id),
      name: TextEditingController(text: entry.name ?? ''),
      api: ownApi.isNotEmpty ? ownApi : fallbackApi,
      baseUrl: TextEditingController(text: ownBaseUrl),
      contextWindow: TextEditingController(text: '${entry.contextWindow}'),
      maxTokens: TextEditingController(text: '${entry.maxTokens}'),
      textInput: entry.input.isEmpty || entry.input.contains(aiInputTypeText),
      imageInput: entry.input.contains(aiInputTypeImage),
      reasoning: entry.reasoning,
      showAdvanced: ownBaseUrl.isNotEmpty,
    );
  }

  ({PiModelEntry? entry, String? error}) toEntry({
    required String existingProviderApi,
  }) {
    final String modelId = id.text.trim();
    if (modelId.isEmpty) {
      return (entry: null, error: '模型 ID 不能为空');
    }
    final int? ctx = parseTokenCount(contextWindow.text);
    final int? out = parseTokenCount(maxTokens.text);
    if (ctx == null) {
      return (entry: null, error: '上下文窗口格式无效（如 128000、1M）');
    }
    if (out == null) {
      return (entry: null, error: '最大输出格式无效（如 16384、128000）');
    }
    final String chosenApi = api.trim();
    final bool sameAsExistingProviderApi =
        existingProviderApi.isNotEmpty &&
        chosenApi == existingProviderApi &&
        (base.api?.trim().isEmpty ?? true);
    final String nextBaseUrl = baseUrl.text.trim();
    final List<String> input = <String>[
      if (textInput) aiInputTypeText,
      if (imageInput) aiInputTypeImage,
    ];
    return (
      entry: base.copyWith(
        id: modelId,
        name: name.text.trim(),
        clearName: name.text.trim().isEmpty,
        api: sameAsExistingProviderApi ? null : chosenApi,
        clearApi: sameAsExistingProviderApi || chosenApi.isEmpty,
        baseUrl: nextBaseUrl,
        clearBaseUrl: nextBaseUrl.isEmpty,
        contextWindow: ctx,
        maxTokens: out,
        input: input.isEmpty ? const <String>[aiInputTypeText] : input,
        reasoning: reasoning,
      ),
      error: null,
    );
  }

  void dispose() {
    id.dispose();
    name.dispose();
    baseUrl.dispose();
    contextWindow.dispose();
    maxTokens.dispose();
  }
}
