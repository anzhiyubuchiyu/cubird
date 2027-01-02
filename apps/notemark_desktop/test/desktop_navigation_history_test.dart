import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/shell/desktop_destinations.dart';
import 'package:notemark_desktop/shared/desktop_navigation_history.dart';

void main() {
  DesktopNavigationHistory createHistory([String? initial]) =>
      DesktopNavigationHistory(
        initialLocation: initial,
        shouldIgnore: DesktopDestinations.isHubLocation,
      );

  test('规范化地址：空路径、末尾斜杠、空查询与片段', () {
    expect(DesktopNavigationHistory.normalizeLocation(''), AppRoutes.dashboard);
    expect(
      DesktopNavigationHistory.normalizeLocation('/documents/doc-1/'),
      '/documents/doc-1',
    );
    expect(
      DesktopNavigationHistory.normalizeLocation('/documents/doc-1?#sec'),
      '/documents/doc-1',
    );
    expect(
      DesktopNavigationHistory.normalizeLocation('/files?path=a.md'),
      '/files?path=a.md',
    );
    expect(
      DesktopNavigationHistory.normalizeLocation('/files?path=a.md#line1'),
      '/files?path=a.md',
    );
    expect(
      DesktopNavigationHistory.normalizeLocation('relative/path'),
      AppRoutes.dashboard,
    );
  });

  test('忽略仅切换侧栏的枢纽路由，但保留具体文件与文档路由', () {
    final DesktopNavigationHistory history = createHistory(AppRoutes.dashboard);
    expect(history.record(AppRoutes.documents), isFalse);
    expect(history.record(AppRoutes.notes), isFalse);
    expect(history.record(AppRoutes.files), isFalse);
    expect(history.record('${AppRoutes.files}?projectId=p1'), isFalse);
    expect(history.record('/files?path=readme.md'), isTrue);
    expect(history.record('/documents/doc-1'), isTrue);
    expect(
      history.entries,
      <String>[AppRoutes.dashboard, '/files?path=readme.md', '/documents/doc-1'],
    );
    expect(history.index, 2);
  });

  test('初始地址为枢纽路由时不写入空跳项，空栈移动安全返回 null', () {
    final DesktopNavigationHistory history = createHistory(AppRoutes.documents);
    expect(history.entries, isEmpty);
    expect(history.current, isNull);
    expect(history.canGoBack, isFalse);
    expect(history.canGoForward, isFalse);
    expect(history.move(-1), isNull);
    expect(history.move(1), isNull);
    expect(history.record('/documents/doc-1'), isTrue);
    expect(history.current, '/documents/doc-1');
  });

  test('关闭中间非活动标签后后退直接跳过已关闭页面', () {
    final DesktopNavigationHistory history = createHistory(AppRoutes.dashboard)
      ..record('/documents/a')
      ..record('/documents/b')
      ..record('/documents/c');

    expect(history.removePaths(<String>{'/documents/b'}), isTrue);
    expect(
      history.entries,
      <String>[AppRoutes.dashboard, '/documents/a', '/documents/c'],
    );
    expect(history.current, '/documents/c');
    expect(history.move(-1), '/documents/a');
    expect(history.move(-1), AppRoutes.dashboard);
    expect(history.move(-1), isNull);
  });

  test('后退后关闭前进栈里的标签，前进按钮立刻不可用', () {
    final DesktopNavigationHistory history = createHistory(AppRoutes.dashboard)
      ..record('/documents/a');
    expect(history.move(-1), AppRoutes.dashboard);
    expect(history.canGoForward, isTrue);

    expect(history.removePaths(<String>{'/documents/a'}), isTrue);
    expect(history.entries, <String>[AppRoutes.dashboard]);
    expect(history.current, AppRoutes.dashboard);
    expect(history.canGoForward, isFalse);
  });

  test('关闭中间项造成相邻重复时自动合并，避免原地空跳', () {
    final DesktopNavigationHistory history = createHistory('/documents/a')
      ..record('/documents/b')
      ..record('/documents/a');

    expect(
      history.removePaths(<String>{'/documents/b'}, fallbackLocation: '/documents/a'),
      isTrue,
    );
    expect(history.entries, <String>['/documents/a']);
    expect(history.index, 0);
    expect(history.canGoBack, isFalse);
    expect(history.canGoForward, isFalse);
  });

  test('关闭当前活动项时优先回落到仍在栈中的 fallbackLocation', () {
    final DesktopNavigationHistory history = createHistory('/documents/a')
      ..record('/documents/b')
      ..record('/documents/c');
    expect(history.move(-1), '/documents/b');

    expect(
      history.removePaths(<String>{'/documents/b'}, fallbackLocation: '/documents/a'),
      isTrue,
    );
    expect(history.entries, <String>['/documents/a', '/documents/c']);
    expect(history.index, 0);
    expect(history.current, '/documents/a');
    expect(history.canGoBack, isFalse);
    expect(history.canGoForward, isTrue);
  });

  test('新建待办提交后原地替换为真实待办详情，不保留过期表单页', () {
    final DesktopNavigationHistory history = createHistory(AppRoutes.dashboard)
      ..record(AppRoutes.todoNew);

    expect(
      history.removePaths(
        <String>{AppRoutes.todoNew},
        fallbackLocation: AppRoutes.todo('t1'),
      ),
      isTrue,
    );
    expect(history.entries, <String>[AppRoutes.dashboard, AppRoutes.todo('t1')]);
    expect(history.current, AppRoutes.todo('t1'));
    expect(history.move(-1), AppRoutes.dashboard);
  });

  test('关闭全部标签后收敛为首页，后退与前进均不可用', () {
    final DesktopNavigationHistory history = createHistory('/documents/a')
      ..record('/documents/b')
      ..record('/terminal');

    expect(
      history.removePaths(
        <String>{'/documents/a', '/documents/b', '/terminal'},
        fallbackLocation: AppRoutes.dashboard,
      ),
      isTrue,
    );
    expect(history.entries, <String>[AppRoutes.dashboard]);
    expect(history.index, 0);
    expect(history.canGoBack, isFalse);
    expect(history.canGoForward, isFalse);
  });

  test('历史记录超出上限时淘汰最旧项并保持游标正确', () {
    final DesktopNavigationHistory history = DesktopNavigationHistory(
      initialLocation: '/documents/0',
      maxEntries: 3,
    );
    history
      ..record('/documents/1')
      ..record('/documents/2')
      ..record('/documents/3');
    expect(
      history.entries,
      <String>['/documents/1', '/documents/2', '/documents/3'],
    );
    expect(history.index, 2);
    expect(history.current, '/documents/3');
  });
}
