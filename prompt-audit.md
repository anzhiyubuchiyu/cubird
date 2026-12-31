# Cubird Agent 提示词位置索引

本文件仅记录 Cubird 宿主与 Pi Worker 组装提示词、工具描述和运行时消息模板的源码位置，不含提示词正文；具体内容与条件以对应源码为准。

## 1. 组装与注入入口

| 职责 | 源码位置 |
| --- | --- |
| 主对话、子代理、团队共用提示词入口 | [assistant_service.dart:41](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L41) |
| 系统提示词装配与注入顺序 | [assistant_prompt.dart:9](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L9-L90) |
| 运行中撤权后重算宿主提示词（`AssistantLivePrompt.restrict`） | [assistant_prompt.dart:170](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L170-L190) |
| 段落去空与去重（`joinPromptSections`） | [assistant_prompt.dart:207](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L207-L219) |
| 宿主绑定与动态上下文注入（`_bindPrompt`） | [assistant_service.dart:3716](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3716-L3775) |
| 写入 Pi `customPrompt` | [runtime.mjs:610](packages/notemark_pi_worker/src/runtime.mjs#L610) |
| 撤权后投影替换（`restrictedContext`） | [pi_session.mjs:221](packages/notemark_pi_worker/src/pi_session.mjs#L221-L262) |

## 2. 系统提示词段落

| 段落 | 源码位置 |
| --- | --- |
| 全局指令读取（`loadInstructions`） | [assistant_service.dart:2383](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L2383-L2387) |
| 全局指令默认兜底（`defaultSystemPrompt`） | [assistant_service.dart:1882](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1882-L1884) |
| 全局指令与项目规则拼接（`loadSystemPrompt`） | [assistant_service.dart:2411](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L2411-L2419) |
| 项目规则加载与包装（`loadProjectRules`） | [project_rules.dart:36](apps/notemark_desktop/lib/features/assistant/project_rules.dart#L36-L249) |
| 数据与工具总则（`dataAndToolBoundaryInstruction`） | [assistant_prompt.dart:92](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L92-L95) |
| 技能选择与读取规则（`skillUsageInstruction` 及按名/`read` 分支） | [assistant_prompt.dart:97](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L97-L101)、[assistant_prompt.dart:54](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L54-L60) |
| MCP 选择策略、调用方式与显示名映射（`mcpUsageInstruction`） | [assistant_prompt.dart:104](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L104-L123)、[assistant_prompt.dart:61](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L61-L62) |
| 可读/可写应用数据域 | [assistant_prompt.dart:28](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L28-L38)、[assistant_prompt.dart:63](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L63-L65) |
| 正文写入约束（`_bodyEditors`、`writeSafetyInstruction`） | [assistant_prompt.dart:126](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L126-L138)、[assistant_prompt.dart:66](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L66) |
| 根代理与子代理身份、通信及增量汇报（`agentIdentityInstruction`） | [assistant_tools.dart:117](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L117-L151) |
| 子代理默认任务规则（`AssistantSubAgentSpec.defaultSystemPrompt`） | [sub_agent.dart:46](packages/notemark_ai/lib/src/sub_agent.dart#L46-L50) |
| 子代理角色组装（`runSubAgent`） | [assistant_service.dart:4025](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4025-L4044) |
| 团队负责人规则（`teamLeadInstruction`） | [assistant_tools.dart:104](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L104-L107) |
| 团队成员规则（`teamMemberInstruction`） | [assistant_tools.dart:110](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L110-L113) |
| 团队角色组装 | [assistant_service.dart:7962](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7962-L7983) |
| 多步骤长任务（`autonomousWorkInstruction`） | [command_tool_status.dart:77](packages/notemark_ai/lib/src/command_tool_status.dart#L77-L78)、[assistant_prompt.dart:67](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L67) |
| 工作清单（`planToolInstruction`） | [assistant_tools.dart:99](apps/notemark_desktop/lib/features/assistant/assistant_tools.dart#L99-L101)、[assistant_prompt.dart:68](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L68) |
| 子代理派发（`subAgentDelegationInstructionFor`） | [sub_agent.dart:53](packages/notemark_ai/lib/src/sub_agent.dart#L53-L56)、[assistant_prompt.dart:77](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L77-L82) |
| 等待策略（`waitPolicyInstruction` 及无等待入口分支） | [command_tool_status.dart:64](packages/notemark_ai/lib/src/command_tool_status.dart#L64-L66)、[assistant_prompt.dart:83](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L83-L86) |
| 内置文件工具约定（`builtinFileInstructions`） | [assistant_prompt.dart:193](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L193-L204)、[command_tool_status.dart:57](packages/notemark_ai/lib/src/command_tool_status.dart#L57-L61) |
| `FileState` / `FileConflict` 来源标记生成 | [concurrency.mjs:75](packages/notemark_pi_worker/src/concurrency.mjs#L75-L84) |
| 命令执行约定（`commandToolInstruction`） | [command_tool_status.dart:52](packages/notemark_ai/lib/src/command_tool_status.dart#L52-L54)、[assistant_prompt.dart:70](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L70) |
| 后台任务与持久终端（`backgroundExecutionInstruction` 及单能力分支） | [command_tool_status.dart:69](packages/notemark_ai/lib/src/command_tool_status.dart#L69-L74)、[assistant_prompt.dart:71](apps/notemark_desktop/lib/features/assistant/assistant_prompt.dart#L71-L76) |
| 运行时记忆保存规则（`_runtimeMemoryInstruction`） | [assistant_service.dart:1851](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1851-L1853)、[assistant_service.dart:3758](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3758) |
| 记忆模块清单（`_memoryModuleInstruction`） | [assistant_service.dart:1856](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1856-L1864)、[assistant_service.dart:6790](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6790) |
| 自动蒸馏系统提示词（`MemoryDistiller._systemPrompt`） | [memory_distiller.dart:50](apps/notemark_desktop/lib/features/assistant/memory_distiller.dart#L50-L72) |
| 记忆模块初始化会话预填提示词（`MemoryModuleInit.prompt`） | [memory_module_init.dart:45](apps/notemark_desktop/lib/features/assistant/memory_module_init.dart#L45-L108) |
| 不可用 MCP 与项目认知提示（`_openMcpSession`） | [assistant_service.dart:8608](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L8608-L8619)、[assistant_service.dart:3761](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3761-L3763) |
| 项目认知工具指引（`CodebaseProject.guidance`） | [codebase_runtime.dart:291](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L291-L301)、[assistant_service.dart:3764](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3764-L3770) |
| 运行时环境事实（`_runtimeContextInstruction`） | [assistant_service.dart:3782](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L3782-L3794) |
| Pi `windows_shell` 段落 | [runtime.mjs:622](packages/notemark_pi_worker/src/runtime.mjs#L622-L626) |
| Pi `codemode_limits` 段落 | [runtime.mjs:628](packages/notemark_pi_worker/src/runtime.mjs#L628) |
| Pi `direct_mcp` 段落（`directMcpSection`） | [capability_discovery.mjs:101](packages/notemark_pi_worker/src/capability_discovery.mjs#L101-L111)、[runtime.mjs:630](packages/notemark_pi_worker/src/runtime.mjs#L630-L631) |
| Pi `notemark_tools` 按需工具组段落（`configureHostGroups`） | [capability_discovery.mjs:88](packages/notemark_pi_worker/src/capability_discovery.mjs#L88-L98) |

## 3. 工具提示词

桌面工具目录、按需注册与名称规范化入口：

- `desktopToolSpecs` 目录起点：[assistant_tool_catalog.dart:319](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L319)
- `AssistantToolSpec` 过滤与可见性（`unavailableReason` / `visibleTool`）：[assistant_tool_catalog.dart:37](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L37-L138)
- `load_tool_group` 定义（`groupToolDefinition`）：[tools.mjs:26](packages/notemark_pi_worker/src/tools.mjs#L26-L50)
- 延迟注册封装（`hostToolDefinition`）：[tools.mjs:53](packages/notemark_pi_worker/src/tools.mjs#L53-L69)
- 工具名规范化（`baseWireToolName` / `wireToolName`）：[runtime.mjs:234](packages/notemark_pi_worker/src/runtime.mjs#L234-L238)、[runtime.mjs:350](packages/notemark_pi_worker/src/runtime.mjs#L350-L369)

### 3.1 宿主工具描述位置

| 分类 / 工具 | 源码位置 |
| --- | --- |
| 笔记与知识库（`_contentTools`：`read_notes`、`read_note`、`create_note`、`write_note`、`edit_note`、`note_block`、`manage_note` 及 `*_library*`） | [assistant_tool_catalog.dart:204](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L204-L317) |
| `write_notes` | [assistant_tool_catalog.dart:321](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L321-L335) |
| `list_tags` / `tag_update` | [assistant_tool_catalog.dart:337](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L337-L348) |
| `search_links` / `link_update` | [assistant_tool_catalog.dart:349](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L349-L365) |
| `read_todos` / `todo_update` | [assistant_tool_catalog.dart:366](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L366-L406) |
| 记忆工具（`_memoryTools`：`memory_search`、`memory_get`、`memory_timeline`、`memory_trace`、`memory_save`、`memory_revise`、`memory_pages`、`memory_modules`） | [assistant_tool_catalog.dart:412](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L412-L542) |
| `terminal_open` / `terminal_read` / `remote_file` 构造器 | [assistant_tool_catalog.dart:559](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L559-L619) |
| `current_time` | [assistant_tool_catalog.dart:620](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L620) |
| `web_fetch` | [assistant_tool_catalog.dart:622](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L622-L627) |
| `skill` | [assistant_tool_catalog.dart:628](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L628-L634) |
| `list_attachments` | [assistant_tool_catalog.dart:635](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L635-L645) |
| `manage_file` | [assistant_tool_catalog.dart:646](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L646-L655) |
| `list_conversations` | [assistant_tool_catalog.dart:656](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L656-L671) |
| `search_conversation_history` | [assistant_tool_catalog.dart:672](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L672-L702) |
| `read_conversation_history` | [assistant_tool_catalog.dart:703](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L703-L731) |
| `manage_conversation` | [assistant_tool_catalog.dart:732](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L732-L742) |
| `write_instructions` | [assistant_tool_catalog.dart:743](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L743-L749) |
| `read_theme` / `write_theme` | [assistant_tool_catalog.dart:750](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L750-L769) |
| `show_result_card` | [assistant_tool_catalog.dart:770](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L770-L778) |
| `terminal_send` / `terminal_close` | [assistant_tool_catalog.dart:779](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L779-L798) |
| `job_start` / `job_output` / `job_kill` | [assistant_tool_catalog.dart:799](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L799-L856) |
| `ask_user_question` | [assistant_tool_catalog.dart:857](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L857-L878) |
| `create_goal` / `get_goal` / `update_goal` | [assistant_tool_catalog.dart:879](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L879-L904) |
| `worklist_read` / `worklist_write` | [assistant_tool_catalog.dart:905](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L905-L921) |
| 团队工具（`team.snapshot`、`team.create_team`、`team.manage_member`、`team.create_task`、`team.update_task`、`team.update_goal`、`team.mode`） | [assistant_tool_catalog.dart:922](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L922-L1004) |
| 代理工具（`list_agents`、`send_message`、`sub_agent`、`agent_result`、`interrupt_agent`、`wait_agent`） | [assistant_tool_catalog.dart:1005](apps/notemark_desktop/lib/features/assistant/tools/assistant_tool_catalog.dart#L1005-L1056) |

### 3.2 项目认知与外部 MCP

| 职责 | 源码位置 |
| --- | --- |
| `codebase_*` 查询表与工具挂接 | [codebase_runtime.dart:271](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L271-L283)、[codebase_runtime.dart:303](apps/notemark_desktop/lib/features/assistant/codebase_runtime.dart#L303-L343) |
| MCP 服务配置与暴露模式（`AssistantMcpServerConfig`） | [pi_runtime_options.dart:7](packages/notemark_ai/lib/src/pi_runtime_options.dart#L7-L85) |
| 应用显示名与 Pi 服务映射（`_piMcpServers`） | [assistant_service.dart:8773](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L8773-L8799) |
| Worker MCP / `codemode` / `tool_search` 扩展装配 | [extensions.mjs:39](packages/notemark_pi_worker/src/extensions.mjs#L39-L174) |

## 4. 技能目录与发现

| 职责 | 源码位置 |
| --- | --- |
| 内置技能注册（`builtInFiles`） | [assistant_service.dart:1115](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1115) |
| 技能根优先级与工作区查找（`_skillRoots`、`_workspaceSkillRoots`） | [assistant_service.dart:1803](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L1803-L1851) |
| 技能目录发现与去重（`AssistantSkillCatalog`） | [skill_catalog.dart:35](packages/notemark_ai/lib/src/skill_catalog.dart#L35-L218) |
| 隐式选择策略与 MCP 依赖解析（`skillPolicy`、`applySkillPolicies`） | [capability_discovery.mjs:9](packages/notemark_pi_worker/src/capability_discovery.mjs#L9-L50) |
| 技能目录渲染与预算（`configureSkillCatalog`） | [capability_discovery.mjs:71](packages/notemark_pi_worker/src/capability_discovery.mjs#L71-L85) |
| `$技能名` 识别与正文注入（`mentionedSkills`、`TurnSkillMentions`） | [capability_discovery.mjs:118](packages/notemark_pi_worker/src/capability_discovery.mjs#L118-L169)、[runtime.mjs:1182](packages/notemark_pi_worker/src/runtime.mjs#L1182) |
| 按名分页续读（`readByName`、`_contentOf`） | [skill_catalog.dart:175](packages/notemark_ai/lib/src/skill_catalog.dart#L175-L194)、[skill_catalog.dart:196](packages/notemark_ai/lib/src/skill_catalog.dart#L196-L218) |

## 5. 运行时消息模板

| 模板 | 源码位置 |
| --- | --- |
| 稳态记忆前缀、回合 L0 索引、子代理摘要与文件感知提示（`AssistantMemoryContext`） | [memory_context.dart:20](packages/notemark_ai/lib/src/memory_context.dart#L20-L142)、[assistant_service.dart:6756](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6756-L6793) |
| 项目活文档生成模板（`MemoryConsolidator._buildStandardPages`） | [memory_consolidator.dart:269](apps/notemark_desktop/lib/features/assistant/memory_consolidator.dart#L269-L316) |
| 工具轮文件感知反查与补充 L0 索引 | [assistant_service.dart:7070](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7070-L7121) |
| 队友消息（主轮次）/ 团队初始事件 | [assistant_service.dart:7056](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7056-L7065)、[assistant_service.dart:7880](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L7880-L7883) |
| 团队补充消息 | [assistant_service.dart:8060](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L8060-L8065) |
| 子代理附件提示 | [assistant_service.dart:4013](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4013-L4017) |
| 子代理结束通知（`_notifySubAgentSettled`） | [assistant_service.dart:4154](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4154-L4155) |
| 成员直达消息 | [assistant_service.dart:4294](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L4294-L4301) |
| 代理消息注入（`_beginAgentNoticeInjections`） | [assistant_service.dart:6403](apps/notemark_desktop/lib/features/assistant/assistant_service.dart#L6403-L6404) |
| 时间上下文与节流（`minInterval`、`readingFor`） | [assistant_time_context.dart:7](apps/notemark_desktop/lib/features/assistant/assistant_time_context.dart#L7-L36) |
| 能力变更通知（`capabilityNoticeText`、`notifyCapabilityChange`） | [runtime.mjs:114](packages/notemark_pi_worker/src/runtime.mjs#L114-L131)、[runtime.mjs:1027](packages/notemark_pi_worker/src/runtime.mjs#L1027-L1058) |
| 重建会话 MCP 通知基线（`pendingMcp`） | [pi_session.mjs:145](packages/notemark_pi_worker/src/pi_session.mjs#L145-L176) |
| 空回复自动重试提示（`EMPTY_RESPONSE_RETRY_PROMPT`） | [runtime.mjs:157](packages/notemark_pi_worker/src/runtime.mjs#L157-L159)、[runtime.mjs:1224](packages/notemark_pi_worker/src/runtime.mjs#L1224-L1227) |
| 文件冲突替换文本 | [runtime.mjs:388](packages/notemark_pi_worker/src/runtime.mjs#L388) |
| 取消 `codemode` 写入后的核对提示（`noteCancelledWrites`） | [pi_session.mjs:54](packages/notemark_pi_worker/src/pi_session.mjs#L54-L63) |

## 6. 不纳入本文

- 用户全局提示词正文。
- `AGENTS.md`、`CLAUDE.md`、`.local.md` 正文。
- `SKILL.md` 正文。
- 用户 MCP 服务自己的说明与工具 schema。
- Codebase Memory 的查询工具定义与说明。
- Pi 内置工具说明与官方扩展提示词（`codemode`、`tool_search` 等）。
