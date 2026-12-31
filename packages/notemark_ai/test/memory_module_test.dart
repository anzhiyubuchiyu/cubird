import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('parseObjectRef 支持 code / symbol / doc 三种前缀并拒绝越界路径', () {
    expect(parseObjectRef('code:lib/main.dart')?.kind, AssistantMemoryRefKind.code);
    expect(parseObjectRef('symbol:pkg.Foo.bar')?.kind, AssistantMemoryRefKind.symbol);
    expect(parseObjectRef('doc:note-123')?.kind, AssistantMemoryRefKind.doc);
    expect(parseObjectRef('code:../secret.txt'), isNull);
    expect(parseObjectRef('invalid:abc'), isNull);
  });

  test('normalizeMemoryModulePath 规范分隔符与空白', () {
    expect(normalizeMemoryModulePath(r' 研发\编辑器/ '), '研发/编辑器');
  });

  test('computeMemoryDedupHash 对标点与空白不敏感', () {
    final h1 = computeMemoryDedupHash(AssistantMemoryKind.decision, '使用 SQLite WAL 模式。');
    final h2 = computeMemoryDedupHash(AssistantMemoryKind.decision, '使用 sqlite   wal 模式!');
    expect(h1, equals(h2));
  });

  test('向量编解码与余弦相似度正确', () {
    final raw = encodeMemoryVector(const <double>[1.0, 2.0, 3.0]);
    final decoded = decodeMemoryVector(raw);
    expect(decoded.length, 3);
    expect(memoryCosineSimilarity(decoded, const <double>[1.0, 2.0, 3.0]), closeTo(1.0, 1e-6));
    expect(memoryCosineSimilarity(const <double>[1.0, 0.0], const <double>[0.0, 1.0]), closeTo(0.0, 1e-6));
  });
}
