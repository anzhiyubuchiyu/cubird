import 'dart:typed_data';

/// 记忆条目类型。
enum AssistantMemoryKind {
  fact('fact', '事实'),
  preference('preference', '偏好'),
  decision('decision', '决定'),
  lesson('lesson', '踩坑经验'),
  constraint('constraint', '硬约束'),
  handoff('handoff', '任务交接'),
  module('module', '模块');

  const AssistantMemoryKind(this.wireName, this.label);

  final String wireName;
  final String label;

  static const Set<AssistantMemoryKind> recordKinds = <AssistantMemoryKind>{
    fact,
    preference,
    decision,
    lesson,
    constraint,
    handoff,
  };

  /// 按类型设定的衰减半衰期（天）；null 表示免衰减。
  int? get halfLifeDays => switch (this) {
    constraint => null,
    handoff => 7,
    lesson => 90,
    fact => 120,
    decision || preference => 180,
    module => null,
  };

  static AssistantMemoryKind fromWire(String? value) {
    for (final AssistantMemoryKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return AssistantMemoryKind.fact;
  }

  static AssistantMemoryKind? tryFromWire(String? value) {
    for (final AssistantMemoryKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }
}

/// 记忆作用域。
enum AssistantMemoryScope {
  global('global'),
  project('project'),
  conversation('conversation');

  const AssistantMemoryScope(this.wireName);
  final String wireName;

  static AssistantMemoryScope fromWire(String? value) {
    for (final AssistantMemoryScope scope in values) {
      if (scope.wireName == value) return scope;
    }
    return AssistantMemoryScope.project;
  }
}

/// 记忆生命周期状态。
enum AssistantMemoryStatus {
  active('active', '有效'),
  superseded('superseded', '已取代'),
  conflicted('conflicted', '冲突待决'),
  archived('archived', '已归档');

  const AssistantMemoryStatus(this.wireName, this.label);
  final String wireName;
  final String label;

  static AssistantMemoryStatus fromWire(String? value) {
    for (final AssistantMemoryStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantMemoryStatus.active;
  }
}

/// 记忆写入来源。
enum AssistantMemoryOrigin {
  userExplicit('user_explicit', '用户明确'),
  distilled('distilled', '自动蒸馏'),
  consolidated('consolidated', '整理归纳'),
  manualUi('manual_ui', '界面编辑');

  const AssistantMemoryOrigin(this.wireName, this.label);
  final String wireName;
  final String label;

  static AssistantMemoryOrigin fromWire(String? value) {
    for (final AssistantMemoryOrigin origin in values) {
      if (origin.wireName == value) return origin;
    }
    return AssistantMemoryOrigin.userExplicit;
  }
}

/// 对象引用类型。
enum AssistantMemoryRefKind {
  code('code'),
  symbol('symbol'),
  doc('doc');

  const AssistantMemoryRefKind(this.wireName);
  final String wireName;

  static AssistantMemoryRefKind? tryFromWire(String? value) {
    for (final AssistantMemoryRefKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return null;
  }
}

/// 对象引用核验状态。
enum AssistantMemoryRefState {
  valid('valid'),
  stale('stale'),
  missing('missing');

  const AssistantMemoryRefState(this.wireName);
  final String wireName;

  static AssistantMemoryRefState fromWire(String? value) {
    for (final AssistantMemoryRefState state in values) {
      if (state.wireName == value) return state;
    }
    return AssistantMemoryRefState.valid;
  }
}

/// 审校提案类型。
enum AssistantMemoryProposalKind {
  merge('merge', '合并重复'),
  delete('delete', '删除记忆'),
  archive('archive', '归档冷记忆'),
  resolveConflict('resolve_conflict', '解决冲突'),
  promoteConstraint('promote_constraint', '晋升约束'),
  updatePage('update_page', '更新活文档'),
  staleRef('stale_ref', '过期引用');

  const AssistantMemoryProposalKind(this.wireName, this.label);
  final String wireName;
  final String label;

  static AssistantMemoryProposalKind fromWire(String? value) {
    for (final AssistantMemoryProposalKind kind in values) {
      if (kind.wireName == value) return kind;
    }
    return AssistantMemoryProposalKind.merge;
  }
}

/// 审校提案状态。
enum AssistantMemoryProposalStatus {
  pending('pending'),
  accepted('accepted'),
  dismissed('dismissed');

  const AssistantMemoryProposalStatus(this.wireName);
  final String wireName;

  static AssistantMemoryProposalStatus fromWire(String? value) {
    for (final AssistantMemoryProposalStatus status in values) {
      if (status.wireName == value) return status;
    }
    return AssistantMemoryProposalStatus.pending;
  }
}

/// 记忆关系边类型常量（与数据库 CHECK 约束一致）。
abstract final class MemoryEdgeRelations {
  static const String supersedes = 'supersedes';
  static const String contradicts = 'contradicts';
  static const String supports = 'supports';
  static const String derivedFrom = 'derived_from';
  static const String mentions = 'mentions';
  static const String coOccurs = 'co_occurs';
  static const String aboutObject = 'about_object';
  static const String relatesTo = 'relates_to';

  static const Set<String> all = <String>{
    supersedes,
    contradicts,
    supports,
    derivedFrom,
    mentions,
    coOccurs,
    aboutObject,
    relatesTo,
  };
}

/// 记忆与项目对象的显式引用。
class AssistantMemoryObjectRef {
  const AssistantMemoryObjectRef({
    required this.refId,
    required this.kind,
    this.state = AssistantMemoryRefState.valid,
    this.contentHash = '',
    this.checkedMs = 0,
  });

  final String refId;
  final AssistantMemoryRefKind kind;
  final AssistantMemoryRefState state;
  final String contentHash;
  final int checkedMs;

  String get path => refId.substring(kind.wireName.length + 1);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'refId': refId,
    'kind': kind.wireName,
    'state': state.wireName,
    if (contentHash.isNotEmpty) 'contentHash': contentHash,
    if (checkedMs > 0) 'checkedMs': checkedMs,
  };

  factory AssistantMemoryObjectRef.fromRefId(
    String refId, {
    AssistantMemoryRefState state = AssistantMemoryRefState.valid,
    String contentHash = '',
    int checkedMs = 0,
  }) {
    final parsed = parseObjectRef(refId);
    if (parsed == null) {
      throw FormatException('非法的对象引用：$refId');
    }
    return AssistantMemoryObjectRef(
      refId: refId.trim(),
      kind: parsed.kind,
      state: state,
      contentHash: contentHash,
      checkedMs: checkedMs,
    );
  }
}

final _invalidFileRefCharacters = RegExp(r'[\\:\x00-\x1F\x7F]');

/// 文件引用使用项目相对路径 `code:<相对路径>`；存在性与链接边界由宿主核验。
bool isProjectFileRef(String ref) {
  if (!ref.startsWith('code:')) return false;
  final path = ref.substring(5);
  return path.isNotEmpty &&
      !path.contains(_invalidFileRefCharacters) &&
      path
          .split('/')
          .every((part) => part.isNotEmpty && part != '.' && part != '..');
}

/// 解析统一对象引用：`code:<rel>`、`symbol:<qn>`、`doc:<id>`。
({AssistantMemoryRefKind kind, String target})? parseObjectRef(String raw) {
  final String ref = raw.trim();
  if (ref.startsWith('code:')) {
    return isProjectFileRef(ref)
        ? (kind: AssistantMemoryRefKind.code, target: ref.substring(5))
        : null;
  }
  if (ref.startsWith('symbol:')) {
    final String target = ref.substring(7).trim();
    return target.isEmpty ? null : (kind: AssistantMemoryRefKind.symbol, target: target);
  }
  if (ref.startsWith('doc:')) {
    final String target = ref.substring(4).trim();
    return target.isEmpty ? null : (kind: AssistantMemoryRefKind.doc, target: target);
  }
  return null;
}

bool isValidObjectRef(String raw) => parseObjectRef(raw) != null;

/// 原子记忆记录：L0（title）/ L1（summary）/ L2（body + rawQuote）与双时态元数据。
class AssistantMemoryRecord {
  const AssistantMemoryRecord({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.createdMs,
    this.scope = AssistantMemoryScope.project,
    this.projectId = '',
    this.module = '',
    this.conversationId = '',
    this.turnId = '',
    this.sourceMsgStart,
    this.sourceMsgEnd,
    this.summary = '',
    this.rawQuote = '',
    int? validFromMs,
    this.invalidAtMs,
    this.supersedesId,
    this.supersededById,
    this.status = AssistantMemoryStatus.active,
    this.origin = AssistantMemoryOrigin.userExplicit,
    this.confidence = 1.0,
    this.proofCount = 1,
    this.pinned = false,
    this.manualModule = false,
    this.accessCount = 0,
    this.lastAccessedMs,
    this.dedupHash = '',
    int? updatedMs,
    this.entities = const <String>[],
    this.objectRefs = const <String>[],
    this.objectRefEntries = const <AssistantMemoryObjectRef>[],
  }) : validFromMs = validFromMs ?? createdMs,
       updatedMs = updatedMs ?? createdMs;

  final String id;
  final AssistantMemoryScope scope;
  final String projectId;
  final String module;

  /// 发起写入的会话 id；子代理为 `<父会话 id>--sub--<子代理 id>`。
  final String conversationId;
  final String turnId;
  final int? sourceMsgStart;
  final int? sourceMsgEnd;

  final AssistantMemoryKind kind;

  /// L0 短标题（≤80 字符）。
  final String title;

  /// L1 一句话要点（≤200 字符）。
  final String summary;

  /// L2 完整正文（≤1200 字符）。
  final String body;

  /// 逐字原话或关键证据摘录（≤600 字符）。
  final String rawQuote;

  /// 生效与失效时间戳；`invalidAtMs == null` 表示当前有效。
  final int validFromMs;
  final int? invalidAtMs;
  final String? supersedesId;
  final String? supersededById;
  final AssistantMemoryStatus status;

  final AssistantMemoryOrigin origin;
  final double confidence;
  final int proofCount;
  final bool pinned;
  final bool manualModule;
  final int accessCount;
  final int? lastAccessedMs;

  final String dedupHash;
  final int createdMs;
  final int updatedMs;

  final List<String> entities;
  final List<String> objectRefs;
  final List<AssistantMemoryObjectRef> objectRefEntries;

  bool get isCurrent =>
      invalidAtMs == null &&
      (status == AssistantMemoryStatus.active ||
          status == AssistantMemoryStatus.conflicted);

  bool get hasStaleRef => objectRefEntries.any(
    (AssistantMemoryObjectRef ref) => ref.state != AssistantMemoryRefState.valid,
  );

  /// 供提示词与工具使用的紧凑单行标签。
  String get displaySummary =>
      summary.trim().isNotEmpty ? summary.trim() : title.trim();

  AssistantMemoryRecord copyWith({
    AssistantMemoryScope? scope,
    String? projectId,
    String? module,
    String? title,
    String? summary,
    String? body,
    String? rawQuote,
    int? validFromMs,
    int? invalidAtMs,
    bool clearInvalidAt = false,
    String? supersedesId,
    String? supersededById,
    AssistantMemoryStatus? status,
    AssistantMemoryOrigin? origin,
    double? confidence,
    int? proofCount,
    bool? pinned,
    bool? manualModule,
    int? accessCount,
    int? lastAccessedMs,
    String? dedupHash,
    int? updatedMs,
    List<String>? entities,
    List<String>? objectRefs,
    List<AssistantMemoryObjectRef>? objectRefEntries,
  }) => AssistantMemoryRecord(
    id: id,
    scope: scope ?? this.scope,
    projectId: projectId ?? this.projectId,
    module: module ?? this.module,
    conversationId: conversationId,
    turnId: turnId,
    sourceMsgStart: sourceMsgStart,
    sourceMsgEnd: sourceMsgEnd,
    kind: kind,
    title: title ?? this.title,
    summary: summary ?? this.summary,
    body: body ?? this.body,
    rawQuote: rawQuote ?? this.rawQuote,
    validFromMs: validFromMs ?? this.validFromMs,
    invalidAtMs: clearInvalidAt ? null : (invalidAtMs ?? this.invalidAtMs),
    supersedesId: supersedesId ?? this.supersedesId,
    supersededById: supersededById ?? this.supersededById,
    status: status ?? this.status,
    origin: origin ?? this.origin,
    confidence: confidence ?? this.confidence,
    proofCount: proofCount ?? this.proofCount,
    pinned: pinned ?? this.pinned,
    manualModule: manualModule ?? this.manualModule,
    accessCount: accessCount ?? this.accessCount,
    lastAccessedMs: lastAccessedMs ?? this.lastAccessedMs,
    dedupHash: dedupHash ?? this.dedupHash,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
    entities: entities ?? this.entities,
    objectRefs: objectRefs ?? this.objectRefs,
    objectRefEntries: objectRefEntries ?? this.objectRefEntries,
  );

  /// L0 紧凑索引视图（供 `memory_search` 返回）。
  Map<String, dynamic> toIndexJson({
    List<String> conflictIds = const <String>[],
  }) => <String, dynamic>{
    'id': id,
    'kind': kind.wireName,
    'scope': scope.wireName,
    if (projectId.isNotEmpty) 'projectId': projectId,
    if (module.isNotEmpty) 'module': module,
    'title': title,
    if (summary.isNotEmpty) 'summary': summary,
    'status': status.wireName,
    'origin': origin.wireName,
    'confidence': confidence,
    if (pinned) 'pinned': true,
    'validFromMs': validFromMs,
    if (invalidAtMs != null) 'invalidAtMs': invalidAtMs,
    if (objectRefs.isNotEmpty) 'objectRefs': objectRefs,
    if (hasStaleRef) 'hasStaleRef': true,
    if (conflictIds.isNotEmpty) 'conflictIds': conflictIds,
  };

  /// L2 完整详情视图（供 `memory_get` 与界面详情）。
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'scope': scope.wireName,
    'projectId': projectId,
    'module': module,
    'conversationId': conversationId,
    'turnId': turnId,
    if (sourceMsgStart != null) 'sourceMsgStart': sourceMsgStart,
    if (sourceMsgEnd != null) 'sourceMsgEnd': sourceMsgEnd,
    'kind': kind.wireName,
    'title': title,
    'summary': summary,
    'body': body,
    if (rawQuote.isNotEmpty) 'rawQuote': rawQuote,
    'validFromMs': validFromMs,
    if (invalidAtMs != null) 'invalidAtMs': invalidAtMs,
    if (supersedesId != null) 'supersedesId': supersedesId,
    if (supersededById != null) 'supersededById': supersededById,
    'status': status.wireName,
    'origin': origin.wireName,
    'confidence': confidence,
    'proofCount': proofCount,
    'pinned': pinned,
    'manualModule': manualModule,
    'accessCount': accessCount,
    if (lastAccessedMs != null) 'lastAccessedMs': lastAccessedMs,
    'dedupHash': dedupHash,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
    'entities': entities,
    'objectRefs': objectRefs,
    if (objectRefEntries.isNotEmpty)
      'objectRefEntries': <Map<String, dynamic>>[
        for (final AssistantMemoryObjectRef entry in objectRefEntries)
          entry.toJson(),
      ],
  };
}

/// 混合检索命中及可解释信号。
class AssistantMemorySearchMatch {
  const AssistantMemorySearchMatch({
    required this.record,
    required this.score,
    this.matchedChannels = const <String>[],
    this.matchedFields = const <String>[],
    this.matchedTerms = const <String>[],
    this.snippet = '',
    this.conflictIds = const <String>[],
  });

  final AssistantMemoryRecord record;
  final double score;
  final List<String> matchedChannels;
  final List<String> matchedFields;
  final List<String> matchedTerms;
  final String snippet;
  final List<String> conflictIds;

  Map<String, dynamic> toIndexJson() => <String, dynamic>{
    ...record.toIndexJson(conflictIds: conflictIds),
    'score': double.parse(score.toStringAsFixed(4)),
    if (matchedChannels.isNotEmpty) 'channels': matchedChannels,
    if (matchedFields.isNotEmpty) 'matchedFields': matchedFields,
    if (snippet.isNotEmpty) 'snippet': snippet,
  };
}

/// 子代理子会话 id 分隔符：`<父会话 id>--sub--<子代理 id>`。
const String assistantSubAgentSessionSeparator = '--sub--';

/// 会话 id 的真实归属会话：子代理归到父会话，其它会话返回自身。
String memoryConversationOwnerId(String conversationId) {
  final int index = conversationId.indexOf(assistantSubAgentSessionSeparator);
  return index <= 0 ? conversationId : conversationId.substring(0, index);
}

/// 记忆模块的完整路径规范形式。
String normalizeMemoryModulePath(String path) => path
    .replaceAll('\\', '/')
    .split('/')
    .map((String part) => part.trim())
    .where((String part) => part.isNotEmpty)
    .join('/');

/// 记忆模块：按项目隔离的知识导航树节点。
class AssistantMemoryModule {
  const AssistantMemoryModule({
    required this.id,
    required this.name,
    required this.updatedMs,
    this.projectId = '',
    this.summary = '',
    this.objectRefs = const <String>[],
  });

  final String id;
  final String name;
  final int updatedMs;
  final String projectId;
  final String summary;
  final List<String> objectRefs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'updatedMs': updatedMs,
    'projectId': projectId,
    'summary': summary,
    'objectRefs': objectRefs,
  };

  AssistantMemoryModule copyWith({
    String? name,
    int? updatedMs,
    String? projectId,
    String? summary,
    List<String>? objectRefs,
  }) => AssistantMemoryModule(
    id: id,
    name: name ?? this.name,
    updatedMs: updatedMs ?? this.updatedMs,
    projectId: projectId ?? this.projectId,
    summary: summary ?? this.summary,
    objectRefs: objectRefs ?? this.objectRefs,
  );
}

/// 项目活文档（Living Page / Mental Model）。
class AssistantMemoryPage {
  const AssistantMemoryPage({
    required this.id,
    required this.projectId,
    required this.slug,
    required this.title,
    required this.updatedMs,
    this.summary = '',
    this.bodyMd = '',
    this.sourceMemoryIds = const <String>[],
    this.userEdited = false,
    this.version = 1,
  });

