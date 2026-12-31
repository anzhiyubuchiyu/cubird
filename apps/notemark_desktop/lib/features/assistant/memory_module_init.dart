import 'package:notemark_ai/notemark_ai.dart' show isProjectFileRef;

/// 模块节点初始化失败的原因，携带足以让用户判断的上下文。
class MemoryModuleInitException implements Exception {
  const MemoryModuleInitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次提交的模块行：完整路径、导航说明与归类的索引对象 id。
typedef MemoryModuleEntry = ({
  String name,
  String summary,
  List<String> objectRefs,
});

/// 模块节点初始化的提示词与提交校验。
///
/// 归纳由 Agent 会话完成：页面只负责打开会话并预填提示词，模型用
/// `memory_modules` (`action: 'initialize'`) 提交模块树，这里负责硬性校验与父级补全。
/// 校验不通过时整份拒绝，不会写入半份模块树。
abstract final class MemoryModuleInit {
  /// 允许的模块数量上限（模型提交的模块）。
  static const int maxModules = 80;

  /// 模块树上限：提交的模块加上由路径补出的父级不能超过它。
  static const int maxTreeModules = 240;

  /// 单个模块最多归类的索引对象数量。
  static const int maxObjectsPerModule = 40;

  /// 单段模块路径的最大长度。
  static const int maxPathCharacters = 200;

  /// 单个模块说明的最大长度。
  static const int maxSummaryCharacters = 200;

  /// 单段模块名的最大长度。
  static const int maxSegmentCharacters = 64;

  /// 打开模块初始化会话时预填的提示词。
  static String prompt({
    required String projectName,
    required bool hasIndex,
    required bool reinitializing,
  }) {
    final String label = projectName.trim().isEmpty
        ? 'the current project'
        : projectName.trim();
    final StringBuffer buffer = StringBuffer()
      ..writeln('Initialize memory module nodes for project "$label".')
      ..writeln()
      ..writeln(
        'This step produces only the module list: organize this project into a module tree so the user can quickly see how knowledge modules are structured.',
      )
      ..writeln()
      ..writeln('Available sources:')
      ..writeln(
        '- The current session working directory is the project root: read files and directories here with read / bash; do not inspect sibling project directories.',
      )
      ..writeln(
        '- Project memories: read via memory_search / memory_get (the project parameter is bound automatically; pass "$unclassifiedModuleName" as module to query unclassified memories).',
      )
      ..writeln(
        hasIndex
            ? '- A code index is available; use codebase_search_graph to inspect symbols and files to guide module grouping.'
            : '- No code index is available; leave objectRefs as an empty array for every module.',
      )
      ..writeln(
        reinitializing
            ? '- This project already has a module list: call memory_modules(action: "list") first, and keep still-valid paths and summaries instead of renaming or dropping useful groups unnecessarily.'
            : '- This project does not have a module list yet; do not read existing modules first.',
      )
      ..writeln()
      ..writeln('Module tree rules:')
      ..writeln(
        '- Size the tree to match the actual complexity of the project without padding or over-splitting; submit at most $maxModules modules (parent paths are auto-generated and do not count toward the limit).',
      )
      ..writeln(
        '- Provide each module as a full path separated by / (for example, "engineering/editor"); parent paths do not need to be listed separately.',
      )
      ..writeln(
        '- Paths must be canonical relative paths: no empty segments, dot segments (. or ..), colons, or invisible characters, and no leading or trailing /.',
      )
      ..writeln(
        '- Do not use "$unclassifiedModuleName" as a module name; it is reserved for the graph fallback node.',
      )
      ..writeln(
        '- Write summary as one concise sentence explaining how the module helps organize memories and navigation (matching the project language).',
      )
      ..writeln(
        '- objectRefs may only reference relevant project files as code:<repo-relative-path>, e.g., code:lib/main.dart. Leave empty if none apply.',
      )
      ..writeln()
      ..writeln(
        reinitializing
            ? 'This is a reinitialization: submitting will replace the existing module list; memory records themselves are unaffected.'
            : 'This project does not have a module list yet: submitting will create the module list; memory records themselves are unaffected.',
      )
      ..writeln(
        'When ready, call memory_modules(action: "initialize", modules: [...]) once with the complete module tree. If validation fails, fix the reported issues and resubmit. '
        'Do not write memory records or change module assignments on existing memories. Finish with a one-sentence summary of the module count and coverage.',
      );
    return buffer.toString();
  }

