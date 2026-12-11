-- 覆盖 Core/Behavior.lua 的行为状态：最小间隔、节奏采样、文本精简。
-- 纯逻辑：时间由参数传入，测试里直接用数字当时间戳。
local H = require("tests.harness")

local Behavior = H.loadModule("Core/Behavior.lua")

-- ---------- 最小间隔 ----------

local function testNoHistoryNeverTriggers()
    Behavior.Reset()
    H.assertFalse(Behavior.CheckInterval(1000, "张三-甲", 3),
        "没有历史记录时不应触发间隔")
end

local function testIntervalTooShortTriggers()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertTrue(Behavior.CheckInterval(1002, "张三-甲", 3),
        "距上次放行 2 秒（阈值 3）应触发间隔")
end

local function testIntervalLongEnoughPasses()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1003, "张三-甲", 3),
        "距上次放行 3 秒（阈值 3）不应触发间隔")
end

local function testZeroThresholdDisabled()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1001, "张三-甲", 0),
        "阈值为 0 时应关闭该规则")
end

local function testBlockedMessageDoesNotRefreshTimer()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertTrue(Behavior.CheckInterval(1002, "张三-甲", 3), "首次应触发")
    -- 命中后不调 MarkAccepted：计时器仍停在 1000。
    -- 4 秒后（1004）距上次放行已 4 秒，不应再触发；
    -- 若实现错误地在命中时刷新计时器，计时器会变成 1002，
    -- 此时距上次放行只剩 2 秒，仍会触发——这条断言正好能区分两者。
    H.assertFalse(Behavior.CheckInterval(1004, "张三-甲", 3),
        "被拦下的消息不刷新计时器，4 秒后不应再触发")
end

local function testIntervalIsPerPlayer()
    Behavior.Reset()
    Behavior.MarkAccepted(1000, "张三-甲")
    H.assertFalse(Behavior.CheckInterval(1001, "李四-甲", 3),
        "其它玩家的计时器不应受影响")
end

testNoHistoryNeverTriggers()
testIntervalTooShortTriggers()
testIntervalLongEnoughPasses()
testZeroThresholdDisabled()
testBlockedMessageDoesNotRefreshTimer()
testIntervalIsPerPlayer()

-- ---------- 周期采样 ----------

-- 往采样器里灌一组时间戳，返回最后一次调用的结果
local function feed(times, senderKey, channelKey)
    senderKey = senderKey or "张三-甲"
    channelKey = channelKey or "CHAT_MSG_CHANNEL|综合"
    local result = false
    for _, t in ipairs(times) do
        result = Behavior.Sample(t, senderKey, channelKey)
    end
    return result
end

local function testSampleNeedsFiveTimestamps()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 20, 30 }), "4 个样本（3 个间隔）不应命中")
end

local function testSampleHitsOnSteadyRhythm()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "等间隔 10 秒应命中")
end

local function testSampleRejectsJitter()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 23, 32, 52 }), "抖动明显的节奏不应命中")
end

local function testSampleRejectsTooFast()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 2, 4, 6, 8 }), "间隔小于 3 秒属于连发，不应由周期规则命中")
end

local function testSampleDropsExpiredTimestamps()
    Behavior.Reset()
    H.assertFalse(feed({ 0, 10, 20, 30 }), "4 个样本不应命中")
    -- 第 5 个样本到来时，300 秒窗口外的旧样本应被丢弃，节奏重新累计
    H.assertFalse(feed({ 400 }), "窗口外的旧样本应被丢弃，节奏重新累计")
end

local function testSampleIsolatesChannels()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "综合频道应命中")
    H.assertFalse(feed({ 0 }, "张三-甲", "CHAT_MSG_CHANNEL|其它"),
        "另一频道应独立累计，不能借用别的频道的样本")
end

local function testSampleIsolatesPlayers()
    Behavior.Reset()
    H.assertTrue(feed({ 0, 10, 20, 30, 40 }), "张三-甲应命中")
    H.assertFalse(feed({ 0 }, "李四-甲", "CHAT_MSG_CHANNEL|综合"),
        "其它玩家应独立累计，不能借用别的玩家的样本")
end

testSampleNeedsFiveTimestamps()
testSampleHitsOnSteadyRhythm()
testSampleRejectsJitter()
testSampleRejectsTooFast()
testSampleDropsExpiredTimestamps()
testSampleIsolatesChannels()
testSampleIsolatesPlayers()

-- ---------- 文本精简 ----------

local function repeatText(unit, times)
    local parts = {}
    for i = 1, times do
        parts[i] = unit
    end
    return table.concat(parts)
end

local function testCondenseRejectsShortText()
    Behavior.Reset()
    H.assertNil(Behavior.Condense("短短短短"), "少于 12 个字符不值得压缩")
end

local function testCondenseChineseRepetition()
    Behavior.Reset()
    local result = Behavior.Condense(repeatText("刷屏", 15))
    H.assertNotNil(result, "整段重复的中文应被压缩")
    H.assertEqual(result.head, "刷屏", "重复单元应是「刷屏」")
    H.assertEqual(result.count, 15, "重复次数应是 15")
    H.assertEqual(result.tail, "", "没有尾部")
end

local function testCondenseKeepsTail()
    Behavior.Reset()
    local result = Behavior.Condense(repeatText("abc", 10) .. "XY")
    H.assertNotNil(result, "带尾部的重复文本应被压缩")
    H.assertEqual(result.head, "abc", "重复单元应是 abc")
    H.assertEqual(result.count, 10, "重复次数应是 10")
    H.assertEqual(result.tail, "XY", "尾部应原样保留")