  static const List<String> standardSlugs = <String>[
    'overview',
    'conventions',
    'decisions',
    'preferences',
  ];

  static String titleForSlug(String slug) => switch (slug) {
    'overview' => '项目概览',
    'conventions' => '约定与约束',
    'decisions' => '关键决策',
    'preferences' => '偏好设置',
    _ => slug,
  };

  final String id;
  final String projectId;
  final String slug;
  final String title;
  final String summary;
  final String bodyMd;
  final List<String> sourceMemoryIds;
  final bool userEdited;
  final int version;
  final int updatedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'projectId': projectId,
    'slug': slug,
    'title': title,
    'summary': summary,
    'bodyMd': bodyMd,
    'sourceMemoryIds': sourceMemoryIds,
    'userEdited': userEdited,
    'version': version,
    'updatedMs': updatedMs,
  };
}

/// 审校收件箱提案。
class AssistantMemoryProposal {
  const AssistantMemoryProposal({
    required this.id,
    required this.projectId,
    required this.kind,
    required this.targetIds,
    required this.proposedPayload,
    required this.createdMs,
    this.evidence = '',
    this.status = AssistantMemoryProposalStatus.pending,
    this.resolvedMs,
  });

  final String id;
  final String projectId;
  final AssistantMemoryProposalKind kind;
  final List<String> targetIds;
  final Map<String, dynamic> proposedPayload;
  final String evidence;
  final AssistantMemoryProposalStatus status;
  final int createdMs;
  final int? resolvedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'projectId': projectId,
    'kind': kind.wireName,
    'targetIds': targetIds,
    'proposedPayload': proposedPayload,
    'evidence': evidence,
    'status': status.wireName,
    'createdMs': createdMs,
    if (resolvedMs != null) 'resolvedMs': resolvedMs,
  };
}

