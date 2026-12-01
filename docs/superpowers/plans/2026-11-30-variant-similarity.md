# 变体相似度检测 实现计划

> **面向 AI 代理的工作者：** 必需子技能：使用 subagent-driven-development（推荐）或 executing-plans 逐任务实现此计划。步骤使用复选框（`- [ ]`）语法来跟踪进度。

**目标：** 让「改一个字符/加标点/插空格」的变体刷屏也能被识别：空白在归一化阶段被删除（空格变体直接判重），其余近重复消息按字符级相似度计入新的 `variantContent` 评分信号。

**架构：** 先把 `normalizeText` 改成删除所有空白，让空格变体由 15 秒硬规则直接兜住；再在 `Core/ScoreEngine.lua` 新增 `SplitChars`（UTF-8 字符切分）与 `Similarity`（字符级 Levenshtein 归一化），在 `Evaluate` 里对 `entry.recentTexts` 中最近 3 条文本做比对；命中后沿用现有递减计分并把变体族的 `count`/`last` 推高。不新增存档字段，不做硬否决。

**技术栈：** Lua 5.1（WoW 沙箱）、离线断言 `lua tests/run.lua`、游戏内验证脚本 `tests/ingame/verify.lua`。

**规格：** [评分算法](../../scoring.md) 第二层 ②「消息重复度 / 相似度」（原文引用的《分层混合评分框架》已删除，内容并入评分算法文档）。框架只给了方向，本次的口径以下方「设计决策」为唯一生效版本。

## 设计决策

| 决策 | 取值 | 理由 |
| --- | --- | --- |
| 命中后的动作 | **只加评分，不硬拦** | 用户选择；与框架把相似度放在第二层的定位一致 |
| 比较单位 | **UTF-8 字符** | 一个汉字按 3 个字节算会让 80% 阈值退化成「只许改两个字」 |
| 空白处理 | **归一化删除所有空白字符** | 「求 带 本」直接在 15 秒硬规则里判成与「求带本」同一条，不必等相似度；代价是同一玩家两次仅差空白的正常发言会被判重 |
| 相似度公式 | `1 - 编辑距离 / 较长字符串长度` | 0..1，1 表示完全相同 |
| 触发阈值 | `>= 0.8` | 框架建议值 |
| 最短文本 | 6 个字符 | 「666」「谢谢」这类短句的相似度噪声太大 |
| 候选范围 | 该玩家最近 **3** 条不同文本，且在 10 分钟重复窗口内 | 变体刷屏是连续的；限制候选数把最坏 DP 成本压到 3×48×48 |
| 长度上限 | 48 个字符，超出跳过 | 长文本 DP 成本陡增，而长广告已有联系方式/链接信号覆盖 |
| 长度预筛 | 字符数差 / 较长长度 > 0.25 直接判 0 | 这类候选不可能达到 80% |
| 计分方式 | 复用 `diminishingPoints`。**变体族锚定在首次出现的那条文本上**：变体命中时不插入自己的条目，只推高被匹配条目的 `count`/`last` | 若每个变体各插一条，"族"永远是 count=1，第 3 次不会降到 1 分，递减失效 |

## 全局约束

- Lua 5.1；`Core/` 不得出现 `CreateFrame`、`GetTime`、`time(`、`C_` 前缀、`Settings`、`FCF_`、`EventRegistry`、`os.time`、`io`、`require`。
- 不新增 `.lua` 文件，不修改 `ChatWarden.toc`，不改存档结构与版本号（复用 `entry.recentTexts`）。
- 界面文本只写在 `API/Locale.lua`。
- 每个任务结束时 `lua tests/run.lua` 必须全绿。

## 审查重点（Review Focus）

1. **按字节比较导致中文阈值失真。** 一个汉字 3 字节，`1 - 3/len` 会让 4 字消息的「改一个字」直接跌破 50%。
2. **短文本噪声误伤。** 「666」与「777」相似度 0.67、「谢谢」与「谢谢你」是 0.67，不设最短长度就会给正常玩家加分。
3. **长文本让 DP 炸掉帧。** 缺少长度上限与候选数限制时，10 条 80 字消息 = 64k 次比较；长度预筛若写成「差异小才跳过」，等于没筛，白白付 DP 成本。
4. **删除所有空白后，仅差空白的正常发言在 15 秒内会被判重。** 例如「好的 我知道了」紧接着「好的我知道了」，这是本次改动的已知代价，需要确认它确实可接受、且文档写清了。
5. **新信号没接进 `SIGNAL_KINDS` 与 `SIGNAL_NAMES`。** 「自动评分」列表会直接显示 `variantContent` 这种内部键名。

