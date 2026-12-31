import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/memory_module_init.dart';

void main() {
  group('MemoryModuleInit.prompt', () {
    test('提示词给出模块树规则与提交工具，未接入索引时要求 objectRefs 留空', () {
      final String prompt = MemoryModuleInit.prompt(
        projectName: '鹈鹕测试',
        hasIndex: false,
        reinitializing: false,
      );
      expect(prompt, contains('Initialize memory module nodes for project "鹈鹕测试"'));
      expect(prompt, contains('memory_search / memory_get'));
      expect(prompt, contains('memory_modules(action: "initialize"'));
      expect(prompt, contains('parent paths do not need to be listed separately'));
      expect(prompt, contains('未分类'));
      expect(prompt, contains('leave objectRefs as an empty array'));
      expect(prompt, isNot(contains('codebase_search_graph')));
      expect(prompt, contains('does not have a module list yet'));
      expect(
        prompt,
        contains('current session working directory is the project root'),
        reason: '模型必须知道在项目根里读文件，不能跑去同级目录',
      );
      expect(prompt, contains('do not inspect sibling project directories'));
      expect(prompt, isNot(contains('memory_modules(action: "list")')));
    });

    test('已接入索引时要求用索引对象作为证据，重新初始化说明会覆盖', () {
      final String prompt = MemoryModuleInit.prompt(
        projectName: '',
        hasIndex: true,
        reinitializing: true,
      );
      expect(prompt, contains('Initialize memory module nodes for project "the current project"'));
      expect(prompt, contains('codebase_search_graph'));
      expect(prompt, contains('reinitialization'));
      expect(prompt, contains('replace the existing module list'));
      expect(prompt, contains('memory records themselves are unaffected'));
      expect(prompt, contains('memory_modules(action: "list")'), reason: '重新初始化要先看现有模块清单');
      expect(prompt, contains('keep still-valid paths and summaries'));
      expect(prompt, contains('code:<repo-relative-path>'));
    });
  });

  group('MemoryModuleInit.parse', () {
    test('补出父级路径、过滤无效对象 id、按路径排序', () {
      final List<MemoryModuleEntry> modules = MemoryModuleInit.parse(<Object?>[
        <String, Object?>{
          'path': '研发/编辑器',
          'summary': '  编辑器与文档渲染  ',
          'objectRefs': <Object?>[
            'code:lib/a.go',
            'not-an-object-id',
            'code:lib/a.go',
            'code:../notes',
          ],
        },
        <String, Object?>{'path': '运营/内容'},
      ]);
      expect(
        modules.map((MemoryModuleEntry module) => module.name).toList(),
        <String>['研发', '研发/编辑器', '运营', '运营/内容'],
      );
      final MemoryModuleEntry leaf = modules.firstWhere(
        (MemoryModuleEntry module) => module.name == '研发/编辑器',
      );
      expect(leaf.summary, '编辑器与文档渲染');
      expect(leaf.objectRefs, <String>['code:lib/a.go']);
      expect(
        modules
            .firstWhere((MemoryModuleEntry module) => module.name == '研发')
            .objectRefs,
        isEmpty,
        reason: '父级路径由程序补出，不挂对象',
      );
    });

    test('路径规范化：反斜杠与首尾分隔符归一，段内空白去掉', () {
      final List<MemoryModuleEntry> modules = MemoryModuleInit.parse(<Object?>[
        <String, Object?>{'path': ' 研发\\编辑器 / 渲染 '},
      ]);
      expect(
        modules.map((MemoryModuleEntry module) => module.name).toList(),
        <String>['研发', '研发/编辑器', '研发/编辑器/渲染'],
      );
    });

    test('非法路径整份拒绝', () {
      for (final String path in <String>[
        '未分类',
        '研发/未分类/渲染',
        '/研发',
        '研发/',
        '研发//编辑器',
        '研发/../编辑器',
        '研发:编辑器',
      ]) {
        expect(
          () => MemoryModuleInit.parse(<Object?>[
            <String, Object?>{'path': path},
          ]),
          throwsA(
            isA<MemoryModuleInitException>().having(
              (MemoryModuleInitException error) => error.message,
              'message',
              contains('模块路径不合法'),
            ),
          ),
          reason: path,
        );
      }
    });

    test('缺少 modules、路径重复、结构不完整都整份拒绝', () {
      expect(
        () => MemoryModuleInit.parse(null),
        throwsA(isA<MemoryModuleInitException>()),
      );
      expect(
        () => MemoryModuleInit.parse(<Object?>[]),
        throwsA(isA<MemoryModuleInitException>()),
      );
      expect(
        () => MemoryModuleInit.parse(<Object?>[
          <String, Object?>{'path': '研发/编辑器'},
          <String, Object?>{'path': '研发/编辑器'},
        ]),
        throwsA(
          isA<MemoryModuleInitException>().having(
            (MemoryModuleInitException error) => error.message,
            'message',
            contains('模块路径重复'),
          ),
        ),
      );
      expect(
        () => MemoryModuleInit.parse(<Object?>[<String, Object?>{}]),
        throwsA(isA<MemoryModuleInitException>()),
      );
      expect(
        () => MemoryModuleInit.parse(<Object?>[
          <String, Object?>{'path': '研发', 'summary': 3},
        ]),
        throwsA(isA<MemoryModuleInitException>()),
      );
      expect(
        () => MemoryModuleInit.parse(<Object?>[
          <String, Object?>{
            'path': '研发',
            'objectRefs': <Object?>[1],
          },
        ]),
        throwsA(
          isA<MemoryModuleInitException>().having(
            (MemoryModuleInitException error) => error.message,
            'message',
            contains('对象 id 必须是字符串'),
          ),
        ),
      );
    });

    test('模块数量与总节点数有上限', () {
      final List<Object?> tooMany = <Object?>[
        for (int index = 0; index <= MemoryModuleInit.maxModules; index++)
          <String, Object?>{'path': '模块$index'},
      ];
      expect(
        () => MemoryModuleInit.parse(tooMany),
        throwsA(
          isA<MemoryModuleInitException>().having(
            (MemoryModuleInitException error) => error.message,
            'message',
            contains('超过上限'),
          ),
        ),
      );
    });
  });
}