end

local function testCondenseRejectsNonRepeatingText()
    Behavior.Reset()
    -- 36 个互不相同的字符：任何周期都不可能重复，必然不改写
    H.assertNil(Behavior.Condense("abcdefghijklmnopqrstuvwxyz0123456789"),
        "没有整段重复的文本不应被改写")
end

local function testCondenseCountsUnitsNotBytes()
    Behavior.Reset()
    local text = repeatText("刷屏", 15)
    H.assertEqual(string.len(text), 90, "前置条件：15 组「刷屏」共 30 个字、90 字节")
    local result = Behavior.Condense(text)
    H.assertEqual(result.count, 15, "次数应按重复单元的个数算，而不是字节数")
end

local function testCondenseShortUnitSpam()
    Behavior.Reset()
    -- 真实案例（交易频道刷屏）：3 组「[召唤大地公主]」共 24 个字符，
    -- 旧的 30 字符门槛把它整条挡在门外，这里锁住该回归。
    local result = Behavior.Condense(repeatText("[召唤大地公主]", 3))
    H.assertNotNil(result, "24 个字符的短单元刷屏应被压缩")
    H.assertEqual(result.head, "[召唤大地公主]", "重复单元应是「[召唤大地公主]」")
    H.assertEqual(result.count, 3, "重复次数应是 3")
    H.assertEqual(result.tail, "", "没有尾部")
end

local function testCondenseAbsorbsPartialTail()
    Behavior.Reset()
    -- 常见形态：分隔符只写在组与组之间（末组后面没有）。尾组
    -- 「召唤大地公主」是单元「召唤大地公主！」的前缀，应并进次数，
    -- 否则摘要末尾会原样多出一整份重复文本。
    local result = Behavior.Condense(repeatText("召唤大地公主！", 2) .. "召唤大地公主")
    H.assertNotNil(result, "分隔符形态的整段重复应被压缩")
    H.assertEqual(result.head, "召唤大地公主！", "重复单元应带上分隔符")
    H.assertEqual(result.count, 3, "不完整的尾组是单元前缀，应并入次数")
    H.assertEqual(result.tail, "", "并入后没有尾部")
end

local function testCondenseAbsorbsTruncatedTail()
    Behavior.Reset()
    -- 末组被聊天长度截断的形态：尾组「[召唤大」恰是单元的前缀，
    -- 按多出一组计入（末组不完整），不能把截断原文留在摘要末尾。
    -- 与之相对，非前缀尾组（abcabc……XY 的 XY）仍原样保留，
    -- 由 testCondenseKeepsTail 锁住。
    local result = Behavior.Condense("[召唤大地公主][召唤大地公主][召唤大")
    H.assertNotNil(result, "末组被截断的整段重复应被压缩")
    H.assertEqual(result.head, "[召唤大地公主]", "重复单元应是「[召唤大地公主]」")
    H.assertEqual(result.count, 3, "截断的尾组按多出一组计入")
    H.assertEqual(result.tail, "", "并入后没有尾部")
end

local function testCondenseLongFillerUnit()
    Behavior.Reset()
    -- 真实案例（综合频道招募刷屏）：重复单元 = 短语 + 18 个波浪线。
    -- 周期超过旧的 CONDENSE_MAX_PERIOD=16 时整条不精简，这里锁住该回归。
    -- 结尾的「塑造者之台来个N~」是单元前缀，应并进次数而不是留在尾部。
    local unit = "塑造者之台来个N" .. string.rep("~", 18)
    local result = Behavior.Condense(repeatText(unit, 6) .. "塑造者之台来个N~")
    H.assertNotNil(result, "「短语 + 长填充符」的整段重复应被压缩")
    H.assertEqual(result.head, unit, "重复单元应是「塑造者之台来个N + 波浪线」")
    H.assertEqual(result.count, 7, "不完整的尾组应并入次数，共 7")
    H.assertEqual(result.tail, "", "并入后没有尾部")
end

testCondenseRejectsShortText()
testCondenseChineseRepetition()
testCondenseShortUnitSpam()
testCondenseKeepsTail()
testCondenseAbsorbsPartialTail()
testCondenseAbsorbsTruncatedTail()
testCondenseRejectsNonRepeatingText()
testCondenseCountsUnitsNotBytes()
testCondenseLongFillerUnit()

-- ---------- 追踪条目数量有界 ----------

local function testTrackedPlayersAreBounded()
    Behavior.Reset()
    for i = 1, 400 do
        Behavior.MarkAccepted(i, "玩家" .. i)
    end
    local counts = Behavior.TrackedCounts()
    H.assertTrue(counts.players <= 256, "被追踪的玩家数应有上限，实际 " .. counts.players)
    -- 最久没有活动的那个玩家应已被淘汰：对他不再有间隔历史
    -- （若没淘汰，now=10 距他上次放行只有 9 秒，会被间隔规则命中）
    H.assertFalse(Behavior.CheckInterval(10, "玩家1", 60),
        "最久没活动的玩家应被淘汰，不再受间隔限制")
end

local function testTrackedSampleGroupsAreBounded()
    Behavior.Reset()
    for i = 1, 1200 do
        Behavior.Sample(i, "玩家" .. i, "CHAT_MSG_CHANNEL|综合")
    end
    local counts = Behavior.TrackedCounts()
    H.assertTrue(counts.groups <= 1024, "样本分组数应有上限，实际 " .. counts.groups)
end

testTrackedPlayersAreBounded()
testTrackedSampleGroupsAreBounded()
