import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_confirmation.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_types.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_page_session_list.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

void main() {
  testWidgets('终端列表标识外部会话，接管后保留来源，断开关联后移除外部标签', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final TerminalSession external = TerminalSession(
      id: 'ext-1',
      kind: TerminalKind.commandPrompt,
      title: '外部任务',
      columns: 80,
      lines: 24,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: 'ext:client-1',
      externalClientName: 'Cursor',
      lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
    );
    final TerminalSession internal = TerminalSession(
      id: 'ai-1',
      kind: TerminalKind.commandPrompt,
      title: '后台任务',
      columns: 80,
      lines: 24,
      origin: TerminalOrigin.agent,
      ownerSpaceId: 'space-1',
      ownerConversationId: 'conv-1',
      lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
    );
    addTearDown(external.dispose);
    addTearDown(internal.dispose);

    final GlobalKey anchor = GlobalKey();
    Widget buildTree() => MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: SizedBox(
          width: 320,
          height: 800,
          child: TerminalSessionList(
            sessions: <TerminalSession>[external, internal],
            activeId: external.id,
            newTerminalAnchor: anchor,
            onSelect: (String _) {},
            onClose: (String _) {},
            onNew: () {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(buildTree());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('外部 · Cursor'), findsOneWidget);
    expect(find.text('后台'), findsOneWidget);
    expect(find.byTooltip('由外部 MCP 客户端打开的终端'), findsOneWidget);
    expect(find.text('AI 后台终端'), findsOneWidget);
    expect(find.text('我的终端'), findsNothing);

    external.markUserControl();
    await tester.pumpWidget(buildTree());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('外部 · Cursor'), findsOneWidget, reason: '接管后仍标注外部来源');
    expect(find.byTooltip('外部客户端仍可查看屏幕'), findsOneWidget);
    expect(find.text('我的终端'), findsOneWidget);
    expect(find.text('AI 后台终端'), findsOneWidget);

    external.releaseToUser();
    await tester.pumpWidget(buildTree());
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('外部 · Cursor'), findsNothing, reason: '断开关联后不再标注外部来源');
    expect(find.byTooltip('外部客户端仍可查看屏幕'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长客户端名称在窄侧栏中截断展示而不溢出', (WidgetTester tester) async {
    final TerminalSession external = TerminalSession(
      id: 'ext-long',
      kind: TerminalKind.commandPrompt,
      title: '外部长标题任务',
      columns: 80,
      lines: 24,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: 'ext:client-long',
      externalClientName: '非常长的外部MCP客户端名称用于验证侧栏胶囊省略号',
      lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
    );
    addTearDown(external.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 220,
            height: 600,
            child: TerminalSessionList(
              sessions: <TerminalSession>[external],
              activeId: external.id,
              newTerminalAnchor: GlobalKey(),
              onSelect: (String _) {},
              onClose: (String _) {},
              onNew: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(NotemarkPill), findsAtLeastNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认弹窗串行排队、支持长文本滚动并显示倒计时', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    final String longSummary = List<String>.generate(
      40,
      (int i) => 'echo line-$i-abcdefghijklmnopqrstuvwxyz',
    ).join('\n');
    final Future<bool> first = showRemoteMcpConfirmationDialog(
      RemoteMcpConfirmationRequest(
        clientName: 'Cursor',
        tool: 'ssh_send',
        summary: longSummary,
      ),
      context: capturedContext,
      timeout: const Duration(seconds: 15),
    );
    final Future<bool> second = showRemoteMcpConfirmationDialog(
      const RemoteMcpConfirmationRequest(
        clientName: 'Claude Code',
        tool: 'ssh_open',
        summary: '主机：prod-web',
      ),
      context: capturedContext,
      timeout: const Duration(seconds: 15),
    );

    await tester.pumpAndSettle();
    expect(find.textContaining('Cursor'), findsOneWidget);
    expect(find.textContaining('Claude Code'), findsNothing);
    expect(find.textContaining('15 秒后自动拒绝'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('14 秒后自动拒绝'), findsOneWidget);

    await tester.tap(find.text('允许'));
    await tester.pumpAndSettle();
    expect(await first, isTrue);

    expect(find.textContaining('Claude Code'), findsOneWidget);
    expect(find.text('主机：prod-web'), findsOneWidget);
    await tester.tap(find.text('拒绝'));
    await tester.pumpAndSettle();
    expect(await second, isFalse);
    expect(tester.takeException(), isNull);
  });
}