---

### 任务 1：归一化删除所有空白

**文件：**

- 修改：`Core/ScoreEngine.lua`、`tests/test_scoreengine.lua`、`tests/test_chathook.lua`
- 文档：`docs/scoring.md`、`docs/verification-checklist.md`、`docs/superpowers/specs/2026-11-30-p0-hard-rules-design.md`

- [ ] **步骤 1：新增失败测试**

`tests/test_scoreengine.lua`：

```lua
local function testNormalizeRemovesAllWhitespace()
    H.assertEqual(ScoreEngine.NormalizeText("求 带 本"), "求带本", "归一化应删除所有空白")
    H.assertEqual(ScoreEngine.NormalizeText("  求带本  "), "求带本", "首尾空白也应删除")
    H.assertEqual(ScoreEngine.NormalizeText("a b\tc"), "abc", "制表符同样删除")
end
```

`tests/test_chathook.lua`：把 `testSpacedTextIsNotDuplicate` 改成对立断言：

```lua
local function testSpacedTextIsDuplicate()
    -- 归一化删除所有空白后，「求 带 本」与「求带本」是同一条消息
    local db = duplicateDb()
    local settings = decisionSettings()
    ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "求带本", 1000)
    local spaced = ChatHook.BuildDecision(db, settings, "say", "张三-甲", "张三", "求 带 本", 1010)
    H.assertNotNil(spaced, "仅差空白的消息应被判为重复")
    H.assertEqual(spaced.reasonKey, "duplicate", "原因应为重复消息")
end
```

同步更新两个文件的调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`NormalizeText("求 带 本")` 实际为 `"求 带 本"`；`testSpacedTextIsDuplicate` 拿到 nil。

- [ ] **步骤 3：改实现**

`Core/ScoreEngine.lua` 的 `normalizeText` 把「连续空白压成一个空格」改成「删除所有空白」：

```lua
local collapsed = string.gsub(trimmed, "%s+", "")
```

注释同步改写：空格与制表符会被删除，因此仅靠插入空格无法绕过重复检测。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：更新文档**

- `docs/scoring.md` 的「硬规则」一节：归一化规则改为「去首尾空白、删除所有空白字符、转小写」，并把「加空格不算重复」改为「加空格算同一条」。
- `docs/verification-checklist.md` 的 2.13 反过来写：先发「求带本」再发「求 带 本」，应被拦，原因 `[重复消息]`。
- `docs/superpowers/specs/2026-11-30-p0-hard-rules-design.md` 的「非目标」一条标注已被本次修订：空白不再阻止判重。

- [ ] **步骤 6：Commit**

```bash
git add Core/ScoreEngine.lua tests/test_scoreengine.lua tests/test_chathook.lua docs/scoring.md docs/verification-checklist.md docs/superpowers/specs/2026-11-30-p0-hard-rules-design.md
git commit -m "feat: 归一化删除所有空白，空格变体判为重复"
```

---

### 任务 2：字符切分与相似度纯函数

**文件：**

- 修改：`Core/ScoreEngine.lua`
- 测试：`tests/test_scoreengine.lua`

**产出接口：**

```lua
ScoreEngine.SplitChars(text) -> { "字", "符", "串" }   -- 按 UTF-8 切分，非法字节各自成一个元素
ScoreEngine.Similarity(charsA, charsB) -> number       -- 0..1，字符级 Levenshtein 归一化
```

- [ ] **步骤 1：新增失败测试**