  /// 校验模型提交的模块数组，返回可直接落库的模块行。
  ///
  /// [objectIds] 限定允许关联的项目文件。
  /// 任一硬性条件不满足就抛出 [MemoryModuleInitException]，调用方整体放弃，
  /// 不会写入半份模块树。
  /// [objectLimit] 为空时只收集候选，调用方校验文件后再取前 [maxObjectsPerModule] 项。
  static List<MemoryModuleEntry> parse(
    Object? raw, {
    Set<String>? objectIds,
    int? objectLimit = maxObjectsPerModule,
  }) {
    if (raw is! List || raw.isEmpty) {
      throw const MemoryModuleInitException('提交内容缺少 modules 数组。');
    }
    if (raw.length > maxModules) {
      throw MemoryModuleInitException('模块数量 ${raw.length} 超过上限 $maxModules。');
    }
    final Map<String, MemoryModuleEntry> modules =
        <String, MemoryModuleEntry>{};
    for (final Object? item in raw) {
      if (item is! Map) {
        throw const MemoryModuleInitException('存在结构不完整的模块定义。');
      }
      final Object? rawPath = item['path'];
      final Object? rawSummary = item['summary'];
      final Object? rawObjects = item['objectRefs'];
      if (rawPath is! String) {
        throw const MemoryModuleInitException('存在缺少完整路径的模块定义。');
      }
      if (rawSummary != null && rawSummary is! String) {
        throw const MemoryModuleInitException('模块 summary 必须是字符串。');
      }
      if (rawObjects != null && rawObjects is! List) {
        throw const MemoryModuleInitException('模块 objectRefs 必须是数组。');
      }
      final String? path = canonicalPath(rawPath);
      if (path == null) {
        throw MemoryModuleInitException('模块路径不合法：${rawPath.trim()}。');
      }
      if (modules.containsKey(path)) {
        throw MemoryModuleInitException('模块路径重复：$path。');
      }
      final objectRefs = <String>{};
      for (final Object? value
          in (rawObjects as List<dynamic>?) ?? const <dynamic>[]) {
        if (value is! String) {
          throw MemoryModuleInitException('模块「$path」的对象 id 必须是字符串。');
        }
        final String objectId = value.trim();
        if (!isProjectFileRef(objectId)) continue;
        if (objectIds != null && !objectIds.contains(objectId)) continue;
        if (objectLimit != null && objectRefs.length >= objectLimit) break;
        objectRefs.add(objectId);
      }
      modules[path] = (
        name: path,
        summary: _bounded(
          (rawSummary as String?)?.trim() ?? '',
          maxSummaryCharacters,
        ),
        objectRefs: List<String>.unmodifiable(objectRefs),
      );
    }

    // 父级路径由 / 推出：模型只给出叶子时补出中间层，让记忆也能挂到父级模块。
    for (final String path in modules.keys.toList()) {
      final List<String> parts = path.split('/');
      for (int depth = 1; depth < parts.length; depth++) {
        final String parent = parts.take(depth).join('/');
        modules.putIfAbsent(
          parent,
          () => (name: parent, summary: '', objectRefs: const <String>[]),
        );
      }
    }
    if (modules.length > maxTreeModules) {
      throw MemoryModuleInitException(
        '模块树节点数量 ${modules.length}（含父级路径）超过上限 $maxTreeModules。',
      );
    }
    return List<MemoryModuleEntry>.unmodifiable(
      modules.values.toList()..sort(
        (MemoryModuleEntry a, MemoryModuleEntry b) => a.name.compareTo(b.name),
      ),
    );
  }

  /// 模块路径的规范形式；不是规范相对路径时返回 null。
  ///
  /// 允许中文、空格与括号，不允许空段、点段、冒号、不可见字符与「未分类」段名。
  static String? canonicalPath(String raw) {
    final String value = raw.replaceAll('\\', '/').trim();
    if (value.isEmpty || value.runes.length > maxPathCharacters) return null;
    if (_unsafePathCharacters.hasMatch(value)) return null;
    final List<String> parts = value.split('/');
    for (final String part in parts) {
      final String segment = part.trim();
      if (segment.isEmpty || segment == '.' || segment == '..') return null;
      if (segment == unclassifiedModuleName) return null;
      if (segment.runes.length > maxSegmentCharacters) return null;
    }
    return parts.map((String part) => part.trim()).join('/');
  }

  /// 记忆挂不上模块时图谱合成的兜底节点名；模块路径不得使用它。
  static const String unclassifiedModuleName = '未分类';

  static final RegExp _unsafePathCharacters = RegExp(r'[\\:\x00-\x1F\x7F]');

  static String _bounded(String value, int maxCharacters) =>
      value.runes.length > maxCharacters
      ? String.fromCharCodes(value.runes.take(maxCharacters))
      : value;
}
