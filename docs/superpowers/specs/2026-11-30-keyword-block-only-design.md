# ChatWarden 关键词只保留拦截类 设计文档

- 日期：2026-11-30
- 目标客户端：魔兽世界：无限（Forever），Interface 16001
- 状态：已实施（2026-11-30）。第 6 节待办清单的 1–5 项已完成，第 6 项「游戏内验证」尚未执行
- 关联：[关键词动作模型设计](2026-11-30-keyword-action-model-design.md)（本文取代它的关键词动作部分）、[ChatWarden 设计文档](2026-11-29-chat-warden-design.md)

## 1. 意图

[关键词动作模型设计](2026-11-30-keyword-action-model-design.md) 引入的「每词一个动作（拦截 / 加分）」模型在实际使用中把设置面板变复杂了：每个词行多一个「设为加分 / 设为拦截」按钮，默认词表里混着两类性质不同的词，用户要理解「这个词是拦我还是给我加分」。

用户决定走另一条路：**关键词列表只保留拦截类关键词，命中即拦截**。关键词回到「加词 = 屏蔽」这一条直觉，评分完全交给行为信号（重复内容、刷屏速率、垃圾联系方式、链接、无意义字符、变体内容）。

同时，用户要求自动评分列表去掉行内的 `+1` / `-1` 手动加减分，只保留「黑名单」与「删除」——评分由插件按行为算出，不该由用户手改。

## 2. 目标 / 非目标 / 反目标

### 2.1 目标

1. 关键词列表里的每一个词都是硬拦截词：命中即拦，拦截原因显示 `关键词:xxx`。
2. 词条 schema 收敛为 `{ type, builtin }`：不再有 `action`，不再有 `weight`。
3. 设置面板：词行右侧固定显示「匹配模式 · 拦截（内置）」，行内只留「删除」按钮；「关键词命中计入评分」开关删除。
4. 存量存档自动迁移：7 个计分类内置词（招募、收徒、拉人、出售、带本、带刷、私聊我）从词表移除；用户自己改成「加分」的词转为拦截词。
5. 评分侧不再有「关键词命中」这个信号来源。
6. 自动评分列表行内去掉 `+1` / `-1`，只留「黑名单」与「删除」；评分值只能由插件算出。

### 2.2 非目标

- 不改评分引擎的其余信号、阈值、衰减、刷屏判定。
- 不改黑名单 / 白名单 / 频道开关 / 豁免好友的语义。
- 不改短窗口重复拦截（15 秒）与变体相似度。
- 不给「关键词命中」找新的加分替代品。
- 不提供手动改分值的新入口（`+1` / `-1` 是删除，不是搬家）。

### 2.3 反目标（做完这些等于失败）

- 悄悄改变用户自建词的拦截语义而不在发布说明里写明。
- 迁移把用户手动删掉的内置词又加回来。
- 迁移把用户手动改成「拦截」的旧计分词也删掉（那是他显式留下的意图）。
- 迁移只按 `version` 判断——旧存档可能已经写着 `version = 2` 却仍是旧形态（上一轮的崩溃就是这么来的）。

## 3. 约束

- Lua 5.1 + WoW 沙箱；`Core/` 不出现游戏 API。
- 界面文本只写在 `API/Locale.lua`。
- 迁移必须幂等，且与 `db.version` 无关（每次 `EnsureDefaults` 都跑）。
- 纯逻辑可离线断言：`D:\Dev\lua-5.1.5_Win64_bin\lua5.1.exe tests/run.lua`（工作目录必须是项目根）。

## 4. 实现方案

### 4.1 选型

| 方案 | 做法 | 取舍 |
| --- | --- | --- |
| **A 只留拦截词（选用）** | 删掉计分类内置词；所有词命中即拦；删除计分开关 | 语义最简单，用户一眼看懂；代价是那 7 个词完全不再参与评分 |
| B 全部改成硬拦截 | 14 个内置词都变成拦截词 | 误伤面大：「出售」「招募」「带本」是交易/组队频道的日常词 |
| C 搬到评分引擎当内置软信号 | 列表里看不到它们，但引擎仍按它们加分 | 保留软信号价值，但要给评分引擎加一条独立于关键词表的匹配路径，与「关键词命中即拦截」的简化目标相悖 |

用户选 A：评分只由行为信号决定，被拦得更慢但不会误伤日常词。

### 4.2 数据模型（改后）

```lua
db.keywords = {
    ["代练"] = { type = "包含", builtin = true },
    ["我的词"] = { type = "包含", builtin = false },
}
```

`action` 与 `weight` 两个字段从 schema 里消失。`Core/Storage.lua` 的 `Storage.BUILTIN_KEYWORDS` 只保留 7 个硬拦截内置词：

代练、代打、工作室、外挂、脚本、代售、秒团。

### 4.3 迁移规则

**版本号门控的迁移一律不用。** `Storage.CURRENT_VERSION` 升到 3，`Storage.Migrate`（v1→v2 的「按内置词补 action」）删除：上一轮线上崩溃的根因就是「存档写着 `version = 2` 却仍是旧形态」，版本号门控天生漏这种存档。改为两个幂等的归一化函数，每次 `EnsureDefaults` 都跑：

