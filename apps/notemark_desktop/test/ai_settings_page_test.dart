import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/settings/ai_settings_page.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// 已装配的 AI 设置页环境：依赖与服务在测试结束时随临时目录释放。
class _AiPageHarness {
  _AiPageHarness({
    required this.dependencies,
    required this.service,
    required this.secure,
    required this.piAgentDir,
  });

  final AppDependencies dependencies;
  final AssistantService service;
  final _MemorySecureStorage secure;

  /// 本次装配用的 Pi 全局目录；重建服务时沿用它，才能读到同一份规则文件。
  final String piAgentDir;
}

/// 建一个测试专用的 Pi 全局目录，测试结束随临时目录释放。
String _createPiAgentDir() {
  final Directory directory = Directory.systemTemp.createTempSync(
    'notemark_ai_settings_pi_',
  );
  addTearDown(() {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录由系统清理。
    }
  });
  return directory.path;
}

void main() {
  Future<_AiPageHarness> pumpAiPage(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
    bool routed = false,
    AiSettingsTab initialTab = AiSettingsTab.models,
  }) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_ai_settings_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
      ),
    ))!;
    final _MemorySecureStorage secure = _MemorySecureStorage();
    // 系统提示词读写 Pi 全局规则文件：注入临时目录，避免落到真实用户主目录。
    final String piAgentDir = _createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      preferences: dependencies.assistantPreferences,
      secureStorage: secure,
      piGlobalAgentDir: piAgentDir,
    );

    // 跳转类断言用带路由的壳：图谱只渲染占位页，不装配整页依赖。
    final GoRouter? router = routed
        ? GoRouter(
            initialLocation: AppRoutes.settings,
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.settings,
                builder: (BuildContext context, GoRouterState state) =>
                    Scaffold(body: AiSettingsPage(initialTab: initialTab)),
              ),
              GoRoute(
                path: AppRoutes.assistantMemoryGraph,
                builder: (BuildContext context, GoRouterState state) => Scaffold(
                  body: Text(
                    'memory-graph:${state.uri.queryParameters['projectId'] ?? ''}',
                  ),
                ),
              ),
            ],
          )
        : null;
    addTearDown(() => router?.dispose());

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
          ...overrides,
        ],
        child: router == null
            ? MaterialApp(
                theme: NotemarkTheme.light(),
                home: Scaffold(body: AiSettingsPage(initialTab: initialTab)),
              )
            : MaterialApp.router(
                theme: NotemarkTheme.light(),
                routerConfig: router,
              ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    return _AiPageHarness(
      dependencies: dependencies,
      service: service,
      secure: secure,
      piAgentDir: piAgentDir,
    );
  }

  Future<void> settleAsync(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 等待 toast 的 2.6 秒定时器跑完，避免测试结束时仍有挂起的定时器。
  Future<void> drainToast(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('AI 设置：单层八个短标签可切换且无二级胶囊导航条', (WidgetTester tester) async {
    await pumpAiPage(tester);

    for (final String tab in <String>[
      '模型',
      '会话',
      'MCP',
      '技能',
      '工具',
      '扩展',
      '记忆',
      '用量',
    ]) {
      expect(
        find.descendant(
          of: find.byType(NotemarkTabBar),
          matching: find.text(tab),
        ),
        findsOneWidget,
        reason: '缺少标签页「$tab」',
      );
    }
    expect(find.text('模型与供应商'), findsOneWidget);
    expect(find.text('默认模型'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('ai-cap-sub-mcp')), findsNothing);
    expect(find.byKey(const ValueKey<String>('ai-memory-sub-memory')), findsNothing);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('会话')),
    );
    await tester.pumpAndSettle();
    expect(find.text('运行中发送'), findsOneWidget);
    expect(find.text('上下文压缩'), findsOneWidget);
    expect(find.text('应用权限'), findsOneWidget);
    expect(find.text('全局规则'), findsOneWidget);
    expect(find.textContaining('内容读写 Pi 全局规则文件'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('MCP')),
    );
    await tester.pumpAndSettle();
    expect(find.text('MCP 服务'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('工具')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('关闭的工具不会发送给模型'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('记忆')),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI 记忆图谱'), findsOneWidget);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('用量')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Token 用量'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-usage-refresh')),
      findsOneWidget,
    );

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('模型')),
    );
    await tester.pumpAndSettle();
    expect(find.text('模型与供应商'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：扩展标签页展示 Pi 全局目录计数与扩展授权', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    final Directory agentDir = Directory(harness.piAgentDir);
    Directory(p.join(agentDir.path, 'extensions')).createSync(recursive: true);
    File(
      p.join(agentDir.path, 'extensions', 'demo.ts'),
    ).writeAsStringSync('// demo');
    Directory(
      p.join(agentDir.path, 'skills', 'demo'),
    ).createSync(recursive: true);
    File(p.join(agentDir.path, 'skills', 'demo', 'SKILL.md')).writeAsStringSync(
      '---\nname: demo-skill\ndescription: 演示技能\n---\n# Demo',
    );
    File(p.join(agentDir.path, 'AGENTS.md')).writeAsStringSync('# 全局规则');

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('扩展')),
    );
    await tester.pumpAndSettle();
    expect(find.text('兼容 Pi 全局目录'), findsOneWidget);
    expect(find.textContaining('关闭时这些技能、MCP 服务与规则都不参与'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('pi-compat-switch')));
    await tester.pump();
    for (int round = 0; round < 20; round += 1) {
      if (find.text('Pi 全局扩展 · 已授权 0 / 1').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    expect(find.text('技能 1'), findsOneWidget);
    expect(find.text('全局规则'), findsOneWidget);
    expect(find.text('Pi 全局扩展 · 已授权 0 / 1'), findsOneWidget);
    expect(find.textContaining('demo.ts'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('pi-compat-save')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：供应商列表渲染新会话默认并可切换', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-a',
          name: '供应商 A',
          baseUrl: 'https://a.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'model-a')],
        ),
        makeDefaultFirstModel: true,
      );
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-b',
          name: '供应商 B',
          baseUrl: 'https://b.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'model-b')],
        ),
      );
    });
    await settleAsync(tester);

    expect(find.text('供应商 A'), findsOneWidget);
    expect(find.text('供应商 B'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-provider-a')),
        matching: find.text('新会话默认'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-provider-switch-provider-b/model-b')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-provider-switch-provider-b/model-b')),
    );
    await settleAsync(tester);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-provider-b')),
        matching: find.text('新会话默认'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-provider-switch-provider-a/model-a')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：点击供应商行进入编辑页并可取消返回', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'demo',
          name: '演示供应商',
          baseUrl: 'https://demo.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'demo-model')],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-demo')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );
    expect(find.text('服务地址'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('provider-id')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('provider-name')), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('provider-model-id-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('provider-instructions-entry')),
      findsNothing,
    );

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('模型与供应商'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：系统提示词不在供应商编辑页，保存供应商不覆盖系统提示词', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.saveInstructions('固定提示词');
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'demo',
          name: '演示供应商',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'old-model')],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-demo')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('provider-instructions-entry')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-provider-instructions-page')),
      findsNothing,
    );

    final Finder baseField = find.byKey(
      const ValueKey<String>('provider-base-url'),
    );
    await tester.ensureVisible(baseField);
    await tester.pumpAndSettle();
    await tester.enterText(baseField, 'https://example.test/v1');
    final Finder modelField = find.byKey(
      const ValueKey<String>('provider-model-id-0'),
    );
    await tester.ensureVisible(modelField);
    await tester.enterText(modelField, 'demo-model');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('模型与供应商'), findsOneWidget);
    final String saved = (await tester.runAsync(
      () => harness.service.loadInstructions(),
    ))!;
    expect(saved, '固定提示词', reason: '保存供应商不应覆盖全局系统提示词');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：模型配置头部按钮可用，新建配置保存后成为当前使用', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);

    final IconButton reloadButton = tester.widget<IconButton>(
      find.byKey(const ValueKey<String>('ai-profiles-reload')),
    );
    expect(reloadButton.onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey<String>('ai-profiles-more')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-profiles-import')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-profiles-export')),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('ai-profiles-new')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );
    expect(find.text('新建供应商'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-id')),
      'demo-gw',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-name')),
      '演示网关',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-base-url')),
      'https://example.test/v1',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model-id-0')),
      'demo-model',
    );
    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('模型与供应商'), findsOneWidget);
    expect(find.text('演示网关'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-demo-gw')),
        matching: find.text('demo-model'),
      ),
      findsOneWidget,
    );

    late String activeId;
    late PiProviderConfigSnapshot snap;
    await tester.runAsync(() async {
      snap = await harness.service.reloadPiProviderSnapshot();
      activeId = await harness.service.activeProviderId();
    });
    expect(snap.providers['demo-gw']?.baseUrl, 'https://example.test/v1');
    expect(snap.providers['demo-gw']?.models.single.id, 'demo-model');
    expect(activeId, 'demo-gw/demo-model');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：供应商编辑页删除配置需二次确认，删除后回列表并清除密钥', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-a',
          name: '供应商 A',
          baseUrl: 'https://a.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'a-model')],
        ),
        makeDefaultFirstModel: true,
      );
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-b',
          name: '供应商 B',
          baseUrl: 'https://b.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'b-model')],
        ),
        apiKey: 'sk-b',
      );
    });
    await settleAsync(tester);

    expect(
      await tester.runAsync(
        () => harness.service.loadProviderApiKey('provider-b'),
      ),
      'sk-b',
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-provider-provider-b')),
    );
    await tester.pumpAndSettle();

    final Finder deleteButton = find.byKey(
      const ValueKey<String>('ai-provider-delete'),
    );
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    expect(deleteButton, findsOneWidget);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();

    expect(find.text('删除这个 Pi 供应商？'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextButton, '取消'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );

    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '删除'),
      ),
    );
    await settleAsync(tester);
    await drainToast(tester);

    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsNothing,
    );
    expect(find.text('模型与供应商'), findsOneWidget);
    expect(find.text('供应商 B'), findsNothing);
    expect(
      await tester.runAsync(
        () => harness.service.loadProviderApiKey('provider-b'),
      ),
      isEmpty,
    );
    final PiProviderConfigSnapshot remaining = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    expect(remaining.providers.keys, <String>['provider-a']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：只有一个供应商时也可删除并回到空状态', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'only',
          name: '唯一供应商',
          baseUrl: 'https://only.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'only-model')],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-only')));
    await tester.pumpAndSettle();

    final Finder deleteButton = find.byKey(
      const ValueKey<String>('ai-provider-delete'),
    );
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(deleteButton).onPressed, isNotNull);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '删除'),
      ),
    );
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('还没有 Pi 供应商'), findsOneWidget);
    final PiProviderConfigSnapshot remaining = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    expect(remaining.providers, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：可按初始标签直接定位到记忆图谱', (WidgetTester tester) async {
    await pumpAiPage(tester, initialTab: AiSettingsTab.memory);

    expect(find.text('AI 记忆图谱'), findsOneWidget, reason: '首帧即停在记忆图谱标签');
    expect(
      find.byKey(const ValueKey<String>('ai-memory-graph-open')),
      findsOneWidget,
      reason: '无需先点标签就能看到记忆图谱入口',
    );
  });

  testWidgets('AI 设置：记忆图谱标签页可进入 AI 记忆图谱路由', (WidgetTester tester) async {
    await pumpAiPage(tester, routed: true);

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('记忆')),
    );
    await tester.pumpAndSettle();
    await settleAsync(tester);
    await tester.pumpAndSettle();

    final Finder openButton = find.byKey(
      const ValueKey<String>('ai-memory-graph-open'),
    );
    await tester.ensureVisible(openButton);
    await tester.pumpAndSettle();
    expect(find.text('打开图谱'), findsOneWidget);
    expect(
      tester.widget<OutlinedButton>(openButton).onPressed,
      isNotNull,
      reason: '有数据空间时入口可用',
    );

    await tester.tap(openButton);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('memory-graph:'),
      findsOneWidget,
      reason: '跳转到记忆图谱路由',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：没有数据空间时记忆图谱入口禁用并就近说明', (WidgetTester tester) async {
    await pumpAiPage(
      tester,
      routed: true,
      overrides: <Override>[activeSpaceProvider.overrideWithValue(null)],
    );

    await tester.tap(
      find.descendant(of: find.byType(NotemarkTabBar), matching: find.text('记忆')),
    );
    await tester.pumpAndSettle();

    final Finder openButton = find.byKey(
      const ValueKey<String>('ai-memory-graph-open'),
    );
    await tester.ensureVisible(openButton);
    await tester.pumpAndSettle();
    expect(
      tester.widget<OutlinedButton>(openButton).onPressed,
      isNull,
      reason: '没有数据空间时置灰',
    );
    expect(find.textContaining('当前没有可用的数据空间'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> createProviderThroughUi(
    WidgetTester tester, {
    required String id,
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
  }) async {
    await tester.tap(find.byKey(const ValueKey<String>('ai-profiles-new')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-id')),
      id,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-name')),
      name,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-base-url')),
      baseUrl,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model-id-0')),
      model,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-api-key')),
      apiKey,
    );
    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);
    expect(find.text('模型与供应商'), findsOneWidget, reason: '保存后回到配置列表');
  }

  testWidgets('AI 设置：可保存多个自定义供应商，各自独立密钥并可切换', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);

    await createProviderThroughUi(
      tester,
      id: 'gw-one',
      name: '自定义一',
      baseUrl: 'https://one.test/v1',
      model: 'model-one',
      apiKey: 'key-one',
    );
    await createProviderThroughUi(
      tester,
      id: 'gw-two',
      name: '自定义二',
      baseUrl: 'https://two.test/v1',
      model: 'model-two',
      apiKey: 'key-two',
    );

    expect(find.text('自定义一'), findsOneWidget);
    expect(find.text('自定义二'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-gw-one')),
        matching: find.text('model-one'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-gw-two')),
        matching: find.text('model-two'),
      ),
      findsOneWidget,
    );

    late PiProviderConfigSnapshot snap;
    await tester.runAsync(() async {
      snap = await harness.service.reloadPiProviderSnapshot();
    });
    expect(snap.rawApiKeyFor('gw-one'), 'key-one');
    expect(snap.rawApiKeyFor('gw-two'), 'key-two');
    expect(snap.providers['gw-one']?.baseUrl, 'https://one.test/v1');
    expect(snap.providers['gw-two']?.baseUrl, 'https://two.test/v1');

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-provider-switch-gw-one/model-one')),
    );
    await settleAsync(tester);
    expect(
      await tester.runAsync(() => harness.service.activeProviderId()),
      'gw-one/model-one',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗口编辑和新建同名供应商时保护已有模型与密钥', (tester) async {
    final harness = await pumpAiPage(tester);
    final service = harness.service;
    await tester.runAsync(() => service.savePiProvider(
      const PiProviderEntry(
        id: 'existing',
        baseUrl: 'https://example.test/v1',
        api: 'openai-completions',
        authHeader: true,
        models: [PiModelEntry(id: 'first'), PiModelEntry(id: 'second')],
      ),
      apiKey: 'test-only',
    ));
    await settleAsync(tester);
    tester.view.physicalSize = const ui.Size(420, 760);
    await tester.pumpAndSettle();
    Finder key(String id) => find.byKey(ValueKey(id));
    await tester.tap(key('ai-provider-existing'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Bearer 鉴权头'));
    await tester.tap(find.text('Bearer 鉴权头'));
    await tester.pumpAndSettle();
    await tester.tap(key('provider-save'));
    await settleAsync(tester);
    await drainToast(tester);
    expect(service.cachedPiSnapshot!.providers['existing']!.authHeader, isFalse);

    await tester.tap(key('ai-profiles-new'));
    await tester.pumpAndSettle();
    await tester.enterText(key('provider-id'), 'existing');
    await tester.tap(key('provider-save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已存在'), findsOneWidget);
    final saved = (await tester.runAsync(service.reloadPiProviderSnapshot))!;
    expect(saved.providers['existing']!.models.map((m) => m.id), ['first', 'second']);
    expect(saved.rawApiKeyFor('existing'), 'test-only');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：编辑保存保留 models.json 中的 compat 等高级字段', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'gw-adv',
          name: '高级网关',
          baseUrl: 'https://adv.test/v1',
          api: 'openai-completions',
          extra: <String, dynamic>{
            'compat': <String, dynamic>{'supportsDeveloperRole': true},
            'headers': <String, dynamic>{'X-Custom': 'keep-me'},
          },
          models: <PiModelEntry>[
            PiModelEntry(
              id: 'm1',
              extra: <String, dynamic>{
                'cost': <String, dynamic>{'input': 1, 'output': 2},
              },
            ),
          ],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-gw-adv')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-name')),
      '高级网关（已改名）',
    );
    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);

    final PiProviderConfigSnapshot snap = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    final PiProviderEntry saved = snap.providers['gw-adv']!;
    expect(saved.name, '高级网关（已改名）');
    expect(saved.extra['compat'], <String, dynamic>{
      'supportsDeveloperRole': true,
    });
    expect(saved.extra['headers'], <String, dynamic>{'X-Custom': 'keep-me'});
    expect(saved.models.single.extra['cost'], <String, dynamic>{
      'input': 1,
      'output': 2,
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：再次进入直接用已读档案渲染首帧，首帧无加载态', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'demo',
          name: '演示供应商',
          baseUrl: 'https://demo.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'demo-model')],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);
    expect(harness.service.cachedPiSnapshot, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(harness.dependencies),
          assistantServiceProvider.overrideWithValue(harness.service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(NotemarkSkeleton), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-demo')),
      findsOneWidget,
    );
    expect(find.text('模型与供应商'), findsOneWidget);
    await settleAsync(tester);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-demo')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：首次读档先显示骨架，完成后切换为供应商卡片', (WidgetTester tester) async {
    final _AiPageHarness cold = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await cold.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-a',
          name: '供应商 A',
          baseUrl: 'https://a.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'model-a')],
        ),
        makeDefaultFirstModel: true,
      );
      await cold.service.savePiProvider(
        const PiProviderEntry(
          id: 'provider-b',
          name: '供应商 B',
          baseUrl: 'https://b.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'model-b')],
        ),
      );
    });
    await settleAsync(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    final _SlowPreferences slow = _SlowPreferences(
      cold.dependencies.assistantPreferences!,
    );
    final AssistantService fresh = AssistantService(
      paths: cold.dependencies.paths,
      preferences: slow,
      secureStorage: cold.secure,
      piGlobalAgentDir: cold.piAgentDir,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(cold.dependencies),
          assistantServiceProvider.overrideWithValue(fresh),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    await tester.pump();
    final Finder skeletonCards = find.byType(NotemarkSkeleton);
    expect(skeletonCards, findsWidgets, reason: '未读档时先显示骨架');
    final Rect firstSkeletonTile = tester.getRect(skeletonCards.first);
    expect(firstSkeletonTile.height, greaterThan(0));

    slow.release();
    for (int attempt = 0; attempt < 30; attempt += 1) {
      if (find.byType(NotemarkSkeleton).evaluate().isEmpty) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(NotemarkSkeleton), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-provider-a')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-provider-provider-b')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：预热后进入首帧即真实内容，偏好入口可用且无加载态', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'demo',
          name: '演示供应商',
          baseUrl: 'https://demo.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[PiModelEntry(id: 'demo-model')],
        ),
        makeDefaultFirstModel: true,
      );
      await harness.service.prefetchSettings();
    });
    await settleAsync(tester);
    expect(harness.service.cachedPiSnapshot, isNotNull);
    expect(harness.service.cachedActiveConfig, isNotNull);
    expect(harness.service.cachedInstructions, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(harness.dependencies),
          assistantServiceProvider.overrideWithValue(harness.service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(NotemarkSkeleton), findsNothing, reason: '预热后首帧不出现骨架');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-demo')),
      findsOneWidget,
    );
    await tester.tap(find.text('会话'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-send-mode-queue')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-send-mode-steer')),
      findsOneWidget,
    );
    final OutlinedButton permissions = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('ai-permissions-open')),
    );
    expect(permissions.onPressed, isNotNull);
    await settleAsync(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：仅在 auth.json 与 settings.json 配置的内置供应商可见并保持 api 继承', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    File(PiProviderStore.authPathFor(harness.piAgentDir)).writeAsStringSync(
      '{"anthropic":{"type":"api_key","key":"sk-ant-test"}}',
    );
    File(PiProviderStore.settingsPathFor(harness.piAgentDir)).writeAsStringSync(
      '{"defaultProvider":"anthropic","defaultModel":"claude-sonnet-4-5"}',
    );
    await tester.runAsync(() => harness.service.reloadPiProviderSnapshot());
    await settleAsync(tester);

    expect(find.text('Anthropic'), findsOneWidget);
    expect(find.text('claude-sonnet-4-5'), findsOneWidget);
    expect(find.text('内置目录'), findsOneWidget);
    expect(find.text('新会话默认'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-anthropic')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-base-url')),
      'https://proxy.example.test',
    );
    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);

    final PiProviderConfigSnapshot snap = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    expect(snap.providers['anthropic']?.baseUrl, 'https://proxy.example.test');
    expect(
      snap.providers['anthropic']?.api,
      isNull,
      reason: '内置供应商覆盖 baseUrl 时不得强行写入 openai-completions',
    );
    expect(snap.rawApiKeyFor('anthropic'), 'sk-ant-test');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：会话页内联编辑上下文压缩阈值并写入 settings.json', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'demo',
          name: '演示供应商',
          baseUrl: 'https://demo.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[
            PiModelEntry(id: 'demo-model', contextWindow: 128000),
          ],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    await tester.tap(find.text('会话'));
    await tester.pumpAndSettle();

    expect(find.text('上下文压缩'), findsOneWidget);
    expect(find.textContaining('当前默认模型约在'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey<String>('compaction-reserve-tokens')),
      '32K',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('compaction-keep-recent-tokens')),
      '12K',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('compaction-save')));
    await settleAsync(tester);
    await drainToast(tester);

    final PiProviderConfigSnapshot snap = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    expect(snap.settings.effectiveCompaction.enabled, isTrue);
    expect(snap.settings.effectiveCompaction.reserveTokens, 32768);
    expect(snap.settings.effectiveCompaction.keepRecentTokens, 12288);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：混用 completions 与 responses 时逐模型区分并支持筛选与编辑', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await tester.runAsync(() async {
      await harness.service.savePiProvider(
        const PiProviderEntry(
          id: 'magpie',
          name: 'magpie',
          baseUrl: 'https://magpie.example.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[
            PiModelEntry(
              id: 'used-copy/deepseek-v4.1-flash-1017',
              name: 'DeepSeek V4.1 Flash 1017',
              contextWindow: 800000,
              maxTokens: 128000,
              reasoning: true,
              input: <String>['text', 'image'],
            ),
            PiModelEntry(
              id: 'gpt',
              name: 'GPT-6.3 Astra',
              api: 'openai-responses',
              contextWindow: 512000,
              maxTokens: 128000,
              reasoning: true,
              input: <String>['text', 'image'],
            ),
            PiModelEntry(
              id: 'free-model',
              name: 'DeepSeek Free',
              contextWindow: 258624,
              maxTokens: 32000,
              reasoning: true,
              input: <String>['text', 'image'],
            ),
          ],
        ),
        makeDefaultFirstModel: true,
      );
    });
    await settleAsync(tester);

    expect(find.text('混合协议 · completions / responses'), findsOneWidget);
    expect(find.text('800K'), findsOneWidget);
    expect(find.text('512K'), findsOneWidget);
    expect(find.text('259K'), findsOneWidget);
    expect(find.text('32K'), findsOneWidget);
    expect(find.text('800000'), findsNothing);
    expect(find.text('258624'), findsNothing);
    expect(find.text('32000'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-protocol-filter-openai-responses')),
    );
    await tester.pumpAndSettle();
    expect(find.text('GPT-6.3 Astra'), findsOneWidget);
    expect(find.text('DeepSeek V4.1 Flash 1017'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-protocol-filter-all')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('ai-provider-switch-magpie/gpt')),
    );
    await settleAsync(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('ai-provider-magpie')),
        matching: find.text('responses'),
      ),
      findsWidgets,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('ai-provider-edit-magpie')),
    );
    await tester.pumpAndSettle();
    expect(find.text('默认接口协议'), findsNothing);
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('provider-model-advanced-1')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('provider-model-advanced-1')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model-base-url-1')),
      'https://responses.example.test/v1',
    );
    await tester.tap(find.byKey(const ValueKey<String>('provider-save')));
    await settleAsync(tester);
    await drainToast(tester);

    final PiProviderConfigSnapshot snap = (await tester.runAsync(
      () => harness.service.reloadPiProviderSnapshot(),
    ))!;
    final PiModelEntry gpt = snap.providers['magpie']!.modelById('gpt')!;
    expect(gpt.api, 'openai-responses');
    expect(gpt.baseUrl, 'https://responses.example.test/v1');
    expect(
      snap.providers['magpie']!
          .modelById('used-copy/deepseek-v4.1-flash-1017')!
          .api,
      isNull,
    );

    tester.view.physicalSize = const ui.Size(760, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：深色主题下模型台账与编辑器无异常且协议区分清晰', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_ai_settings_dark_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
      ),
    ))!;
    final String piAgentDir = _createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      preferences: dependencies.assistantPreferences,
      secureStorage: _MemorySecureStorage(),
      piGlobalAgentDir: piAgentDir,
    );
    await tester.runAsync(() async {
      await service.savePiProvider(
        const PiProviderEntry(
          id: 'magpie',
          name: 'magpie',
          baseUrl: 'https://magpie.example.test/v1',
          api: 'openai-completions',
          models: <PiModelEntry>[
            PiModelEntry(
              id: 'deepseek-v4',
              name: 'DeepSeek V4.1 Flash',
              contextWindow: 800000,
              maxTokens: 128000,
              reasoning: true,
              input: <String>['text', 'image'],
            ),
            PiModelEntry(
              id: 'gpt',
              name: 'GPT-6.3 Astra',
              api: 'openai-responses',
              contextWindow: 512000,
              maxTokens: 128000,
              reasoning: true,
              input: <String>['text', 'image'],
            ),
          ],
        ),
        makeDefaultFirstModel: true,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.dark(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    await settleAsync(tester);

    expect(find.text('混合协议 · completions / responses'), findsOneWidget);
    expect(find.text('responses'), findsWidgets);
    expect(find.text('800K'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey<String>('ai-provider-edit-magpie')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );
    tester.view.physicalSize = const ui.Size(760, 720);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

/// 偏好读取先挂起的包装：让首帧骨架稳定可见，便于断言加载态与真实版式一致。
///
/// 不放定时器：读取返回未完成的 Future，测试结束后随组件树一起丢弃，不会留下
/// 挂起的 Timer 影响其它用例。
class _SlowPreferences implements AssistantPreferencesPort {
  _SlowPreferences(this._inner);

  final AssistantPreferencesPort _inner;

  final Completer<void> _gate = Completer<void>();

  /// 放行读取，让服务把档案读进内存。
  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<String?> read(String key) async {
    await _gate.future;
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    await _gate.future;
    return _inner.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    await _gate.future;
    return _inner.delete(key);
  }
}
