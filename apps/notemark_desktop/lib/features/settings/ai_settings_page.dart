import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../assistant/assistant_capability_settings_dialog.dart';
import '../assistant/assistant_mcp_settings_dialog.dart';
import '../assistant/assistant_memory_settings_view.dart';
import '../assistant/assistant_permission_panel.dart';
import '../assistant/assistant_pi_compat_settings_view.dart';
import '../assistant/assistant_service.dart';
import '../assistant/assistant_settings_dialogs.dart';
import '../assistant/assistant_token_usage_view.dart';
import 'ai_display_helpers.dart';
import 'ai_provider_editor_page.dart';

/// AI 设置一级标签：单层平铺短词，不再叠加二级胶囊导航条。
enum AiSettingsTab {
  models('模型'),
  session('会话'),
  mcp('MCP'),
  skills('技能'),
  tools('工具'),
  extensions('扩展'),
  memory('记忆'),
  usage('用量');

  const AiSettingsTab(this.label);

  final String label;
}

/// AI 设置整页：模型 / 会话 / MCP / 技能 / 工具 / 扩展 / 记忆 / 用量。
///
/// 采用单层短词标签与 1px 发丝线台账，避免多层导航堆叠与弹窗套弹窗。
class AiSettingsPage extends ConsumerStatefulWidget {
  const AiSettingsPage({super.key, this.initialTab = AiSettingsTab.models});

  final AiSettingsTab initialTab;