```lua
local function testSplitCharsHandlesUtf8()
    H.assertEqual(#ScoreEngine.SplitChars("abc"), 3, "ASCII 每字节一个字符")
    H.assertEqual(#ScoreEngine.SplitChars("求带本"), 3, "汉字按字符计数")
    H.assertEqual(#ScoreEngine.SplitChars("求a带b"), 4, "中英混排按字符计数")
    H.assertEqual(#ScoreEngine.SplitChars(""), 0, "空串返回空表")
    H.assertEqual(#ScoreEngine.SplitChars(nil), 0, "非字符串返回空表")
end

local function testSimilarityOfIdenticalText()
    local a = ScoreEngine.SplitChars("收金币出点卡")
    H.assertNear(ScoreEngine.Similarity(a, a), 1, 0.0001, "完全相同应为 1")
end

local function testSimilarityOfOneCharDifference()
    local a = ScoreEngine.SplitChars("收金币出点卡")
    local b = ScoreEngine.SplitChars("收金币出点卡！")
    -- 编辑距离 1，较长长度 7 → 6/7 ≈ 0.857
    H.assertNear(ScoreEngine.Similarity(a, b), 6 / 7, 0.0001, "差一个字符应按字符计距离")
end

local function testSimilarityRejectsLargeLengthGap()
    local a = ScoreEngine.SplitChars("收金币")
    local b = ScoreEngine.SplitChars("收金币出点卡包邮")
    H.assertEqual(ScoreEngine.Similarity(a, b), 0, "长度差超过 25% 应直接判 0")
end

local function testSimilarityOfEmptyStrings()
    H.assertNear(ScoreEngine.Similarity({}, {}), 1, 0.0001, "两个空串视为相同")
    H.assertEqual(ScoreEngine.Similarity(ScoreEngine.SplitChars("收金币"), {}), 0, "一边为空判 0")
end
```

加进文件末尾的调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`ScoreEngine.SplitChars` 为 nil。

- [ ] **步骤 3：改实现**

1. `ScoreEngine.SplitChars(text)`：按 UTF-8 首字节判长（`>= 0xF0` 四字节、`>= 0xE0` 三字节、`>= 0xC0` 两字节、其余一字节），逐段 `string.sub` 取字符；非字符串或空串返回 `{}`。
2. `ScoreEngine.Similarity(a, b)`：
   - 取 `lenA = #a`、`lenB = #b`、`maxLen = math.max(lenA, lenB)`；`maxLen == 0` 返回 1。
   - 长度预筛：`math.abs(lenA - lenB) / maxLen > 0.25` 返回 0。
   - 一维滚动数组实现 Levenshtein（`prev` / `cur` 两行，空间 O(min)），编辑距离 `d`。
   - 返回 `1 - d / maxLen`。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add Core/ScoreEngine.lua tests/test_scoreengine.lua
git commit -m "feat: 新增 UTF-8 字符级相似度函数"
```

---

### 任务 3：把变体信号接入评分

**文件：**

- 修改：`Core/ScoreEngine.lua`、`API/Locale.lua`
- 测试：`tests/test_scoreengine.lua`

**产出接口：**

```lua
ScoreEngine.SIGNAL_KINDS.variantContent = true   -- 新增信号种类
-- Evaluate 内部常量：VARIANT_THRESHOLD = 0.8、VARIANT_MIN_LENGTH = 6、
--                     VARIANT_MAX_LENGTH = 48、VARIANT_COMPARE_LIMIT = 3
```

- [ ] **步骤 1：新增失败测试**

```lua
local function variantEngine()
    local e = newEngine()
    ScoreEngine.SetConfig(e, { threshold = 100, halfLifeMinutes = 10 })
    return e
end

local function signalsOf(result)
    local map = {}
    for _, signal in ipairs(result.signals) do
        map[signal.kind] = signal.points
    end
    return map
end

local function testVariantOfPreviousMessageScores()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡！", keywordPoints = 0 }, 1010)
    H.assertNear(signalsOf(result).variantContent or 0, 2, 0.0001,
        "与上一条高度相似的变体应加 2 分")
end

local function testVariantIgnoresDistantText()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    -- 再发三条不相关消息，把原文挤出最近 3 条
    ScoreEngine.Evaluate(e, entry, { text = "今天天气不错", keywordPoints = 0 }, 1001)
    ScoreEngine.Evaluate(e, entry, { text = "副本缺个治疗", keywordPoints = 0 }, 1002)
    ScoreEngine.Evaluate(e, entry, { text = "拍卖行在哪", keywordPoints = 0 }, 1003)
    local result = ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡！", keywordPoints = 0 }, 1004)
    H.assertNil(signalsOf(result).variantContent, "超出最近 3 条的原文不应再参与比较")
end

local function testVariantIgnoresShortText()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "666", keywordPoints = 0 }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = "777", keywordPoints = 0 }, 1010)
    H.assertNil(signalsOf(result).variantContent, "短文本不参与变体检测")
end

local function testVariantIgnoresDifferenceText()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = "低价出装备", keywordPoints = 0 }, 1010)
    H.assertNil(signalsOf(result).variantContent, "相似度不足 80% 不应加变体分")
end

