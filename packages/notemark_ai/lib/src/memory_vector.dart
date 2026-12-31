import 'dart:math' as math;

/// 预留的向量嵌入提供器接口；默认使用 [NoopMemoryVectorProvider]（零外部依赖）。
abstract interface class MemoryVectorProvider {
  String get modelId;
  int get dimensions;
  bool get enabled;
  Future<List<List<double>>> embed(List<String> texts);
}

/// 预留的向量索引存储接口；默认使用 [NoopMemoryVectorStore]。
abstract interface class MemoryVectorStore {
  Future<void> upsert({
    required String memoryId,
    required String modelId,
    required List<double> vector,
    required String contentHash,
  });

  Future<void> delete(String memoryId);

  Future<List<({String memoryId, double score})>> search({
    required List<double> queryVector,
    required String projectId,
    required int limit,
    Set<String>? allowIds,
  });
}

/// 默认空向量提供器：不加载本地模型，不发起网络请求。
final class NoopMemoryVectorProvider implements MemoryVectorProvider {
  const NoopMemoryVectorProvider();

  @override
  String get modelId => '';

  @override
  int get dimensions => 0;

  @override
  bool get enabled => false;

  @override
  Future<List<List<double>>> embed(List<String> texts) async =>
      const <List<double>>[];
}

/// 默认空向量存储：仅作接口占位，检索时自动跳过向量路。
final class NoopMemoryVectorStore implements MemoryVectorStore {
  const NoopMemoryVectorStore();

  @override
  Future<void> upsert({
    required String memoryId,
    required String modelId,
    required List<double> vector,
    required String contentHash,
  }) async {}

  @override
  Future<void> delete(String memoryId) async {}

  @override
  Future<List<({String memoryId, double score})>> search({
    required List<double> queryVector,
    required String projectId,
    required int limit,
    Set<String>? allowIds,
  }) async => const <({String memoryId, double score})>[];
}

/// 计算两个等长向量的余弦相似度；零向量或维度不匹配返回 0。
double memoryCosineSimilarity(List<double> a, List<double> b) {
  if (a.isEmpty || a.length != b.length) return 0;
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (int i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0 || normB == 0) return 0;
  return dot / (math.sqrt(normA) * math.sqrt(normB));
}
