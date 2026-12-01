# ChatWarden 关键词动作模型 设计文档

- 日期：2026-11-30
- 目标客户端：魔兽世界：无限（Forever），Interface 16001
- 状态：已实施（2026-11-30），后被部分取代。关键词的「拦截 / 加分」双动作模型已被 [关键词只保留拦截类](2026-11-30-keyword-block-only-design.md) 取代；本文引入的白名单机制仍然保留
- 关联：[ChatWarden 设计文档](2026-11-29-chat-warden-design.md)、[评分算法](../../scoring.md)

## 1. 意图

关键词过滤是用户最直观的功能，但当前实现把它的语义定得过硬：命中即**消息级否决**，绕开评分阈值与衰减，唯一撤销手段是删词（`API/ChatHook.lua` 的 `buildDecision` 中关键词命中直接返回拦截，`docs/scoring.md` 第 69–71 行记录了这一行为）。

同时，默认词表把两类性质完全不同的词混在一起，且统一用「包含」匹配：

| 类别 | 词 | 问题 |
| --- | --- | --- |
| 只出现在广告里 | 代练、代打、工作室、外挂、脚本、代售、秒团 | 硬拦合理 |
| 交易/组队频道的日常词 | 招募、收徒、拉人、出售、带本、带刷、私聊我 | 「求带本」「公会招募」被当场拦，且不可恢复 |

这正好与《分层混合评分框架》（该文档已删除，内容并入 [评分算法](../../scoring.md)）的原则相反：该文要求硬规则只处理「确定性极高」的垃圾信息，可能误伤的信号走计分（框架第一层与第二层）。当前是「低确定性的中文子串当场拦，高确定性的 URL 与手机号只加 3–5 分」。

本插件面向公开发布，默认配置必须保守，且必须给用户一条纠正误拦的通道。本设计只解决关键词这一层，不涉及短窗口重复拦截、变体相似度与分频道阈值。

## 2. 目标 / 非目标

### 2.1 目标

1. 关键词支持「拦截」与「加分」两种动作，按词配置，动作与匹配模式（包含 / 整词）正交。
2. 内置词按确定性重新分组，公开发布时默认不误伤正常交易与组队聊天。
3. 老存档升级后，用户自建词的行为与升级前完全一致。
4. 提供误拦纠正入口：右键菜单加入白名单，关键词行内切换动作。

### 2.2 非目标

- 不引入用户可编辑的正则 / Lua pattern 规则。
- 不做消息变体相似度（Levenshtein）。
- 不做分频道阈值或负载自适应阈值。
- 不在本次修复跨会话时间戳与热路径重建问题（另行处理，但本次改动不得使其恶化）。

### 2.3 反目标（做完这些等于失败）

- 让「新增一个词就立刻生效」的直觉失效：用户自建词必须默认拦截。
- 升级悄悄改变用户已有的过滤结果：只允许内置词按新默认值变化，且必须在发布说明中写明。
- 白名单变成跨 realm 放行列车的入口。

## 3. 约束

- Lua 5.1 + WoW 沙箱；`Core/` 不得出现游戏 API，时间戳由调用方传入。
- 存档向后兼容：`Storage.CURRENT_VERSION` 从 1 升到 2，并提供迁移。
- 界面文本只写在 `API/Locale.lua`。
- 纯逻辑必须能离线断言（`tests/`，`lua tests/run.lua`）。

## 4. 实现方案

### 4.1 选型

| 方案 | 做法 | 取舍 |
| --- | --- | --- |
| A 全软化 | 所有关键词只加分，由总分决定拦不拦 | 误伤可自愈，但「加词 = 屏蔽」的直觉落空；只发一条广告的号要攒分才拦；命中但未达阈值的消息在过滤 tab 里完全不可见 |
| B 保持现状 + 重分词表 | 命中即拦，只调整默认词 | 零迁移成本、即时性最好；但误伤仍不可恢复，只是概率降低，且用户新增词仍进硬拦 |
| **C 每词动作（选用）** | 词带 `action`：`block` / `score`；内置词按确定性预设，用户新增词默认 `block` | 保住即时性，同时把高误伤词降级为软信号；代价是设置面板每行多一个控件、存档需要迁移 |

选 C：它把「确定性」显式化到词级别，而不是靠全局开关或删词去逼近框架要求的分层原则，同时不牺牲「加词立刻生效」的直觉。

### 4.2 数据模型

```lua
db.keywords = {
    ["代练"] = { type = "包含", action = "block", builtin = true },
    ["招募"] = { type = "包含", action = "score", weight = 2, builtin = true },
    ["我的词"] = { type = "包含", action = "block", builtin = false },
}
```