  @override
  ConsumerState<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends ConsumerState<AiSettingsPage> {
  PiProviderConfigSnapshot _snapshot = const PiProviderConfigSnapshot();
  List<AiProviderProfile> _profiles = <AiProviderProfile>[];
  bool _profilesLoading = true;
  String? _profilesError;
  AiProviderConfig? _config;
  String _instructions = '';
  PiResolvedProvider? _editingResolved;
  bool _creating = false;
  int _loadToken = 0;

  // 模型列表过滤态（仅在多协议或模型数量较多时显示控件）。
  String _protocolFilter = '';
  final TextEditingController _modelSearch = TextEditingController();
  String _modelQuery = '';

  @override
  void initState() {
    super.initState();
    final PiProviderConfigSnapshot? cachedSnapshot = _service.cachedPiSnapshot;
    if (cachedSnapshot != null) _snapshot = cachedSnapshot;
    final List<AiProviderProfile>? cached = _service.cachedProviderProfiles;
    if (cached != null) {
      _profiles = cached;
      _profilesLoading = false;
    }
    _config = _service.cachedActiveConfig;
    _instructions = _service.cachedInstructions ?? '';
    _modelSearch.addListener(() {
      final String next = _modelSearch.text.trim().toLowerCase();
      if (next != _modelQuery && mounted) {
        setState(() => _modelQuery = next);
      }
    });
    unawaited(_reloadProfiles());
  }

  @override
  void dispose() {
    _modelSearch.dispose();
    super.dispose();
  }

  AssistantService get _service => ref.read(assistantServiceProvider);

  Future<void> _reloadProfiles({bool forceDisk = false}) async {
    final int token = ++_loadToken;
    try {
      final PiProviderConfigSnapshot snapshot = forceDisk
          ? await _service.reloadPiProviderSnapshot()
          : await _service.loadPiProviderSnapshot();
      final List<AiProviderProfile> profiles = snapshot
          .toProviderProfiles()
          .profiles;
      if (!mounted || token != _loadToken) return;
      setState(() {
        _snapshot = snapshot;
        _profiles = profiles;
        _profilesLoading = false;
        _profilesError = snapshot.warnings.isEmpty
            ? null
            : snapshot.warnings.join('\n');
      });
    } on Object catch (error) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _profilesLoading = false;
        _profilesError = '读取 Pi 供应商配置失败：$error';
      });
    }
  }

  Future<void> _setDefaultModel(String providerId, String modelId) async {
    try {
      await _service.setPiDefaultModel(
        providerId: providerId,
        modelId: modelId,
      );
      await _reloadProfiles();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _profilesError = '设为默认模型失败：$error');
    }
  }

  Future<void> _setDefaultThinkingLevel(
    ({String providerId, String modelId}) defaultModel,
    String level,
  ) async {
    try {
      await _service.setPiDefaultModel(
        providerId: defaultModel.providerId,
        modelId: defaultModel.modelId,
        thinkingLevel: level,
      );
      await _reloadProfiles();
      if (!mounted) return;
      NotemarkToast.show(context, '默认推理强度已更新', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '更新推理强度失败：$error', tone: NotemarkTone.danger);
    }
  }

  Future<void> _saveConfig(AiProviderConfig updated) async {
    try {
      await _service.saveAssistantSettings(updated.toAssistantSettings());
      if (!mounted) return;
      NotemarkToast.show(context, '已保存', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存失败：$error', tone: NotemarkTone.danger);
    }
  }

  Future<void> _saveInstructions(String value) async {
    try {
      await _service.saveInstructions(value);
      if (!mounted) return;
      NotemarkToast.show(context, '全局规则已保存', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存失败：$error', tone: NotemarkTone.danger);
    }
  }

  Future<void> _importProfiles() async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'AI 配置 JSON', extensions: <String>['json']),
      ],
    );
    if (file == null) return;
    try {
      final String raw = await file.readAsString();
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        if (!mounted) return;
        setState(() => _profilesError = '配置文件格式不正确：需要一个 JSON 对象。');
        return;
      }
      final AiProviderProfilesImportResult result = await _service
          .importProfilesJson(decoded);
      await _reloadProfiles(forceDisk: true);
      if (!mounted) return;
      NotemarkToast.show(
        context,
        '导入完成：新增 ${result.addedCount} 个，合并 ${result.mergedCount} 个',
        tone: NotemarkTone.success,
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _profilesError = '导入失败：$error');
    }
  }

  Future<void> _exportProfiles() async {
    final Map<String, dynamic> data = await _service.exportProfilesJson();
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: 'models.json',
      acceptedTypeGroups: <XTypeGroup>[
        const XTypeGroup(label: 'Pi models.json', extensions: <String>['json']),
      ],
    );
    if (location == null) return;
    await XFile.fromData(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(data)),
      mimeType: 'application/json',
    ).saveTo(location.path);
    if (!mounted) return;
    NotemarkToast.show(
      context,
      '已导出 models.json（不含密钥）',
      tone: NotemarkTone.success,
    );
  }

  Future<void> _copyAgentDir() async {
    final String path = _agentDirectory;
    if (path.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: path));
    if (!mounted) return;
    NotemarkToast.show(context, '已复制 Pi 目录路径', tone: NotemarkTone.success);
  }

  String get _agentDirectory => _snapshot.agentDirectory.isEmpty
      ? _service.piGlobalAgentDirectory
      : _snapshot.agentDirectory;

  Future<void> _loginChatGpt() async {
    final ChatGptAuthResult? result = await showNotemarkDialog<ChatGptAuthResult>(
      context: context,
      builder: (BuildContext context) =>
          AssistantChatGptLoginDialog(service: _service),
    );
    if (result == null || !mounted) return;
    await _reloadProfiles(forceDisk: true);
    if (!mounted) return;
    final PiResolvedProvider? account = _snapshot.configuredProviders
        .where((PiResolvedProvider item) => item.id == 'openai-codex')
        .firstOrNull;
    if (account == null || account.authSource != PiAuthSource.authJsonOAuth) {
      setState(() => _profilesError = '未读取到 ChatGPT 的 Pi 登录凭据。');
      return;
    }
    if (account.models.isEmpty && !account.isDefaultProvider) _edit(account);
    NotemarkToast.show(context, 'ChatGPT 已登录', tone: NotemarkTone.success);
  }

  Future<void> _saveCompactionSettings(PiCompactionSettings next) async {
    try {
      await _service.savePiCompactionSettings(next);
      await _reloadProfiles(forceDisk: true);
      if (!mounted) return;
      NotemarkToast.show(context, '压缩设置已保存', tone: NotemarkTone.success);
    } on Object catch (error) {
      if (!mounted) return;
      NotemarkToast.show(context, '保存失败：$error', tone: NotemarkTone.danger);
    }
  }

  Future<void> _openPermissions(AiProviderConfig config) async {
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext context) => AssistantPermissionPanel(
        config: config,
        showPreferencesButton: false,
        onSave: (AiProviderConfig updated) =>
            _service.saveAssistantSettings(updated.toAssistantSettings()),
      ),
    );
  }

  void _edit(PiResolvedProvider provider) {
    setState(() => _editingResolved = provider);
  }

  void _closeEditor() {
    setState(() {
      _editingResolved = null;
      _creating = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<AssistantSettingsSnapshot>>(
      assistantSettingsProvider,
      (_, AsyncValue<AssistantSettingsSnapshot> next) {
        final AssistantSettingsSnapshot? settings = next.asData?.value;
        if (settings != null) {
          _config = settings.config;
          _instructions = settings.instructions;
        }
        if (next.hasValue) unawaited(_reloadProfiles());
      },
    );
    final AssistantSettingsSnapshot? snapshot = ref
        .watch(assistantSettingsProvider)
        .asData
        ?.value;
    final String instructions =
        snapshot?.instructions ?? _service.cachedInstructions ?? _instructions;
    final AiProviderConfig? config =
        snapshot?.config ?? _config ?? _service.cachedActiveConfig;
    final bool editing = _editingResolved != null || _creating;
    final String? editingId = _editingResolved?.id;
    final Widget content = editing
        ? AiProviderEditorPage(
            key: ValueKey<String>(
              'ai-provider-editor-${_creating ? 'new' : editingId ?? ''}',
            ),
            service: _service,
            provider: _editingResolved?.entry,
            resolved: _editingResolved,
            initialApiKey:
                (editingId == null ||
                    _editingResolved?.authSource == PiAuthSource.authJsonOAuth)
                ? ''
                : _snapshot.rawApiKeyFor(editingId),
            authSource: (_creating || editingId == null)
                ? PiAuthSource.none
                : _snapshot.authSourceFor(editingId),
            canDelete:
                !_creating &&
                editingId != null &&
                (_snapshot.providers.containsKey(editingId) ||
                    (_snapshot.auth[editingId]?.isApiKey ?? false)),
            onCancel: _closeEditor,
            onDeleted: () {
              _closeEditor();
              unawaited(_reloadProfiles(forceDisk: true));
              NotemarkToast.show(
                context,
                'Pi 供应商已删除',
                tone: NotemarkTone.success,
              );
            },
            onSaved: () {
              _closeEditor();
              unawaited(_reloadProfiles(forceDisk: true));
              NotemarkToast.show(
                context,
                'Pi 配置已保存',
                tone: NotemarkTone.success,
              );
            },
          )
        : DefaultTabController(
            length: AiSettingsTab.values.length,
            initialIndex: widget.initialTab.index,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _tabBar(context),
                Expanded(
                  child: TabBarView(
                    children: <Widget>[
                      _modelsTab(context),
                      _sessionTab(context, config, instructions),
                      AssistantMcpSettingsView(
                        service: _service,
                        footer: config == null
                            ? null
                            : _extensionToolsPanel(context, config),
                      ),
                      config == null
                          ? _configPending(context)
                          : AssistantCapabilitySettingsView(
                              key: const ValueKey<String>(
                                'ai-capability-skills',
                              ),
                              config: config,
                              service: _service,
                              skills: true,
                              onSaved: (AiProviderConfig updated) =>
                                  unawaited(_saveConfig(updated)),
                            ),
                      config == null
                          ? _configPending(context)
                          : AssistantCapabilitySettingsView(
                              key: const ValueKey<String>(
                                'ai-capability-tools',
                              ),
                              config: config,
                              service: _service,
                              skills: false,
                              onSaved: (AiProviderConfig updated) =>
                                  unawaited(_saveConfig(updated)),
                            ),
                      config == null
                          ? _configPending(context)
                          : AssistantPiCompatSettingsView(
                              key: const ValueKey<String>('ai-pi-compat'),
                              config: config,
                              service: _service,
                              onSaved: (AiProviderConfig updated) =>
                                  unawaited(_saveConfig(updated)),
                            ),
                      _memoryTab(context, config),
                      const _AiTokenUsageTab(),
                    ],
                  ),
                ),
              ],
            ),
          );
    return NotemarkFadeSwitcher(child: content);
  }

  Widget _tabBar(BuildContext context) {
    return NotemarkTabBar(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      tabs: <Widget>[
        for (final AiSettingsTab tab in AiSettingsTab.values)
          Tab(height: 40, text: tab.label),
      ],
    );
  }

  // ── 1. 模型（全宽台账 + 顶部默认模型主轴）─────────────────────────────

  Widget _modelsTab(BuildContext context) {
    final List<PiResolvedProvider> configured = _snapshot.configuredProviders;
    final List<PiResolvedProvider> envReady = _snapshot.envReadyProviders;
    final ({String providerId, String modelId})? defaultModel =
        _snapshot.resolvedDefaultModel;
    final bool loading = _profilesLoading && configured.isEmpty;

    final List<String> allProtocols = _collectProtocols(configured);
    final String activeFilter =
        allProtocols.contains(_protocolFilter) ? _protocolFilter : '';
    final int totalModels = configured.fold<int>(
      0,
      (int sum, PiResolvedProvider p) => sum + p.models.length,
    );

    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.wide,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _modelsHeader(context),
          if (_profilesError != null) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            NotemarkBanner(
              tone: _snapshot.warnings.isNotEmpty
                  ? NotemarkTone.warning
                  : NotemarkTone.danger,
              message: _profilesError!,
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          const AiHairlineRule(),
          _defaultModelMasthead(context, defaultModel, loading: loading),
          const AiHairlineRule(),
          const SizedBox(height: AppSpacing.xl),
          _ledgerToolbar(
            context,
            providerCount: configured.length,
            loading: loading,
            allProtocols: allProtocols,
            activeFilter: activeFilter,
            showSearch: totalModels >= 8,
          ),
          const SizedBox(height: AppSpacing.sm),
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            child: KeyedSubtree(
              key: ValueKey<String>(
                loading
                    ? 'models-loading'
                    : configured.isEmpty
                    ? 'models-empty'
                    : 'models-list',
              ),
              child: loading
                  ? const _ProviderLedgerSkeleton()
                  : configured.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                      child: NotemarkEmptyState(
                        icon: LucideIcon('cloud'),
                        title: '还没有 Pi 供应商',
                        message: '新建供应商，或在 Pi CLI 登录后点右上角重新读取。',
                        compact: true,
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: AppSpacing.xl,
                      children: <Widget>[
                        for (final PiResolvedProvider provider in configured)
                          if (_providerMatchesFilter(
                            provider,
                            activeFilter,
                            _modelQuery,
                            defaultModel,
                          ))
                            _providerSection(
                              context,
                              provider,
                              defaultModel,
                              activeFilter: activeFilter,
                              query: _modelQuery,
                            ),
                      ],
                    ),
            ),
          ),
          if (envReady.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.xxl),
            const AiHairlineRule(),
            const SizedBox(height: AppSpacing.lg),
            _sectionLabel(context, '环境变量就绪', count: envReady.length),
            const SizedBox(height: AppSpacing.sm),
            for (final (int i, PiResolvedProvider provider) in envReady.indexed)
              ...[
                if (i > 0) const AiHairlineRule(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  child: Row(
                    spacing: AppSpacing.md,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              provider.displayName,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w500),
                            ),
                            Text(
                              provider.authDetail,
                              style: _monoMuted(context),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        key: ValueKey<String>('ai-provider-${provider.id}'),
                        onPressed: () => _edit(provider),
                        child: const Text('配置'),
                      ),
                    ],
                  ),
                ),
              ],
          ],
        ],
      ),
    );
  }

  List<String> _collectProtocols(List<PiResolvedProvider> providers) {
    final List<String> result = <String>[];
    final Set<String> seen = <String>{};
    for (final PiResolvedProvider provider in providers) {
      for (final String api in provider.distinctEffectiveApis) {
        if (api.isNotEmpty && seen.add(api)) result.add(api);
      }
    }
    return result;
  }

  bool _providerMatchesFilter(
    PiResolvedProvider provider,
    String protocolFilter,
    String query,
    ({String providerId, String modelId})? defaultModel,
  ) {
    if (protocolFilter.isEmpty && query.isEmpty) return true;
    final bool providerHit =
        query.isNotEmpty &&
        (provider.displayName.toLowerCase().contains(query) ||
            provider.id.toLowerCase().contains(query));
    if (provider.models.isEmpty) {
      final bool apiMatch =
          protocolFilter.isEmpty || provider.effectiveApi == protocolFilter;
      if (!apiMatch) return false;
      if (query.isEmpty || providerHit) return true;
      return defaultModel?.providerId == provider.id &&
          defaultModel!.modelId.toLowerCase().contains(query);
    }
    return provider.models.any(
      (PiModelEntry model) =>
          _modelMatchesFilter(provider, model, protocolFilter, query),
    );
  }

  bool _modelMatchesFilter(
    PiResolvedProvider provider,
    PiModelEntry model,
    String protocolFilter,
    String query,
  ) {
    if (protocolFilter.isNotEmpty &&
        provider.effectiveApiFor(model) != protocolFilter) {
      return false;
    }
    if (query.isEmpty) return true;
    return model.displayName.toLowerCase().contains(query) ||
        model.id.toLowerCase().contains(query) ||
        provider.displayName.toLowerCase().contains(query) ||
        provider.id.toLowerCase().contains(query) ||
        provider.effectiveApiFor(model).toLowerCase().contains(query);
  }

  Widget _modelsHeader(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String path = _agentDirectory;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool narrow = constraints.maxWidth < 600;
        final Widget title = Text(
          '模型与供应商',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: 24,
            fontWeight: FontWeight.w500,
            letterSpacing: -0.4,
            color: scheme.onSurface,
          ),
        );
        final Widget actions = Wrap(
          alignment: narrow ? WrapAlignment.start : WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            IconButton(
              key: const ValueKey<String>('ai-profiles-reload'),
              tooltip: '重新读取 Pi 配置',
              onPressed: () => _reloadProfiles(forceDisk: true),
              icon: LucideIcon(
                'refresh-cw',
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ),
            TextButton.icon(
              key: const ValueKey<String>('ai-chatgpt-login'),
              onPressed: _loginChatGpt,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurface,
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              ),
              icon: const LucideIcon('shield-check', size: 15),
              label: const Text('ChatGPT 登录'),
            ),
            PopupMenuButton<String>(
              key: const ValueKey<String>('ai-profiles-more'),
              tooltip: '更多操作',
              icon: LucideIcon(
                'ellipsis',
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              onSelected: (String action) {
                switch (action) {
                  case 'import':
                    unawaited(_importProfiles());
                  case 'export':
                    unawaited(_exportProfiles());
                  case 'copy-path':
                    unawaited(_copyAgentDir());
                }
              },
              itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
                const PopupMenuItem<String>(
                  key: ValueKey<String>('ai-profiles-import'),
                  value: 'import',
                  child: Text('导入 models.json'),
                ),
                const PopupMenuItem<String>(
                  key: ValueKey<String>('ai-profiles-export'),
                  value: 'export',
                  child: Text('导出 models.json'),
                ),
                if (path.isNotEmpty) ...<PopupMenuEntry<String>>[
                  const PopupMenuDivider(),
                  PopupMenuItem<String>(
                    value: 'copy-path',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Text('复制 Pi 目录路径'),
                        Text(
                          path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _monoMuted(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(width: AppSpacing.xs),
            FilledButton.icon(
              key: const ValueKey<String>('ai-profiles-new'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 34),
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => setState(() => _creating = true),
              icon: const LucideIcon('plus', size: 15),
              label: const Text('新建供应商'),
            ),
          ],
        );

        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.md,
            children: <Widget>[title, actions],
          );
        }
        return Row(
          children: <Widget>[
            Expanded(child: title),
            const SizedBox(width: AppSpacing.md),
            actions,
          ],
        );
      },
    );
  }

  /// 默认模型主轴：单行呈现默认模型、真实解析协议、上下文窗口与内联推理强度选择。
  Widget _defaultModelMasthead(
    BuildContext context,
    ({String providerId, String modelId})? defaultModel, {
    required bool loading,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;

    if (defaultModel == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        child: Row(
          children: <Widget>[
            Text(
              '默认模型',
              style: _eyebrowStyle(theme),
            ),
            const SizedBox(width: AppSpacing.lg),
            Text(
              loading ? '正在读取 Pi 配置…' : '尚未设置，请在下方选择一个模型',
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
            ),
          ],
        ),
      );
    }

    final PiProviderEntry? providerEntry =
        _snapshot.providers[defaultModel.providerId];
    final PiModelEntry? modelEntry = _snapshot.modelEntryOf(
      defaultModel.providerId,
      defaultModel.modelId,
    );
    final PiResolvedProvider? resolved = _snapshot.configuredProviders
        .where((PiResolvedProvider p) => p.id == defaultModel.providerId)
        .firstOrNull;
    final String effectiveApi = _snapshot.effectiveApiOf(
      defaultModel.providerId,
      defaultModel.modelId,
    );
    final bool apiOverridden =
        modelEntry?.api?.trim().isNotEmpty == true &&
        providerEntry?.api?.trim().isNotEmpty == true &&
        modelEntry!.api!.trim() != providerEntry!.api!.trim();
    final String providerLabel =
        resolved?.displayName ?? defaultModel.providerId;
    final String modelLabel = modelEntry?.displayName ?? defaultModel.modelId;
    final String fullRef = formatPiModelRef(
      defaultModel.providerId,
      defaultModel.modelId,
    );
    final List<AiReasoningLevel> levels = modelEntry != null
        ? reasoningLevelsFromPiMap(modelEntry.thinkingLevelMap)
        : aiDefaultReasoningLevels;
    final String currentEffort =
        _snapshot.settings.defaultThinkingLevel.trim();
    final List<String> effortValues = <String>[
      '',
      for (final AiReasoningLevel level in levels) level.level,
      if (currentEffort.isNotEmpty &&
          !levels.any((AiReasoningLevel l) => l.level == currentEffort))
        currentEffort,
    ];

    final Widget summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text('默认模型', style: _eyebrowStyle(theme)),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: <Widget>[
            Text(
              '$providerLabel  /  $modelLabel',
              style: theme.textTheme.titleMedium?.copyWith(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
                color: scheme.onSurface,
              ),
            ),
            if (effectiveApi.isNotEmpty)
              AiProtocolTag(
                api: effectiveApi,
                overridden: apiOverridden,
                compact: true,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.md,
          runSpacing: 2,
          children: <Widget>[
            SelectableText(
              fullRef,
              style: _monoMuted(context),
            ),
            if (modelEntry != null)
              Tooltip(
                message:
                    '上下文 ${formatExactTokens(modelEntry.contextWindow)} tokens · '
                    '输出 ${formatExactTokens(modelEntry.maxTokens)} tokens',
                child: NotemarkNumeric(
                  '${formatTokenDisplay(modelEntry.contextWindow)} 上下文 · '
                  '${formatTokenDisplay(modelEntry.maxTokens)} 输出',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: AppTextSize.footnote,
                    color: muted,
                  ),
                ),
              ),
          ],
        ),
      ],
    );

    final Widget thinkingPicker = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.sm,
      children: <Widget>[
        Text(
          '推理强度',
          style: _eyebrowStyle(theme),
        ),
        PopupMenuButton<String>(
          key: const ValueKey<String>('ai-default-thinking-level'),
          tooltip: '默认推理强度（写入 settings.json）',
          onSelected: (String value) =>
              unawaited(_setDefaultThinkingLevel(defaultModel, value)),
          itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
            for (final String option in effortValues)
              PopupMenuItem<String>(
                value: option,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        option.isEmpty ? '跟随模型默认' : option,
                        style: const TextStyle(
                          fontFamily: NotemarkTheme.monoFont,
                          fontFamilyFallback: NotemarkTheme.monoFallback,
                        ),
                      ),
                    ),
                    if (option == currentEffort)
                      LucideIcon('check', size: 15, color: scheme.primary),
                  ],
                ),
              ),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: context.surfaces.subtle,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.xs,
              children: <Widget>[
                Text(
                  currentEffort.isEmpty ? '默认' : currentEffort,
                  style: TextStyle(
                    fontFamily: NotemarkTheme.monoFont,
                    fontFamilyFallback: NotemarkTheme.monoFallback,
                    fontSize: AppTextSize.footnote,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
                LucideIcon('chevron-down', size: 14, color: muted),
              ],
            ),
          ),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          if (constraints.maxWidth < 640) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.md,
              children: <Widget>[summary, thinkingPicker],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(child: summary),
              const SizedBox(width: AppSpacing.xl),
              thinkingPicker,
            ],
          );
        },
      ),
    );
  }

  Widget _ledgerToolbar(
    BuildContext context, {
    required int providerCount,
    required bool loading,
    required List<String> allProtocols,
    required String activeFilter,
    required bool showSearch,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool showProtocolFilters = allProtocols.length > 1;
    final Widget heading = _sectionLabel(
      context,
      '供应商',
      count: loading ? null : providerCount,
    );
    final Widget? filterChips = showProtocolFilters
        ? Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              _protocolFilterPill(
                context,
                key: const ValueKey<String>('ai-protocol-filter-all'),
                label: '全部',
                selected: activeFilter.isEmpty,
                onTap: () => setState(() => _protocolFilter = ''),
              ),
              for (final String api in allProtocols)
                _protocolFilterPill(
                  context,
                  key: ValueKey<String>('ai-protocol-filter-$api'),
                  label: piApiShortLabel(api),
                  selected: activeFilter == api,
                  onTap: () => setState(
                    () => _protocolFilter = activeFilter == api ? '' : api,
                  ),
                ),
            ],
          )
        : null;
    final Widget? searchBox = showSearch
        ? SizedBox(
            width: 200,
            child: TextField(
              key: const ValueKey<String>('ai-model-search'),
              controller: _modelSearch,
              style: theme.textTheme.bodySmall,
              decoration: InputDecoration(
                hintText: '筛选模型或协议…',
                isDense: true,
                filled: true,
                fillColor: context.surfaces.subtle,
                prefixIcon: Padding(
                  padding: const EdgeInsets.only(left: 10, right: 6),
                  child: LucideIcon(
                    'search',
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 0,
                  minHeight: 0,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          )
        : null;

    if (filterChips == null && searchBox == null) return heading;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 720) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacing.sm,
            children: <Widget>[
              heading,
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[?filterChips, ?searchBox],
              ),
            ],
          );
        }
        return Row(
          children: <Widget>[
            heading,
            const SizedBox(width: AppSpacing.lg),
            if (filterChips != null) Expanded(child: filterChips),
            if (filterChips == null) const Spacer(),
            if (searchBox != null) ...<Widget>[
              const SizedBox(width: AppSpacing.md),
              searchBox,
            ],
          ],
        );
      },
    );
  }

  Widget _protocolFilterPill(
    BuildContext context, {
    required Key key,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : scheme.onSurface.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: label == '全部' ? null : NotemarkTheme.monoFont,
            fontFamilyFallback: label == '全部'
                ? NotemarkTheme.bodyFallback
                : NotemarkTheme.monoFallback,
            fontSize: AppTextSize.footnote,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _providerSection(
    BuildContext context,
    PiResolvedProvider provider,
    ({String providerId, String modelId})? defaultModel, {
    required String activeFilter,
    required String query,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final String? selected = defaultModel?.providerId == provider.id
        ? defaultModel?.modelId
        : null;
    final bool implicit =
        selected != null && provider.entry?.modelById(selected) == null;
    final List<PiModelEntry> visibleModels = provider.models
        .where(
          (PiModelEntry m) =>
              _modelMatchesFilter(provider, m, activeFilter, query),
        )
        .toList();
    final List<String> distinctApis = provider.distinctEffectiveApis;
    final String protocolSummary = provider.hasMixedApis
        ? '混合协议 · ${distinctApis.map(piApiShortLabel).join(' / ')}'
        : (provider.effectiveApi.isNotEmpty
              ? piApiShortLabel(provider.effectiveApi)
              : '');

    return Container(
      key: ValueKey<String>('ai-provider-${provider.id}'),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double textScale = MediaQuery.textScalerOf(context).scale(13) / 13;
          final bool wide = constraints.maxWidth >= 680 && textScale <= 1.2;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              InkWell(
                onTap: () => _edit(provider),
                borderRadius: BorderRadius.circular(AppRadius.xs),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    spacing: AppSpacing.md,
                    children: <Widget>[
                      Expanded(
                        child: Tooltip(
                          message: <String>[
                            provider.id,
                            if (provider.effectiveBaseUrl.isNotEmpty)
                              provider.effectiveBaseUrl,
                            provider.authDetail,
                          ].join('\n'),
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: AppSpacing.sm,
                            runSpacing: 2,
                            children: <Widget>[
                              Text(
                                provider.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurface,
                                ),
                              ),
                              if (provider.isBuiltin)
                                Text(
                                  '内置',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontSize: AppTextSize.footnote,
                                    color: muted,
                                  ),
                                ),
                              if (protocolSummary.isNotEmpty)
                                Text(
                                  protocolSummary,
                                  style: _monoMuted(context).copyWith(
                                    color: provider.hasMixedApis
                                        ? scheme.primary
                                        : muted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      if (constraints.maxWidth >= 460)
                        Tooltip(
                          message: provider.authDetail,
                          child: Text(
                            provider.authSource.label,
                            style: _monoMuted(context),
                          ),
                        ),
                      TextButton.icon(
                        key: ValueKey<String>('ai-provider-edit-${provider.id}'),
                        onPressed: () => _edit(provider),
                        style: TextButton.styleFrom(
                          foregroundColor: muted,
                          minimumSize: const Size(0, 30),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                        ),
                        icon: const LucideIcon('pencil', size: 13),
                        label: const Text('编辑'),
                      ),
                    ],
                  ),
                ),
              ),
              const AiHairlineRule(strong: true),
              if (visibleModels.isNotEmpty || implicit) ...<Widget>[
                if (wide && visibleModels.isNotEmpty) ...<Widget>[
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _edit(provider),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: _ledgerColumns(
                        name: Text('模型', style: _eyebrowStyle(theme)),
                        protocol: Text('协议', style: _eyebrowStyle(theme)),
                        capabilities: Text('能力', style: _eyebrowStyle(theme)),
                        contextWindow: Text('上下文', style: _eyebrowStyle(theme)),
                        output: Text('输出', style: _eyebrowStyle(theme)),
                        action: const SizedBox.shrink(),
                      ),
                    ),
                  ),
                  const AiHairlineRule(),
                ],
                for (final (int i, PiModelEntry model)
                    in visibleModels.indexed) ...<Widget>[
                  if (i > 0) const AiHairlineRule(),
                  _modelRow(
                    context,
                    provider,
                    model.id,
                    model,
                    model.id == selected,
                    wide,
                  ),
                ],
                if (implicit) ...<Widget>[
                  if (visibleModels.isNotEmpty) const AiHairlineRule(),
                  _modelRow(context, provider, selected, null, true, wide),
                ],
                const AiHairlineRule(),
              ] else ...<Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  child: Text(
                    provider.isBuiltin
                        ? (provider.modelOverrideCount == 0
                              ? '使用 Pi 内置目录，点击「编辑」可设置默认模型。'
                              : 'Pi 内置目录 · ${provider.modelOverrideCount} 个模型已覆盖')
                        : (activeFilter.isNotEmpty || query.isNotEmpty
                              ? '当前筛选条件下无匹配模型'
                              : '暂无聊天模型'),
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ),
                const AiHairlineRule(),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _ledgerColumns({
    required Widget name,
    required Widget protocol,
    required Widget capabilities,
    required Widget contextWindow,
    required Widget output,
    required Widget action,
  }) {
    return Row(
      spacing: AppSpacing.md,
      children: <Widget>[
        Expanded(child: name),
        SizedBox(
          width: 124,
          child: Align(alignment: Alignment.centerLeft, child: protocol),
        ),
        SizedBox(width: 80, child: capabilities),
        SizedBox(
          width: 68,
          child: Align(alignment: Alignment.centerRight, child: contextWindow),
        ),
        SizedBox(
          width: 68,
          child: Align(alignment: Alignment.centerRight, child: output),
        ),
        SizedBox(
          width: 84,
          child: Align(alignment: Alignment.centerRight, child: action),
        ),
      ],
    );
  }

  Widget _modelRow(
    BuildContext context,
    PiResolvedProvider provider,
    String id,
    PiModelEntry? model,
    bool isDefault,
    bool wide,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final String effectiveApi = model != null
        ? provider.effectiveApiFor(model)
        : provider.effectiveApi;
    final bool apiOverridden =
        model?.api?.trim().isNotEmpty == true &&
        provider.effectiveApi.isNotEmpty &&
        model!.api!.trim() != provider.effectiveApi;
    final bool baseUrlOverridden = model?.baseUrl?.trim().isNotEmpty == true;
    final String capabilities = model == null
        ? '内置目录'
        : <String>[
            if (model.supportsImage) '图文' else '文本',
            if (model.reasoning) '推理',
          ].join(' · ');
    final String window = model == null
        ? ''
        : formatTokenDisplay(model.contextWindow);
    final String output = model == null
        ? ''
        : formatTokenDisplay(model.maxTokens);

    final Widget titleWidget = Tooltip(
      message: model?.name?.trim().isNotEmpty == true && model!.name!.trim() != id
          ? '${model.displayName}\n$id'
          : id,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (isDefault) ...<Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          Flexible(
            child: Text(
              model?.displayName ?? id,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: AppTextSize.callout + 0.5,
                fontWeight: isDefault ? FontWeight.w600 : FontWeight.w500,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );

    final Widget protocolWidget = AiProtocolTag(
      api: effectiveApi,
      overridden: apiOverridden,
      baseUrlOverridden: baseUrlOverridden,
      baseUrlTooltip: model?.baseUrl,
      compact: true,
    );

    final Widget actionWidget = isDefault
        ? Text(
            '新会话默认',
            key: const ValueKey<String>('ai-provider-active-pill'),
            maxLines: 1,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: AppTextSize.footnote,
              fontWeight: FontWeight.w600,
              color: scheme.primary,
            ),
          )
        : TextButton(
            key: ValueKey<String>('ai-provider-switch-${provider.id}/$id'),
            style: TextButton.styleFrom(
              foregroundColor: muted,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              minimumSize: const Size(0, 30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _setDefaultModel(provider.id, id),
            child: const Text('设为默认'),
          );

    if (wide) {
      return InkWell(
        onTap: () => _edit(provider),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: _ledgerColumns(
            name: titleWidget,
            protocol: protocolWidget,
            capabilities: Text(
              capabilities,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: AppTextSize.footnote,
                color: muted,
              ),
            ),
            contextWindow: model == null
                ? const SizedBox.shrink()
                : Tooltip(
                    message: '${formatExactTokens(model.contextWindow)} tokens',
                    child: NotemarkNumeric(
                      window,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
            output: model == null
                ? const SizedBox.shrink()
                : Tooltip(
                    message: '${formatExactTokens(model.maxTokens)} tokens',
                    child: NotemarkNumeric(
                      output,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        color: muted,
                      ),
                    ),
                  ),
            action: actionWidget,
          ),
        ),
      );
    }

    return InkWell(
      onTap: () => _edit(provider),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Row(
          spacing: AppSpacing.md,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.xs,
                children: <Widget>[
                  titleWidget,
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: <Widget>[
                      protocolWidget,
                      Text(
                        capabilities,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: AppTextSize.footnote,
                          color: muted,
                        ),
                      ),
                      if (model != null)
                        NotemarkNumeric(
                          '$window / $output',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: AppTextSize.footnote,
                            color: muted,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            actionWidget,
          ],
        ),
      ),
    );
  }

  // ── 2. 会话（运行偏好、压缩阈值、权限摘要与全局规则）───────────────────

  Widget _sessionTab(
    BuildContext context,
    AiProviderConfig? config,
    String instructions,
  ) {
    if (config == null) return _configPending(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final ({String providerId, String modelId})? def =
        _snapshot.resolvedDefaultModel;
    final int? defaultContextWindow = def == null
        ? null
        : _snapshot.modelEntryOf(def.providerId, def.modelId)?.contextWindow;
    final String modeLabel = switch (config.mode) {
      AssistantPermissionMode.defaultMode => '默认',
      AssistantPermissionMode.readonly => '只读',
      AssistantPermissionMode.acceptEdits => '编辑',
      AssistantPermissionMode.bypassPermissions => '免确认',
      AssistantPermissionMode.fullAccess => '全部权限',
    };
    final int totalDataCount = AssistantDataDomain.values.length * 2;
    final int enabledDataCount =
        config.dataPermissions.read.length +
        config.dataPermissions.write.length;
    final String remoteLabel = config.dataPermissions.remote
        ? '远程已开启'
        : '远程已关闭';

    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '会话与安全',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w500,
              letterSpacing: -0.4,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          const AiHairlineRule(),
          // 1. 繁忙时发送行为（直接分段切换，立即保存）
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                final Widget label = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: AppSpacing.xs,
                  children: <Widget>[
                    Text(
                      '运行中发送',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '智能体执行期间按 Enter 或点击发送的默认动作；Ctrl/Cmd+Enter 使用另一动作。',
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  ],
                );
                final Widget control =
                    AiSegmentedSwitch<AssistantSendWhileRunning>(
                      value: config.sendWhileRunning,
                      items: <
                        ({
                          AssistantSendWhileRunning value,
                          String label,
                          Key? key,
                          bool enabled,
                        })
                      >[
                        (
                          value: AssistantSendWhileRunning.queue,
                          label: '排队发送',
                          key: const ValueKey<String>('ai-send-mode-queue'),
                          enabled: true,
                        ),
                        (
                          value: AssistantSendWhileRunning.steer,
                          label: '插话发送',
                          key: const ValueKey<String>('ai-send-mode-steer'),
                          enabled: true,
                        ),
                      ],
                      onChanged: (AssistantSendWhileRunning mode) => unawaited(
                        _saveConfig(config.copyWith(sendWhileRunning: mode)),
                      ),
                    );
                if (constraints.maxWidth < 600) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: AppSpacing.md,
                    children: <Widget>[label, control],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(child: label),
                    const SizedBox(width: AppSpacing.xl),
                    control,
                  ],
                );
              },
            ),
          ),
          const AiHairlineRule(),
          // 2. 上下文压缩（内联编辑并写入 Pi settings.json）
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: _InlineCompactionSection(
              initial: _snapshot.settings.effectiveCompaction,
              defaultContextWindow: defaultContextWindow,
              onSave: _saveCompactionSettings,
            ),
          ),
          const AiHairlineRule(),
          // 3. 应用权限摘要 + 一键打开完整权限面板
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: AppSpacing.xs,
                    children: <Widget>[
                      Text(
                        '应用权限',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      NotemarkNumeric(
                        '工作区：$modeLabel · 应用数据 $enabledDataCount / $totalDataCount · $remoteLabel',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                OutlinedButton(
                  key: const ValueKey<String>('ai-permissions-open'),
                  onPressed: () => _openPermissions(config),
                  child: const Text('调整权限'),
                ),
              ],
            ),
          ),
          const AiHairlineRule(),
          // 4. 全局规则（AGENTS.md，直接内联编辑，不再单开二级标签）
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: AppSpacing.md,
              children: <Widget>[
                Text(
                  '全局规则',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(
                  height: 240,
                  child: AssistantInstructionsEditor(
                    key: ValueKey<String>('ai-instructions-$instructions'),
                    instructions: instructions,
                    onSave: (String value) =>
                        unawaited(_saveInstructions(value)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── 3. MCP 高级调用开关（置于服务清单下方，避免抢占首屏视线）───────────

  Widget _extensionToolsPanel(BuildContext context, AiProviderConfig config) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    Widget toggleRow({
      required Key switchKey,
      required String icon,
      required String title,
      required String description,
      required bool value,
      required ValueChanged<bool> onChanged,
    }) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          spacing: AppSpacing.md,
          children: <Widget>[
            LucideIcon(icon, size: 16, color: muted),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurface,
                    ),
                  ),
                  Text(
                    description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: AppTextSize.footnote,
                      color: muted,
                    ),
                  ),
                ],
              ),
            ),
            AiCompactSwitch(
              key: switchKey,
              value: value,
              onChanged: onChanged,
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const AiHairlineRule(),
        const SizedBox(height: AppSpacing.lg),
        Text('调用方式', style: _eyebrowStyle(theme)),
        const SizedBox(height: AppSpacing.xs),
        toggleRow(
          switchKey: const ValueKey<String>('ai-codemode-switch'),
          icon: 'braces',
          title: '脚本调用（codemode）',
          description: '在隔离脚本中批量调用工具，仅带回输出。',
          value: config.codemodeEnabled,
          onChanged: (bool value) =>
              unawaited(_saveConfig(config.copyWith(codemodeEnabled: value))),
        ),
        const AiHairlineRule(),
        toggleRow(
          switchKey: const ValueKey<String>('ai-tool-search-switch'),
          icon: 'search',
          title: '按需检索（tool_search）',
          description: '按操作检索或按组加载内置工具；MCP 服务独立配置。',
          value: config.toolSearchEnabled,
          onChanged: (bool value) =>
              unawaited(_saveConfig(config.copyWith(toolSearchEnabled: value))),
        ),
      ],
    );
  }

  // ── 4. 记忆（统一发丝线行布局，右侧控件同列对齐）───────────────────────

  Widget _memoryTab(BuildContext context, AiProviderConfig? config) {
    if (config == null) return _configPending(context);
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final bool hasSpace = ref.watch(activeSpaceProvider) != null;
    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.standard,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '记忆',
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w500,
              letterSpacing: -0.4,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          const AiHairlineRule(),
          AssistantMemorySettingsView(
            enabled: config.runtimeMemoryEnabled,
            onChanged: (bool value) => unawaited(
              _saveConfig(config.copyWith(runtimeMemoryEnabled: value)),
            ),
            autoDistillEnabled: config.autoDistillEnabled,
            onAutoDistillChanged: (bool value) => unawaited(
              _saveConfig(config.copyWith(autoDistillEnabled: value)),
            ),
            distillProfileId: config.distillProfileId,
            profileOptions: <({String id, String label})>[
              for (final AiProviderProfile profile in _profiles)
                (id: profile.id, label: profile.name),
            ],
            onDistillProfileChanged: (String value) => unawaited(
              _saveConfig(config.copyWith(distillProfileId: value)),
            ),
            onRebuildIndexes: hasSpace
                ? () {
                    final String? spaceId = ref.read(activeSpaceProvider)?.id;
                    if (spaceId == null) return;
                    unawaited(
                      _service.rebuildMemoryIndexes(spaceId).then((_) {
                        if (context.mounted) {
                          NotemarkToast.show(context, '记忆检索索引已重建');
                        }
                      }),
                    );
                  }
                : null,
          ),
          const AiHairlineRule(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              spacing: AppSpacing.lg,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: <Widget>[
                      Text(
                        'AI 记忆图谱',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: scheme.onSurface,
                        ),
                      ),
                      Text(
                        hasSpace
                            ? '查看与整理记忆节点、模块与项目认知关系。'
                            : '当前没有可用的数据空间，打开数据空间后可进入记忆图谱。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: AppTextSize.footnote,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
                OutlinedButton(
                  key: const ValueKey<String>('ai-memory-graph-open'),
                  onPressed: hasSpace
                      ? () => context.go(AppRoutes.assistantMemoryGraph)
                      : null,
                  child: const Text('打开图谱'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── 共享小工具 ──────────────────────────────────────────────────────────

  Widget _sectionLabel(BuildContext context, String title, {int? count}) {
    final ThemeData theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.sm,
      children: <Widget>[
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        if (count != null)
          NotemarkNumeric(
            '$count',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  TextStyle _eyebrowStyle(ThemeData theme) => TextStyle(
    fontSize: AppTextSize.footnote,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.25,
    color: theme.colorScheme.onSurfaceVariant,
  );

  TextStyle _monoMuted(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return TextStyle(
      fontFamily: NotemarkTheme.monoFont,
      fontFamilyFallback: NotemarkTheme.monoFallback,
      fontSize: AppTextSize.footnote,
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
  }

  Widget _configPending(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    );
  }
}

/// 内联上下文压缩编辑器：写入 Pi `settings.json` 的 `compaction` 字段。
class _InlineCompactionSection extends StatefulWidget {
  const _InlineCompactionSection({
    required this.initial,
    required this.onSave,
    this.defaultContextWindow,
  });

  final PiCompactionSettings initial;
  final int? defaultContextWindow;
  final Future<void> Function(PiCompactionSettings next) onSave;

  @override
  State<_InlineCompactionSection> createState() =>
      _InlineCompactionSectionState();
}

class _InlineCompactionSectionState extends State<_InlineCompactionSection> {
  late bool _enabled = widget.initial.enabled;
  late final TextEditingController _reserve = TextEditingController(
    text: formatTokenCount(widget.initial.reserveTokens),
  );
  late final TextEditingController _keepRecent = TextEditingController(
    text: formatTokenCount(widget.initial.keepRecentTokens),
  );
  String? _error;
  bool _saving = false;

  @override
  void didUpdateWidget(covariant _InlineCompactionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initial.enabled != widget.initial.enabled ||
        oldWidget.initial.reserveTokens != widget.initial.reserveTokens ||
        oldWidget.initial.keepRecentTokens != widget.initial.keepRecentTokens) {
      _enabled = widget.initial.enabled;
      _reserve.text = formatTokenCount(widget.initial.reserveTokens);
      _keepRecent.text = formatTokenCount(widget.initial.keepRecentTokens);
      _error = null;
    }
  }

  @override
  void dispose() {
    _reserve.dispose();
    _keepRecent.dispose();
    super.dispose();
  }

  bool get _dirty {
    final int? reserve = parseTokenCount(_reserve.text);
    final int? keep = parseTokenCount(_keepRecent.text);
    return _enabled != widget.initial.enabled ||
        reserve != widget.initial.reserveTokens ||
        keep != widget.initial.keepRecentTokens;
  }

  void _resetDefaults() {
    setState(() {
      _enabled = true;
      _reserve.text = formatTokenCount(
        PiCompactionSettings.defaultReserveTokens,
      );
      _keepRecent.text = formatTokenCount(
        PiCompactionSettings.defaultKeepRecentTokens,
      );
      _error = null;
    });
  }

  Future<void> _save() async {
    final int? reserve = parseTokenCount(_reserve.text);
    final int? keep = parseTokenCount(_keepRecent.text);
    if (reserve == null || reserve < 0) {
      setState(() => _error = '预留空间格式无效（如 8K、16K、16384）');
      return;
    }
    if (keep == null || keep < 0) {
      setState(() => _error = '保留近期格式无效（如 10K、20K、20000）');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        widget.initial.copyWith(
          enabled: _enabled,
          reserveTokens: reserve,
          keepRecentTokens: keep,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final int? parsedReserve = parseTokenCount(_reserve.text);
    final int? window = widget.defaultContextWindow;
    final bool overWindow =
        window != null && parsedReserve != null && parsedReserve >= window;
    final String preview;
    if (!_enabled) {
      preview = '自动压缩已关闭，仍可手动压缩会话。';
    } else if (window != null && parsedReserve != null) {
      final int trigger = window - parsedReserve;
      preview = trigger > 0
          ? '当前默认模型约在 ${formatTokenDisplay(trigger)} 触发（${formatTokenDisplay(window)} − ${formatTokenDisplay(parsedReserve)}）'
          : '预留空间不小于默认模型窗口（${formatTokenDisplay(window)}），请调小预留值';
    } else {
      preview = '与 Pi CLI 共用 settings.json 中的 compaction 配置。';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.lg,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: AppSpacing.xs,
                children: <Widget>[
                  Text(
                    '上下文压缩',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '对话接近「窗口 − 预留空间」时自动总结较早消息。',
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            AiCompactSwitch(
              key: const ValueKey<String>('compaction-enabled'),
              value: _enabled,
              onChanged: (bool value) => setState(() {
                _enabled = value;
                _error = null;
              }),
            ),
          ],
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: AppSpacing.lg,
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const ValueKey<String>('compaction-reserve-tokens'),
                controller: _reserve,
                enabled: _enabled,
                onChanged: (_) => setState(() => _error = null),
                style: const TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
                decoration: const InputDecoration(
                  labelText: '预留空间',
                  hintText: '16K',
                  helperText: '默认 16K（16,384）',
                ),
              ),
            ),
            Expanded(
              child: TextField(
                key: const ValueKey<String>('compaction-keep-recent-tokens'),
                controller: _keepRecent,
                enabled: _enabled,
                onChanged: (_) => setState(() => _error = null),
                style: const TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
                decoration: const InputDecoration(
                  labelText: '保留近期',
                  hintText: '20000',
                  helperText: '默认 20K（20,000）',
                ),
              ),
            ),
          ],
        ),
        if (_error != null)
          NotemarkBanner(tone: NotemarkTone.danger, message: _error!),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: <Widget>[
                NotemarkNumeric(
                  preview,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: overWindow ? scheme.error : muted,
                  ),
                ),
                if (widget.initial.modelOverrideCount > 0)
                  NotemarkNumeric(
                    '已保留 ${widget.initial.modelOverrideCount} 项按模型覆盖',
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: AppTextSize.footnote,
                      color: muted,
                    ),
                  ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: AppSpacing.sm,
              children: <Widget>[
                TextButton(
                  onPressed: _saving ? null : _resetDefaults,
                  child: const Text('恢复默认'),
                ),
                FilledButton(
                  key: const ValueKey<String>('compaction-save'),
                  onPressed: _saving || !_dirty ? null : _save,
                  child: Text(_saving ? '保存中…' : '保存'),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// 首次读取 Pi 配置时预留台账骨架。
class _ProviderLedgerSkeleton extends StatelessWidget {
  const _ProviderLedgerSkeleton();

  @override
  Widget build(BuildContext context) {
    return const NotemarkSkeletonGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.lg,
        children: <Widget>[
          Row(
            spacing: AppSpacing.md,
            children: <Widget>[
              NotemarkSkeleton(width: 120, height: 14),
              NotemarkSkeleton(width: 88, height: 10),
            ],
          ),
          AiHairlineRule(),
          NotemarkSkeleton(width: double.infinity, height: 16),
          NotemarkSkeleton(width: double.infinity, height: 16),
          NotemarkSkeleton(width: double.infinity, height: 16),
        ],
      ),
    );
  }
}

/// 用量统计标签页：当前数据空间的 Token 消耗与按模型明细。
class _AiTokenUsageTab extends ConsumerStatefulWidget {
  const _AiTokenUsageTab();

  @override
  ConsumerState<_AiTokenUsageTab> createState() => _AiTokenUsageTabState();
}

class _AiTokenUsageTabState extends ConsumerState<_AiTokenUsageTab> {
  AssistantTokenUsageReport _report = const AssistantTokenUsageReport();
  bool _loading = true;
  bool _inFlight = false;
  String? _error;
  String _spaceId = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _load() async {
    if (_inFlight || !mounted) return;
    _inFlight = true;
    final String spaceId =
        ref.read(spaceManagerProvider).asData?.value.active?.id ?? '';
    setState(() {
      _spaceId = spaceId;
      _loading = true;
      _error = null;
    });
    try {
      if (spaceId.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      final AssistantService service = ref.read(assistantServiceProvider);
      final AssistantTokenUsageReport report = await service.tokenUsageReport(
        spaceId,
      );
      if (!mounted) return;
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取用量失败：$error';
      });
    } finally {
      _inFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkPage(
      scrollable: true,
      maxWidth: AppLayout.wide,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xl,
        AppSpacing.xxl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: AppSpacing.xs,
                  children: <Widget>[
                    Text(
                      'Token 用量',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontSize: 24,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.4,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      '统计当前数据空间内的会话；删除会话后对应用量同步移除。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              OutlinedButton.icon(
                key: const ValueKey<String>('ai-usage-refresh'),
                onPressed: () => unawaited(_load()),
                icon: const LucideIcon('refresh-cw', size: 15),
                label: const Text('刷新'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          const AiHairlineRule(),
          const SizedBox(height: AppSpacing.lg),
          NotemarkFadeSwitcher(
            duration: AppDuration.fast,
            child: KeyedSubtree(
              key: ValueKey<String>(
                'ai-usage-${_loading
                    ? 'loading'
                    : _error != null
                    ? 'error'
                    : _spaceId.isEmpty
                    ? 'empty'
                    : 'data'}',
              ),
              child: _loading
                  ? const LinearProgressIndicator(minHeight: 2)
                  : _error != null
                  ? NotemarkBanner(tone: NotemarkTone.danger, message: _error!)
                  : _spaceId.isEmpty
                  ? Text(
                      '当前数据空间未就绪，暂无用量数据。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  : AssistantTokenUsageView(report: _report),
            ),
          ),
        ],
      ),
    );
  }
}
