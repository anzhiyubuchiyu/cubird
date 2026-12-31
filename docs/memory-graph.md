# AI 记忆图谱

记忆图谱把项目代码认知与长期记忆放在同一张图中。内置 Codebase Memory 索引提供目录、文件、符号和调用关系；记忆系统以本地 SQLite 为唯一真相源，通过双轨 FTS5（`unicode61` + 中文 `trigram`）、图谱扩展与访问加权衰减提供混合检索，并预留向量检索接口（`MemoryVectorProvider` / `MemoryVectorStore`）用于 RRF 融合。

## 项目认知

应用按项目登记的根目录在本机建立索引。同一目录的会话与画布共享连接。项目认知从目录开始，选中文件可查看定义，选中符号可查看调用者与被调用者。索引覆盖不完整时，需要结合源码核实。

本机 Codebase Memory 保存的索引项目在设置的「应用数据」页列出，可刷新并删除。删除会移除引擎里的索引记录，关闭同目录已打开的会话连接，并清理项目根目录下的 `.codebase-memory` 目录；项目文件不变。

## 记忆记录与存储

空间 AI 库（`spaceSchemaVersion = 10`）包含以下记忆表组：

| 表名 | 作用 |
| --- | --- |
| `memories` | 原子记忆主表，存储 L0（`title`）/ L1（`summary`）/ L2（`body`、`raw_quote`）、双时态字段（`valid_from_ms`、`invalid_at_ms`、`supersedes_id`、`superseded_by_id`、`status`）、来源与权重（`origin`、`confidence`、`proof_count`、`pinned`、`access_count`、`last_accessed_ms`、`dedup_hash`） |
| `memory_entities` / `memory_entity_links` | 归一化实体与记忆的关联 |
| `memory_object_refs` | 记忆对 `code:<相对路径>`、`symbol:<限定名>`、`doc:<id>` 的显式引用及核验状态（`valid` / `stale` / `missing`） |
| `memory_edges` | 显式有向关系（`supersedes`、`contradicts`、`supports`、`derived_from`、`mentions`、`co_occurs`、`about_object`、`relates_to`） |
| `memory_pages` | 项目活文档（`overview`、`conventions`、`decisions`、`preferences`），人工编辑后置 `user_edited = 1` 保护不被自动覆盖 |
| `memory_proposals` | 审校收件箱提案（`merge`、`delete`、`archive`、`resolve_conflict`、`promote_constraint`、`update_page`、`stale_ref`） |
| `memory_vectors` | 预留向量存储槽位（默认使用 `NoopMemoryVectorProvider` / `NoopMemoryVectorStore`） |
| `memory_distill_state` | 会话自动蒸馏水位与运行状态 |
| `memory_fts` / `memory_fts_trigram` | 直存内容双轨 FTS5 索引表，随时可通过 `rebuildMemoryIndexes` 全量重建 |

记忆支持 6 种记录类型：`fact`（事实）、`preference`（偏好）、`decision`（决定）、`lesson`（踩坑经验）、`constraint`（硬约束）与 `handoff`（任务交接）。

### 安全、去重与双时态演化

- **Memory Defense**：所有写入通道入库前剥离 `<private>...</private>` 区块并拦截私钥。显式写入对 API Key / Token / 连接串脱敏为 `[REDACTED:<type>]`；自动蒸馏命中敏感凭据时整条丢弃。
- **去重与矛盾检测**：同 `dedup_hash` 精确去重递增 `proof_count`。同实体或引用锚点且内容相似的决策/约束/偏好自动标记 `conflicted`、建 `contradicts` 边并写入 `memory_proposals(kind='resolve_conflict')`。
- **取代链与时间回查**：变更既有决策时使用 `supersede` 将旧记录标为 `invalid_at_ms`、`status='superseded'` 并建 `supersedes` 边，默认检索只返回活跃/冲突记忆，传入 `asOfMs` 可回查历史时点状态。
- **会话绑定与级联删除**：主对话与团队 lead 绑定各自会话 id，团队成员绑定团队会话 id，子代理绑定 `<父会话 id>--sub--<子代理 id>`。删除会话时启用 `PRAGMA secure_delete = ON`，物理删除主会话、子代理子会话及挂在该会话上的团队成员会话的 `memories`、FTS 索引、`memory_distill_state`、`turn_previews(module='memory')` 与悬空 `memory_edges`。