local function testVariantDiminishes()
    local e = variantEngine()
    local entry = newEntry()
    -- 三个变体都与锚点「收金币出点卡」只差一个字符（5/6 ≈ 0.833）
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    local second = ScoreEngine.Evaluate(e, entry, { text = "收金币出点卷", keywordPoints = 0 }, 1010)
    local third = ScoreEngine.Evaluate(e, entry, { text = "收金币出点币", keywordPoints = 0 }, 1020)
    H.assertNear(signalsOf(second).variantContent or 0, 2, 0.0001, "第 2 次变体加 2 分")
    H.assertNear(signalsOf(third).variantContent or 0, 1, 0.0001, "第 3 次变体加 1 分")
end
```

加进调用列表。

- [ ] **步骤 2：运行测试确认失败**

运行：`lua tests/run.lua`
预期：FAIL，`signalsOf(result).variantContent` 为 nil。

- [ ] **步骤 3：改实现**

1. `ScoreEngine.SIGNAL_KINDS` 增加 `variantContent = true`。
2. `Evaluate` 在「重复内容」分支之后新增变体检测，且必须在**插入新文本条目之前**执行：
   - 用 `SplitChars` 切分本条消息；字符数 `< VARIANT_MIN_LENGTH` 或 `> VARIANT_MAX_LENGTH` 直接跳过。
   - 从 `entry.recentTexts` 中选出 `last` 最大的 `VARIANT_COMPARE_LIMIT` 条（同一次遍历完成，不要排序），只考虑 `now - info.last <= REPEAT_WINDOW` 的条目。
   - 对候选做字节长度快速预筛后再 `Similarity`；记录最高相似度及其所属条目。
   - 最高相似度 `>= VARIANT_THRESHOLD` 时：`info.count = info.count + 1`、`info.last = now`、`addSignal("variantContent", diminishingPoints(info.count))`，并**跳过**本次的「插入新文本条目」——变体族锚定在首次出现的那条文本上。
   - 未命中变体才按现有逻辑插入 `entry.recentTexts[normalized] = { count = 1, last = now }`。
3. `API/Locale.lua` 的 `SIGNAL_NAMES` 增加 `variantContent = "变体内容"`。

- [ ] **步骤 4：运行测试确认通过**

运行：`lua tests/run.lua`
预期：PASS。

- [ ] **步骤 5：Commit**

```bash
git add Core/ScoreEngine.lua API/Locale.lua tests/test_scoreengine.lua
git commit -m "feat: 变体内容作为评分信号"
```

---

### 任务 4：文档与验收清单

**文件：**

- 修改：`docs/scoring.md`、`docs/architecture.md`、`docs/verification-checklist.md`、`README.md`

- [ ] **步骤 1：更新 `docs/scoring.md`**

「六类信号」改为「七类信号」，表格增加一行：

```markdown
| 变体内容 | `variantContent` | 与该玩家最近 3 条消息之一的字符级相似度 ≥ 80%（且双方都 ≥ 6 个字符、≤ 48 个字符） | 第 2 次 +2，第 3 次 +1，第 4 次起 +0.5 |
```

并在「防误伤规则」补一条：短于 6 个字符的消息不参与变体检测，避免「666」「好的」被判成变体。

- [ ] **步骤 2：更新 `docs/architecture.md`**

`Core/ScoreEngine.lua` 的职责补「字符级相似度」；消息处理流程里注明关键词与变体只影响评分，不改变拦截原因优先级。

- [ ] **步骤 3：更新 `docs/verification-checklist.md`**

在第 3 组（自动评分）追加：

- `3.8` 让陌生人发「收金币出点卡」，10 秒后发「收金币出点卡！」，`/cw status` 里该玩家分值应比单条消息更高，且「触发」含「变体内容」。
- `3.9` 让陌生人 10 秒内发四条「收金币出点卡」逐步加标点，观察分值增量递减（2/1/0.5/0.5）。
- `3.10` 让陌生人发「666」再发「777」，不应出现「变体内容」。

- [ ] **步骤 4：更新 `README.md`**

功能列表的自动评分一条，把「六类信号」改为「七类信号」并点名变体内容。

- [ ] **步骤 5：验证并提交**

运行：`lua tests/run.lua`（预期 PASS）、`npx markdownlint docs/*.md`（只允许既有的 MD013 与 3.6 的 MD034）

```bash
git add docs/scoring.md docs/architecture.md docs/verification-checklist.md README.md
git commit -m "docs: 同步变体内容信号说明"
```
