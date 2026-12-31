/// 空间库家族 B：AI 会话、任务执行、学习/记忆、内容历史。
const List<String> spaceServicesSchema = <String>[
  // ── AI 会话 ──────────────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS conversations (
  id TEXT PRIMARY KEY,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS messages (
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL,
  PRIMARY KEY (conversation_id, position)
)''',
  // ── 消息全文与子串检索索引（外部内容视图 + 触发器同步） ──────────────
  // tool 正文仅索引前 8192 字符，避免大体积机器输出撑大索引；不索引 reasoning 等私有字段。
  '''
CREATE VIEW IF NOT EXISTS messages_fts_src AS
SELECT
  rowid AS id,
  CASE
    WHEN json_valid(payload) AND json_extract(payload, '\$.role') = 'tool'
      THEN substr(COALESCE(json_extract(payload, '\$.content'), ''), 1, 8192)
    WHEN json_valid(payload)
      THEN COALESCE(json_extract(payload, '\$.content'), '')
    ELSE ''
  END AS content,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolName'), '') ELSE '' END AS tool_name,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolCalls'), '') ELSE '' END AS tool_calls
FROM messages''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
  content,
  tool_name,
  tool_calls,
  content='messages_fts_src',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
)''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_insert AFTER INSERT ON messages
BEGIN
  INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
  VALUES (
    new.rowid,
    CASE
      WHEN json_valid(new.payload) AND json_extract(new.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(new.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(new.payload)
        THEN COALESCE(json_extract(new.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_delete AFTER DELETE ON messages
BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
  VALUES (
    'delete',
    old.rowid,
    CASE
      WHEN json_valid(old.payload) AND json_extract(old.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(old.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(old.payload)
        THEN COALESCE(json_extract(old.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_update AFTER UPDATE ON messages
BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
  VALUES (
    'delete',
    old.rowid,
    CASE
      WHEN json_valid(old.payload) AND json_extract(old.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(old.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(old.payload)
        THEN COALESCE(json_extract(old.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolCalls'), '') ELSE '' END
  );
  INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
  VALUES (
    new.rowid,
    CASE
      WHEN json_valid(new.payload) AND json_extract(new.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(new.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(new.payload)
        THEN COALESCE(json_extract(new.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  // trigram 仅覆盖非 tool、非内部代理（--sub-- / team:）消息且排除 toolCalls JSON，用于中文与子串检索。
  '''
CREATE VIEW IF NOT EXISTS messages_fts_trigram_src AS
SELECT
  rowid AS id,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.content'), '') ELSE '' END AS content,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolName'), '') ELSE '' END AS tool_name
FROM messages
WHERE json_valid(payload)
  AND COALESCE(json_extract(payload, '\$.role'), '') != 'tool'
  AND instr(conversation_id, '--sub--') = 0
  AND conversation_id NOT LIKE 'team:%' ''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts_trigram USING fts5(
  content,
  tool_name,
  content='messages_fts_trigram_src',
  content_rowid='id',
  tokenize='trigram'
)''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_insert AFTER INSERT ON messages
WHEN json_valid(new.payload)
  AND COALESCE(json_extract(new.payload, '\$.role'), '') != 'tool'
  AND instr(new.conversation_id, '--sub--') = 0
  AND new.conversation_id NOT LIKE 'team:%'
BEGIN
  INSERT INTO messages_fts_trigram(rowid, content, tool_name)
  VALUES (
    new.rowid,
    COALESCE(json_extract(new.payload, '\$.content'), ''),
    COALESCE(json_extract(new.payload, '\$.toolName'), '')
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_delete AFTER DELETE ON messages
WHEN json_valid(old.payload)
  AND COALESCE(json_extract(old.payload, '\$.role'), '') != 'tool'
  AND instr(old.conversation_id, '--sub--') = 0
  AND old.conversation_id NOT LIKE 'team:%'
BEGIN
  INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name)
  VALUES (
    'delete',
    old.rowid,
    COALESCE(json_extract(old.payload, '\$.content'), ''),
    COALESCE(json_extract(old.payload, '\$.toolName'), '')
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_update AFTER UPDATE ON messages
BEGIN
  INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name)
  SELECT
    'delete',
    old.rowid,
    COALESCE(json_extract(old.payload, '\$.content'), ''),
    COALESCE(json_extract(old.payload, '\$.toolName'), '')
  WHERE json_valid(old.payload)
    AND COALESCE(json_extract(old.payload, '\$.role'), '') != 'tool'
    AND instr(old.conversation_id, '--sub--') = 0
    AND old.conversation_id NOT LIKE 'team:%';
  INSERT INTO messages_fts_trigram(rowid, content, tool_name)
  SELECT
    new.rowid,
    COALESCE(json_extract(new.payload, '\$.content'), ''),
    COALESCE(json_extract(new.payload, '\$.toolName'), '')
  WHERE json_valid(new.payload)
    AND COALESCE(json_extract(new.payload, '\$.role'), '') != 'tool'
    AND instr(new.conversation_id, '--sub--') = 0
    AND new.conversation_id NOT LIKE 'team:%';
END''',
  '''
CREATE TABLE IF NOT EXISTS turn_previews (
  id TEXT PRIMARY KEY,
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  message_id TEXT NOT NULL,
  source_position INTEGER NOT NULL,
  created_at TEXT NOT NULL,
  module TEXT NOT NULL,
  accepted INTEGER NOT NULL,
  failed INTEGER NOT NULL,
  top_level INTEGER NOT NULL,
  search_text TEXT NOT NULL,
  payload TEXT NOT NULL,
  memory_payload TEXT NOT NULL,
  recent_payload TEXT NOT NULL
)''',
  '''
CREATE INDEX IF NOT EXISTS turn_previews_recent
  ON turn_previews(top_level, created_at DESC, id, accepted, failed)''',
  '''
CREATE TABLE IF NOT EXISTS assistant_agent_runs (
  id TEXT PRIMARY KEY,
  conversation_id TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload))
)''',
  '''
CREATE INDEX IF NOT EXISTS assistant_agent_runs_conversation
  ON assistant_agent_runs(conversation_id)''',
  // ── 记忆系统 ──────────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS learning_objects (
  kind TEXT NOT NULL CHECK(kind IN ('content','collection','author')),
  id TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload)),
  content_type TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL DEFAULT '',
  updated_ms INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(kind,id)
)''',
  '''
CREATE INDEX IF NOT EXISTS learning_feed_idx
  ON learning_objects(kind, deleted, updated_ms DESC, id)''',
  '''
CREATE TABLE IF NOT EXISTS memories (
  id TEXT PRIMARY KEY,
  scope TEXT NOT NULL CHECK(scope IN ('global','project','conversation')),
  project_id TEXT NOT NULL DEFAULT '',
  module_path TEXT NOT NULL DEFAULT '',
  conversation_id TEXT NOT NULL DEFAULT '',
  turn_id TEXT NOT NULL DEFAULT '',
  source_msg_start INTEGER,
  source_msg_end INTEGER,
  kind TEXT NOT NULL CHECK(kind IN (
    'fact','preference','decision','lesson','constraint','handoff'
  )),
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  body TEXT NOT NULL,
  raw_quote TEXT NOT NULL DEFAULT '',
  valid_from_ms INTEGER NOT NULL,
  invalid_at_ms INTEGER,
  supersedes_id TEXT REFERENCES memories(id) ON DELETE SET NULL,
  superseded_by_id TEXT REFERENCES memories(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK(status IN (
    'active','superseded','conflicted','archived'
  )),
  origin TEXT NOT NULL CHECK(origin IN (
    'user_explicit','distilled','consolidated','manual_ui'
  )),
  confidence REAL NOT NULL DEFAULT 1.0 CHECK(confidence >= 0.0 AND confidence <= 1.0),
  proof_count INTEGER NOT NULL DEFAULT 1,
  pinned INTEGER NOT NULL DEFAULT 0,
  manual_module INTEGER NOT NULL DEFAULT 0,
  access_count INTEGER NOT NULL DEFAULT 0,
  last_accessed_ms INTEGER,
  dedup_hash TEXT NOT NULL DEFAULT '',
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL
)''',
  '''
CREATE INDEX IF NOT EXISTS memories_scope_active_idx
  ON memories(project_id, status, invalid_at_ms, pinned DESC, updated_ms DESC)''',
  '''
CREATE INDEX IF NOT EXISTS memories_conversation_idx
  ON memories(conversation_id, created_ms DESC)''',
  '''
CREATE INDEX IF NOT EXISTS memories_module_idx
  ON memories(project_id, module_path, status)''',
  '''
CREATE INDEX IF NOT EXISTS memories_dedup_idx
  ON memories(project_id, dedup_hash, invalid_at_ms)''',
  '''
CREATE TABLE IF NOT EXISTS memory_entities (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL DEFAULT '',
  canonical_key TEXT NOT NULL,
  name TEXT NOT NULL,
  aliases_json TEXT NOT NULL DEFAULT '[]' CHECK(json_valid(aliases_json)),
  entity_type TEXT NOT NULL DEFAULT 'concept',
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  UNIQUE(project_id, canonical_key)
)''',
  '''
CREATE TABLE IF NOT EXISTS memory_entity_links (
  memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE,
  entity_id TEXT NOT NULL REFERENCES memory_entities(id) ON DELETE CASCADE,
  PRIMARY KEY(memory_id, entity_id)
)''',
  '''
CREATE INDEX IF NOT EXISTS memory_entity_links_entity_idx
  ON memory_entity_links(entity_id, memory_id)''',
  '''
CREATE TABLE IF NOT EXISTS memory_object_refs (
  memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE,
  ref_id TEXT NOT NULL,
  ref_kind TEXT NOT NULL CHECK(ref_kind IN ('code','symbol','doc')),
  ref_state TEXT NOT NULL DEFAULT 'valid' CHECK(ref_state IN ('valid','stale','missing')),
  content_hash TEXT NOT NULL DEFAULT '',
  checked_ms INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(memory_id, ref_id)
)''',
  '''
CREATE INDEX IF NOT EXISTS memory_object_refs_lookup_idx
  ON memory_object_refs(ref_id, ref_state, memory_id)''',
  '''
CREATE TABLE IF NOT EXISTS memory_edges (
  from_id TEXT NOT NULL,
  to_id TEXT NOT NULL,
  relation TEXT NOT NULL CHECK(relation IN (
    'supersedes','contradicts','supports','derived_from',
    'mentions','co_occurs','about_object','relates_to'
  )),
  project_id TEXT NOT NULL DEFAULT '',
  weight REAL NOT NULL DEFAULT 1.0,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(from_id, to_id, relation)
)''',
  '''
CREATE INDEX IF NOT EXISTS memory_edges_to_idx
  ON memory_edges(to_id, relation)''',
  '''
CREATE INDEX IF NOT EXISTS memory_edges_project_idx
  ON memory_edges(project_id, relation)''',
  '''
CREATE TABLE IF NOT EXISTS memory_pages (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL,
  slug TEXT NOT NULL,
  title TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  body_md TEXT NOT NULL DEFAULT '',
  source_memory_ids TEXT NOT NULL DEFAULT '[]' CHECK(json_valid(source_memory_ids)),
  user_edited INTEGER NOT NULL DEFAULT 0,
  version INTEGER NOT NULL DEFAULT 1,
  updated_ms INTEGER NOT NULL,
  UNIQUE(project_id, slug)
)''',
  '''
CREATE TABLE IF NOT EXISTS memory_proposals (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL CHECK(kind IN (
    'merge','delete','archive','resolve_conflict','promote_constraint','update_page','stale_ref'
  )),
  target_ids_json TEXT NOT NULL CHECK(json_valid(target_ids_json)),
  proposed_payload TEXT NOT NULL CHECK(json_valid(proposed_payload)),
  evidence TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','accepted','dismissed')),
  created_ms INTEGER NOT NULL,
  resolved_ms INTEGER
)''',
  '''
CREATE INDEX IF NOT EXISTS memory_proposals_pending_idx
  ON memory_proposals(project_id, status, created_ms DESC)''',
  '''
CREATE TABLE IF NOT EXISTS memory_vectors (
  memory_id TEXT PRIMARY KEY REFERENCES memories(id) ON DELETE CASCADE,
  model_id TEXT NOT NULL,
  dims INTEGER NOT NULL,
  vector BLOB NOT NULL,
  content_hash TEXT NOT NULL,
  updated_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS memory_distill_state (
  conversation_id TEXT PRIMARY KEY,
  last_distilled_position INTEGER NOT NULL DEFAULT -1,
  last_distilled_ms INTEGER NOT NULL DEFAULT 0,
  last_reason TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'idle' CHECK(status IN ('idle','running','failed')),
  last_error TEXT NOT NULL DEFAULT ''
)''',
  '''
CREATE VIEW IF NOT EXISTS memory_fts_src AS
SELECT
  m.rowid AS id,
  m.title AS title,
  m.summary AS summary,
  m.body AS body,
  m.module_path AS module_path,
  COALESCE((
    SELECT group_concat(e.name, ' ')
    FROM memory_entity_links l
    JOIN memory_entities e ON e.id = l.entity_id
    WHERE l.memory_id = m.id
  ), '') AS entities_text,
  COALESCE((
    SELECT group_concat(r.ref_id, ' ')
    FROM memory_object_refs r
    WHERE r.memory_id = m.id
  ), '') AS refs_text
FROM memories m
WHERE m.status != 'archived' ''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts USING fts5(
  title,
  summary,
  body,
  module_path,
  entities_text,
  refs_text,
  tokenize='unicode61 remove_diacritics 2'
)''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS memory_fts_trigram USING fts5(
  title,
  summary,
  body,
  module_path,
  entities_text,
  refs_text,
  tokenize='trigram'
)''',
  // ── 项目（1 表）──────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS project_rows (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  root_path TEXT NOT NULL DEFAULT '',
  created_ms INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0
)''',
  // ── 团队协作（5 表）──────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS team_rows (
  id TEXT PRIMARY KEY,
  space_id TEXT NOT NULL,
  project_id TEXT NOT NULL,
  lead_conversation_id TEXT NOT NULL,
  name TEXT NOT NULL,
  status TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_members (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  name TEXT NOT NULL,
  role TEXT NOT NULL,
  duties TEXT NOT NULL DEFAULT '',
  write_scopes TEXT NOT NULL DEFAULT '[]',
  conversation_id TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('idle', 'busy', 'disabled')),
  last_active_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL,
  error TEXT
)''',
  '''
CREATE TABLE IF NOT EXISTS team_tasks (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  owner_member_id TEXT NOT NULL DEFAULT '',
  created_by TEXT NOT NULL,
  depends_on TEXT NOT NULL DEFAULT '[]',
  write_scopes TEXT NOT NULL DEFAULT '[]',
  status TEXT NOT NULL CHECK(status IN ('pending', 'claimed', 'in_progress', 'blocked', 'submitted', 'completed')),
  notification TEXT NOT NULL DEFAULT 'none' CHECK(notification IN ('none', 'waiting', 'queued')),
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_goals (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL,
  revision INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_messages (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  from_member_id TEXT NOT NULL,
  to_member_id TEXT NOT NULL,
  body TEXT NOT NULL,
  attachment_ids TEXT NOT NULL DEFAULT '[]',
  kind TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  read_ack_ms INTEGER NOT NULL DEFAULT 0,
  task_id TEXT,
  withdrawn INTEGER NOT NULL DEFAULT 0
)''',
  '''
CREATE INDEX IF NOT EXISTS team_messages_inbox
  ON team_messages(team_id, to_member_id, read_ack_ms, created_ms)''',
  '''
CREATE INDEX IF NOT EXISTS team_messages_pending_task
  ON team_messages(team_id, task_id) WHERE read_ack_ms=0 AND withdrawn=0''',
];