## 记忆模块

模块行存 `learning_objects(kind='collection')`，严格按 `projectId` 隔离。模块树由 `memory_modules(action: 'initialize')` 一次性提交并按项目覆盖，记忆记录本身不被改写；未初始化模块树时，图谱按 `code:` 顶级目录或记忆类型自动聚簇。

空模块在指定项目下可直接检索，模块管理弹窗按当前项目隔离加载、创建与计数。

## 自动蒸馏与整理

- **自动蒸馏**：默认开启（`autoDistillEnabled = true`），借用宿主当前模型（或设置页指定的 `distillProfileId` 轻量档案），在 `compactConversation` 压缩前或空闲时段异步抽取新增消息中的长期记忆，产物标记 `origin = 'distilled'`、置信度封顶 `0.85`，通过 `memory_distill_state` 避免重复抽取。
- **Sleep-time 整理**：核验 `code:` 文件引用是否存在或哈希变化（标 `stale` / `missing` 并提 `stale_ref` 提案），重建未手工锁定的标准项目活文档（已锁定仅提 `update_page` 提案），为超过 180 天未访问的非置顶记忆生成 `archive` 提案。
- **Markdown 单向导出**：按项目导出 `MEMORY.md`、`pages/*.md` 与带 YAML frontmatter 的 `memories/<kind>/*.md` 到工作目录 `.cubird/memory/`。

## 混合检索与三层渐进注入

- **四路 RRF 融合**：`fts`（权重 `1.0`）、`trigram` 与短中文回退（`0.85`）、`graph` 1 跳扩展（`0.6`）、预留 `vector`（`1.1`）。
- **重排权重**：结合访问加权半衰期衰减（`pinned` 与 `constraint` 免衰减）、来源系数（`user_explicit` 高于 `distilled`）及引用过期系数（`stale` × `0.7`）。
- **三层注入**：
  1. 会话启动稳态前缀：`pinned` 常驻约束 + 项目 `memory_pages` 摘要 + 全局偏好。
  2. 回合 L0 紧凑索引：仅注入 Top-8 短行（含类型、日期、状态标记与引用路径），模型按需调用 `memory_get` 展开详情。
  3. 工具轮文件感知：从工具调用参数提取 `code:` 路径，通过 `findByFileRef` 精确反查该文件及其直接父目录的约束/决定/经验。

## 工具边界

| 工具 | 性质 | 职责 |
| --- | --- | --- |
| `memory_search` | 读取 | 混合检索，返回 L0 紧凑索引（支持 `kinds`/`scope`/`module`/`fileRef`/`asOfMs`/`includeSuperseded`） |
| `memory_get` | 读取 | 按 `ids` 批量读取 L2 正文、原话摘录与引用核验状态，并递增访问强化 |
| `memory_timeline` | 读取 | 查看指定记忆或时间窗口的演进序列与 `supersedes` 链 |
| `memory_trace` | 读取 | 回溯来源会话与原始消息片段 |
| `memory_save` | 写入 | 幂等保存（`turnId + callId`），执行脱敏、去重、冲突检测与 `supersede` |
| `memory_revise` | 写入 | `correct` / `supersede` / `pin` / `unpin` / `propose_forget` |
| `memory_pages` | 读/写 | `list` / `read` / `refresh` 项目活文档（`refresh` 需记忆库写权限） |
| `memory_modules` | 读/写 | `list` / `initialize` 项目模块树（`initialize` 需记忆库写权限） |

记忆上下文只提供历史证据。需要当前代码结构时，使用 `codebase_*` 查询工具和源码核实。

## 界面

记忆图谱页提供项目下拉、记忆/项目认知双来源轴与 2D / 3D / 思维导图三种记忆视图，右侧详情栏展示 L0/L1/L2 内容、来源与置信度、失效日期、引用告警与来源会话跳转。更多菜单提供「显示已失效历史」「项目活文档」「审校收件箱（含待处理数量）」「整理记忆」「重建检索索引」「导出 Markdown」「管理记忆模块」与模块初始化/重建会话入口。
