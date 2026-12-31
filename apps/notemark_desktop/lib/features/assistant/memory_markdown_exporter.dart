import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

/// 将项目的 SQLite 记忆与活文档单向导出为可读 Markdown 目录视图。
class MemoryMarkdownExporter {
  const MemoryMarkdownExporter();

  Future<({Directory directory, int memories, int pages})> exportProject({
    required NotemarkDatabase aiDatabase,
    required String projectId,
    required String projectName,
    required String outputDirectory,
  }) async {
    final Directory root = Directory(outputDirectory);
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    final Directory pagesDir = Directory(p.join(root.path, 'pages'));
    final Directory memoriesDir = Directory(p.join(root.path, 'memories'));
    await pagesDir.create(recursive: true);
    await memoriesDir.create(recursive: true);

    final List<AssistantMemoryRecord> records =
        await SqliteAssistantMemoryStore(aiDatabase).listAll(
          projectId: projectId,
          includeSuperseded: true,
        );
    final List<AssistantMemoryPage> pages =
        await SqliteAssistantMemoryPageStore(aiDatabase)
            .listForProject(projectId);

    for (final AssistantMemoryPage page in pages) {
      final File file = File(p.join(pagesDir.path, '${_safeFileName(page.slug)}.md'));
      final StringBuffer contentBuf = StringBuffer()
        ..writeln('---')
        ..writeln('slug: ${page.slug}')
        ..writeln('version: ${page.version}')
        ..writeln('userEdited: ${page.userEdited}')
        ..writeln('---')
        ..writeln()
        ..writeln('# ${page.title}')
        ..writeln()
        ..writeln(page.bodyMd);
      await file.writeAsString(contentBuf.toString());
    }

    final StringBuffer index = StringBuffer()
      ..writeln('# $projectName 记忆索引')
      ..writeln()
      ..writeln('## 活文档')
      ..writeln();
    for (final AssistantMemoryPage page in pages) {
      index.writeln('- [${page.title}](pages/${_safeFileName(page.slug)}.md)：${page.summary}');
    }
    index
      ..writeln()
      ..writeln('## 记忆条目')
      ..writeln();

    for (final AssistantMemoryRecord record in records) {
      final Directory kindDir = Directory(
        p.join(memoriesDir.path, record.kind.wireName),
      );
      await kindDir.create(recursive: true);
      final String fileName = '${_safeFileName(record.id)}.md';
      final File file = File(p.join(kindDir.path, fileName));
      final StringBuffer contentBuf = StringBuffer()
        ..writeln('---')
        ..writeln('id: ${record.id}')
        ..writeln('kind: ${record.kind.wireName}')
        ..writeln('status: ${record.status.wireName}')
        ..writeln('origin: ${record.origin.wireName}')
        ..writeln('module: ${record.module}')
        ..writeln('validFromMs: ${record.validFromMs}')
        ..writeln('invalidAtMs: ${record.invalidAtMs ?? ''}')
        ..writeln('pinned: ${record.pinned}')
        ..writeln('entities: [${record.entities.join(', ')}]')
        ..writeln('objectRefs: [${record.objectRefs.join(', ')}]')
        ..writeln('---')
        ..writeln()
        ..writeln('# ${record.title}')
        ..writeln()
        ..writeln(record.body)
        ..writeln(
          record.rawQuote.isEmpty ? '' : '\n> 原话摘录：${record.rawQuote}\n',
        );
      await file.writeAsString(contentBuf.toString());
      final String statusTag = record.isCurrent ? '' : ' [${record.status.label}]';
      index.writeln(
        '- [${record.kind.label}$statusTag · ${record.title}](memories/${record.kind.wireName}/$fileName)',
      );
    }

    await File(p.join(root.path, 'MEMORY.md')).writeAsString(index.toString());
    return (directory: root, memories: records.length, pages: pages.length);
  }

  static String _safeFileName(String raw) =>
      raw.replaceAll(RegExp(r'[^A-Za-z0-9._\-\u4E00-\u9FFF]+'), '_');
}