/// 自动蒸馏水位状态。
class AssistantMemoryDistillState {
  const AssistantMemoryDistillState({
    required this.conversationId,
    this.lastDistilledPosition = -1,
    this.lastDistilledMs = 0,
    this.lastReason = '',
    this.status = 'idle',
    this.lastError = '',
  });

  final String conversationId;
  final int lastDistilledPosition;
  final int lastDistilledMs;
  final String lastReason;
  final String status;
  final String lastError;
}

/// 计算规范化记忆文本的去重哈希（FNV-1a 64-bit 双轮，零外部依赖）。
String computeMemoryDedupHash(AssistantMemoryKind kind, String text) {
  final String normalized = text
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'[，。！？、；：,.!?;:()（）「」『』"\x27`]+'), '')
      .trim();
  final String input = '${kind.wireName}|$normalized';
  int h1 = 0xcbf29ce484222325;
  int h2 = 0x84222325cbf29ce4;
  for (final int unit in input.codeUnits) {
    h1 ^= unit;
    h1 = (h1 * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    h2 ^= unit ^ 0x9e3779b9;
    h2 = (h2 * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return '${h1.toRadixString(16).padLeft(16, '0')}'
      '${h2.toRadixString(16).padLeft(8, '0').substring(0, 8)}';
}

/// 从正文自动提取短标题（≤80 字符）。
String deriveMemoryTitle(String body, {int maxRunes = 80}) {
  final String singleLine = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  final List<int> runes = singleLine.runes.toList();
  if (runes.length <= maxRunes) return singleLine;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}

/// 从正文自动提取一句话要点（≤200 字符）。
String deriveMemorySummary(String body, {int maxRunes = 200}) {
  final String singleLine = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  final List<int> runes = singleLine.runes.toList();
  if (runes.length <= maxRunes) return singleLine;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}

/// 文本按字符数（runes）截断，返回结果总字符数不超过 [maxRunes]。
String truncateMemoryRunes(String value, int maxRunes) {
  if (maxRunes <= 0) return '';
  final List<int> runes = value.runes.toList();
  if (runes.length <= maxRunes) return value;
  if (maxRunes == 1) return '…';
  return '${String.fromCharCodes(runes.take(maxRunes - 1))}…';
}

/// 把 `float32` 向量编解码为小端序字节，供预留 `memory_vectors` 表使用。
Uint8List encodeMemoryVector(List<double> vector) {
  final Float32List data = Float32List(vector.length);
  for (int i = 0; i < vector.length; i++) {
    data[i] = vector[i];
  }
  return data.buffer.asUint8List();
}

List<double> decodeMemoryVector(Uint8List bytes) {
  final ByteData view = ByteData.sublistView(bytes);
  final int count = bytes.length ~/ 4;
  return List<double>.generate(
    count,
    (int i) => view.getFloat32(i * 4, Endian.little),
    growable: false,
  );
}