1. `Storage.NormalizeKeywords(db)`（已存在）：旧版数组形态的词条（数字键）折成按词名索引，动作一律拦截。
2. `Storage.NormalizeKeywordActions(db)`（新增）：把动作模型折叠成拦截模型——
   - 旧版 7 个计分内置词（招募、收徒、拉人、出售、带本、带刷、私聊我）从 `db.keywords` 删除，并写入 `db.removedBuiltin[name] = true`，防止以后重新注入；
   - **但**用户显式改成过「拦截」（`entry.action == "block"`）的这些词保留为拦截词——那是用户留下的意图，不该被迁移悄悄删掉；
   - 用户自建且 `action == "score"` 的词转成拦截词（清掉 `weight`）：新模型下它没有别的落点；
   - 所有词条上残留的 `action` / `weight` 字段删除，`type` 缺省补「包含」，`builtin` 缺省补 `false`，词条收敛为 `{ type, builtin }`。

`EnsureDefaults` 里的顺序：补默认设置 → `NormalizeKeywords` → `NormalizeKeywordActions` → 注入内置词（跳过 `removedBuiltin`）→ 写 `db.version`。`db.settings.keywordCountsAsScore` 这个旧字段直接置 nil（存档里不留孤儿字段）。

### 4.4 评分侧连带改动

- `API/ChatHook.lua`：`EvaluateKeywords` 只返回首个命中的词名（不再返回分值）；`BuildDecision` 删掉 `keywordCountsAsScore` 分支，不再往评分里塞那 1 分。
- `Core/ScoreEngine.lua`：删掉 `keyword` 信号种类与 `message.keywordPoints` 读取。评分只剩重复内容、刷屏速率、垃圾联系方式、链接、无意义字符、变体内容六种来源。
- `API/Locale.lua`：删 `TOGGLE_KEYWORD_COUNTS`、`TOGGLE_KEYWORD_COUNTS_TOOLTIP`、`BUTTON_SET_BLOCK`、`BUTTON_SET_SCORE`、`ACTION_SCORE_FMT`、`BUTTON_SCORE_UP`、`BUTTON_SCORE_DOWN`；`SIGNAL_NAMES` 删 `keyword` 项；`ACTION_BLOCK` 保留（列表右侧仍显示「拦截」）。

### 4.5 界面改动

- `API/SettingsPanel.lua`：
  - 删「关键词命中计入评分」开关的注册；
  - 词行右侧固定「匹配模式 · 拦截（内置）」，行内只留「删除」按钮；
  - **自动评分列表行内去掉 `+1` / `-1`**，只留「黑名单」与「删除」；`adjustScore` 与行对象上的 `up` / `down` 按钮一并删除（`ROW_BUTTONS` 只剩 `remove` 与 `blacklist`）；
  - 「清空评分记录」按钮保留（顶部），它是清空而非改分。
- 新增关键词时的默认词条为 `{ type = "包含", builtin = false }`（不变）。

### 4.6 用户可见的行为变化

| 场景 | 改前 | 改后 |
| --- | --- | --- |
| 命中「代练」等 7 个硬拦截词 | 拦截 | 拦截（不变） |
| 命中「招募」「出售」等 7 个计分词 | 加 2 分，要到阈值才拦 | 不再命中，也不再计分 |
| 用户自建的词 | 拦截 | 拦截（不变） |
| 用户把某个自建词改成过「加分」 | 只加分 | 改为拦截（迁移时转换） |
| 被关键词拦下的消息 | 发送者额外 +1 分 | 不再加分（其余行为信号照常累积） |
| 评分列表里的「关键词命中」原因 | 会出现 | 不再出现 |
| 评分列表行内的 `+1` / `-1` | 可手动加减分 | 按钮消失，分值只由插件算出 |

## 5. 影响面（文件级）

- `Core/Storage.lua`：内置词表、默认设置（删 `keywordCountsAsScore`）、删 `Storage.Migrate`、新增 `NormalizeKeywordActions`、`EnsureDefaults` 调整顺序与调用。
- `Core/ScoreEngine.lua`：删 `keyword` 信号与 `keywordPoints`。
- `API/ChatHook.lua`：`EvaluateKeywords` / `BuildDecision` 简化。
- `API/SettingsPanel.lua`：删开关、词行简化、评分行删 ±1、删 `adjustScore`。
- `API/Locale.lua`：删 7 条文本、删 1 个信号名。
- `ChatWarden.lua`：自检配置去掉 `keywordCountsAsScore`。
- `tests/test_storage.lua`、`tests/test_chathook.lua`、`tests/test_scoreengine.lua`：随语义更新并补迁移用例。
- `docs/settings.md`、`docs/scoring.md`、`docs/architecture.md`、`docs/verification-checklist.md`、`README.md`：同步新模型。

## 6. 待办清单

1. `Core/Storage.lua` 改数据模型与迁移。
2. `Core/ScoreEngine.lua`、`API/ChatHook.lua` 去掉关键词加分通道。
3. `API/SettingsPanel.lua`、`API/Locale.lua` 改界面与文案（关键词行 + 评分行 ±1）。
4. 更新测试并补迁移用例；`tests/run.lua` 全绿。
5. 同步文档。
6. 游戏内验证：玩家点 UI 重载，`/cw status`、`/cw test`、设置面板关键词列表与自动评分列表、无 Lua 报错。