| 字段 | 取值 | 说明 |
| --- | --- | --- |
| `type` | `"包含"` / `"整词"` | 与现状一致，与 `action` 正交 |
| `action` | `"block"` / `"score"` | 缺省按 `"block"` 处理（读取侧兜底） |
| `weight` | 1–5，默认 2 | 仅 `action == "score"` 生效，超出范围夹取 |
| `builtin` | `true` / `nil` | 与现状一致，用于「删除内置词」记录 |

一条消息命中多个 `score` 词时**取最大权重**，不求和，避免堆词顶格。`weight` 上限 5 与「单条消息加分合计封顶 5 分」对齐。

### 4.3 判定流程

`onChatEvent` 的判定顺序改为：

```text
去重 → Policy.Classify → 黑名单（命中即拦）
     → 白名单（命中即放行）    ← 新增
     → Policy.ShouldInspect（不管辖则放行）
     → 关键词解析（block 词候选原因 / score 词提供分值）
     → ScoreEngine（始终执行，累积分值）
     → 决定拦截原因：block 词优先，其次分值 ≥ 阈值
```

黑名单必须先于白名单，沿用「黑名单优先于一切」的既有约束；白名单必须早于频道开关与豁免，否则「这个玩家永远不拦」的语义会被频道开关截断。

关键词命中**不短路评分**：被 `block` 词拦下的消息仍然进入 `ScoreEngine.Evaluate`，照常累积 `repeatContent`、`floodRate` 与关键词分。这是现有设计的有意行为（`docs/scoring.md` 第 69 行），保留它的原因是：用户把某个词降级或删除后，该玩家的历史行为仍应反映在分值上，否则封广告号的能力会随用户改词而清零。

### 4.3.1 关键词总开关的语义

`settings.keywordEnabled` 控制**整个关键词阶段**（`block` 与 `score` 一并生效或一并失效），而不只是 `block`：

| keywordEnabled | keywordCountsAsScore | 结果 |
| --- | --- | --- |
| 开 | 开 | `block` 词拦截并 +1；`score` 词按权重加分 |
| 开 | 关 | `block` 词拦截但 +0；`score` 词按权重加分 |
| 关 | 任意 | 不做关键词匹配：无拦截、无关键词分；其余评分信号正常 |

理由：开关名是「启用关键词过滤」，若关掉后 `score` 词仍在影响评分列表，用户看到的行为与开关名字矛盾。`keywordCountsAsScore` 因此收窄为「只要是关键词动作产生的分值是否计入评分」，且只对 `block` 词有实际作用。

关键词分桶不新增框架，`KeywordFilter.MatchAll` 返回的命中词名就是 `db.keywords` 的键，动作直接查表得到：

```lua
-- API/ChatHook.lua，抽成纯函数以便离线测试
-- keywordEnabled 为假时直接返回 nil, 0，调用方不再进入关键词阶段
function ChatHook.EvaluateKeywords(db, settings, text)
    if not settings.keywordEnabled then
        return nil, 0
    end
    local hits = ns.KeywordFilter.New(db.keywords):MatchAll(text)
    local blockedName, points = nil, 0
    for _, name in ipairs(hits) do
        local entry = db.keywords[name]
        local action = (type(entry) == "table" and entry.action) or "block"
        if action == "score" then
            local weight = (type(entry) == "table" and tonumber(entry.weight)) or 2
            weight = math.max(1, math.min(5, weight))
            if weight > points then points = weight end
        elseif blockedName == nil then
            blockedName = name
        end
    end
    return blockedName, points
end
```

`blockedName` 取排序后的第一个命中词（`KeywordFilter.New` 已按键名排序），与现状的「原因里显示首个命中词」一致。

评分链路的接口由 `keywordHit` 布尔改为分值：

```lua
-- Core/ScoreEngine.lua
result = ScoreEngine.Evaluate(engine, entry, { text = text, keywordPoints = points }, now)
-- Evaluate 内部：addSignal("keyword", message.keywordPoints or 0)
```

`keywordPoints` 的计算规则（在评分仍会执行的前提下）：

- 有 `score` 词命中 → 取最大权重。
- 只有 `block` 词命中 → 若 `settings.keywordCountsAsScore` 为真，记 1 分（保留现状语义：被拦的消息仍为该玩家的信誉累积做贡献）。
- 两类都有 → 取两者较大值，同一条消息不为「关键词」重复计分。
- `keywordEnabled` 为假 → 恒为 0（见 4.3.1）。

`Core/ScoreEngine.lua` 的 `SIGNAL_KINDS.keyword` 与 `API/Locale.lua` 的 `SIGNAL_NAMES.keyword` 保持不变，设置面板的「触发：关键词」展示不受影响。

### 4.4 默认词表

`Storage.BUILTIN_KEYWORDS` 从字符串数组改为记录数组：

```lua
Storage.BUILTIN_KEYWORDS = {
    { word = "代练",   action = "block" },
    { word = "代打",   action = "block" },
    { word = "工作室", action = "block" },
    { word = "外挂",   action = "block" },
    { word = "脚本",   action = "block" },
    { word = "代售",   action = "block" },
    { word = "秒团",   action = "block" },
    { word = "招募",   action = "score", weight = 2 },
    { word = "收徒",   action = "score", weight = 2 },
    { word = "拉人",   action = "score", weight = 2 },
    { word = "出售",   action = "score", weight = 2 },
    { word = "带本",   action = "score", weight = 2 },
    { word = "带刷",   action = "score", weight = 2 },
    { word = "私聊我", action = "score", weight = 2 },
}
```

仍为 14 条，匹配模式统一 `包含`。`tests/test_storage.lua` 里 `#Storage.BUILTIN_KEYWORDS == 14` 的断言保留，其余断言随结构更新。

行为影响举例：单次「求带本」「公会招募」只加 2 分，阈值 10 下不会被拦，10 分钟后衰减到 1 分；连发广告的号会与其他信号叠加越线。

注意 `score` 词与「重复内容」信号会叠加：同一玩家 10 秒内连发 4 条完全相同的「求带本」，累计为 2 → 6 → 9 → 11.5，第 4 条被拦。这符合「密集重复同一个词就是刷屏」的判断；分散在 10 分钟内发 4 条则不会越线。若发布后认为过于敏感，调整 `score` 词的 `weight` 即可，不需要改代码结构。

### 4.5 迁移

```lua
Storage.CURRENT_VERSION = 2
```

迁移规则（对每个 `db.keywords[name]`）：

| 存档状态 | 处理 |
| --- | --- |
| 有 `action` | 不动 |
| 无 `action`，`builtin == true` 且在内置表里 | 按新内置表赋 `action` / `weight` |
| 无 `action`，其余（用户自建词） | `action = "block"`，行为与升级前一致 |
| `type` 被用户改过（如改成 `整词`） | 保留 `type`，只补 `action` |

实现必须在 `Storage.EnsureDefaults` **之后**执行迁移，且**不能**用 `db.version or Storage.CURRENT_VERSION` 来取旧版本号——老存档没有 `version` 字段，那样会被直接当成 v2，迁移被静默跳过。正确写法是先取 `local oldVersion = db.version or 1`，迁移完成后再写 `db.version = Storage.CURRENT_VERSION`。

`EnsureDefaults` 补齐缺失的内置词时，按新内置表写入 `action` 与 `weight`；`removedBuiltin` 的语义不变。

### 4.6 白名单

- 新存档字段 `db.whitelist = {}`，形状与 `blacklist` 一致：键为小写完整名，值为 `{ name = 显示名, addedAt = 时间戳 }`。
- 复用 `Core/Blacklist.lua`，构造时传选项 `{ exactOnly = true }`：**只做精确匹配，不做前缀扩展**。
- 匹配天然不跨 realm：只有 `senderKey` 与条目完全相等才命中，`张三` 这个键不会匹配 `张三-凤凰之神`。
- 因此输入侧**不强制**校验 `-`：空输入拒绝，非空一律接受，提示文案建议写「名字-服务器」。这样战网密语这类 `senderKey` 可能不含 realm 的场景也能加白，而不会引入跨服放行。
- 判定位置见 4.3：黑名单之后、`Policy.ShouldInspect` 之前。
- 右键菜单 `MENU_UNIT_FRIEND` / `MENU_UNIT_FRIEND_OFFLINE` 增加「加入白名单」，`contextData.name` 已经是带 realm 的完整名。

### 4.7 设置面板

- 关键词行右侧文本改为 `匹配模式 · 动作`：`包含 · 拦截`、`包含 · 加分 2`，内置词保留「（内置）」后缀。
- 行内复用现有的 `blacklist` 按钮槽位（44px）作为动作切换：当前是 `block` 时显示「设为加分」，是 `score` 时显示「设为拦截」。
- 新增关键词默认 `block`，不提供权重输入（固定 2），保持界面简洁。
- 新增「白名单」画布子分类，与「黑名单」并列，复用 `createScrollList` / `placeRow` / `finishRows`，行内容为名字 + 完整名，按钮只有「删除」。
- `API/Locale.lua` 新增：`CATEGORY_WHITELIST`、`ACTION_BLOCK`、`ACTION_SCORE_FMT`、`BUTTON_SET_BLOCK`、`BUTTON_SET_SCORE`、`INPUT_PLACEHOLDER_WHITELIST`、`INPUT_WHITELIST_HINT`、`LIST_EMPTY_WHITELIST`、`CONTEXT_ADD_WHITELIST`。

### 4.8 可解释性

- `block` 词命中：原因 `[关键词:代练]`，行为不变。
- `score` 词命中但未达阈值：不写过滤 tab、不产生拦截记录，只在评分记录的 `reasons` 里留下 `keyword`。
- 达阈值被拦：原因 `[分值 12.4 ≥ 10]`，不带具体词名（与现状一致）。
- 设置面板「自动评分」列表里的「触发：关键词」照旧显示。

### 4.9 测试

| 文件 | 新增断言 |
| --- | --- |
| `tests/test_storage.lua` | 新存档内置词带 action；v1 存档（无 version、无 action）迁移后内置词按新表取值；用户自建词迁移为 `block`；用户改过的 `type` 不被覆盖；迁移后 `version == 2` |
| `tests/test_chathook.lua` | `EvaluateKeywords`：block 词返回词名、score 词返回分值、两类同现取较大分、同条消息多个 score 词取最大权重、空词表返回 nil、`keywordEnabled = false` 时恒返回 `nil, 0` |
| `tests/test_policy.lua` | 白名单精确匹配命中；`张三` 不匹配 `张三-凤凰之神`；黑名单优先于白名单 |
| `tests/test_scoreengine.lua` | `keywordPoints` 直接计入 `keyword` 信号；`keywordPoints = 0` 时不产生该信号 |
| `tests/ingame/verify.lua` | 设置子分类从 5 个变 6 个；玩家右键菜单按钮从 2 个变 3 个 |

`ChatHook.EvaluateKeywords` 纯函数化是为了绕开 `onChatEvent` 对 `Ambiguate`、`C_FriendList` 等游戏 API 的依赖，现有 `test_chathook.lua` 只能测 `DedupeKey`，正是这个原因。

## 5. 风险与取舍

1. **升级后默认行为变化**：7 个内置词从「拦截」变「加分」，用户会感觉「没以前狠」。这是本设计的目的，但必须在发布说明与 README 中写明，并提供「把某个词改回拦截」的一步操作。
2. **白名单精确匹配的反直觉**：用户手输 `张三` 加白后，`张三-服务器` 的消息仍会被过滤。缓解：输入框旁的提示文案明确写「请填写 名字-服务器」，右键入口自动填入完整名。
3. **战网密语的 `senderKey` 形态待验证**：`CHAT_MSG_BN_WHISPER` 的 `arg2` 是否带 realm 需要在游戏内确认。精确匹配在两种形态下都安全（不会误放行），只是用户需要按实际显示名填。
4. **权重与单条封顶的交互**：`score` 词权重 2 与 `contact` 的 5 分同现时，合计仍被封顶到 5，权重实际被压缩。可接受，且与现有防误伤规则一致。
5. **动作切换按钮占用 `blacklist` 槽位**：`placeRow` 的按钮是按槽位共享的，关键词列表本来就没用到该槽位，改动不会影响评分列表与黑名单列表。但若将来关键词列表也要「加入黑名单」按钮，需要重新排布。

## 6. 留给建造者的决定

- 动作切换控件的具体形态（44px 按钮循环 vs 下拉），只要不引入新的行高与列宽冲突即可。
- 迁移代码放在 `Core/Storage.lua` 内部还是独立文件；若独立，需加入 `.toc` 且排在 `Storage.lua` 之后。
- 白名单列表是否显示 `addedAt`。
- `EvaluateKeywords` 放在 `API/ChatHook.lua` 还是下沉到 `Core/`；下沉更利于测试，但需要 `Core` 侧持有 `db.keywords` 的动作解析逻辑。

## 7. 验收标准

1. 全新安装：`db.keywords` 14 条，7 条 `block`、7 条 `score`；`db.whitelist` 为空表。
2. 用 v1 存档启动：用户自建词全部仍为拦截；内置词按第 4.4 节取值；`db.version == 2`；其余设置项不变。
3. 「求带本」「公会招募」**单个玩家单次**出现不被拦截；**5 个不同玩家各发一条**也都不被拦截（每人独立记分，各 +2）。
4. **同一玩家** 10 秒内连发 4 条「求带本」会被拦在第 4 条：2 → 6（重复 +2、关键词 +2）→ 9（重复 +1、关键词 +2）→ 11.5（重复 +0.5、关键词 +2）≥ 阈值 10。这是有意行为——密集重复同一个词本身就是刷屏。同一玩家在 10 分钟内分散发 4 条则不会越线（衰减抵消）。
5. 「代练私聊」立即被拦，原因显示 `[关键词:代练]`，且该消息仍计入评分记录。
6. 关闭「启用关键词过滤」后，「求带本」与「代练私聊」都不再被拦，评分列表里也不再出现关键词贡献。
7. 右键「加入白名单」后，该玩家在综合、交易、说、喊、密语中都不再被拦；若该玩家同时在黑名单里，仍被拦。
8. `lua tests/run.lua` 全绿；`/cw test` 自检通过。
