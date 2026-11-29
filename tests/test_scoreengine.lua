local H = require("tests.harness")
local ScoreEngine = H.loadModule("Core/ScoreEngine.lua")

local function newEngine()
    local e = ScoreEngine.New()
    ScoreEngine.SetConfig(e, {
        threshold = 10,
        halfLifeMinutes = 10,
        keywordCountsAsScore = true,
    })
    return e
end

local function newEntry()
    return { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
end

local function testContactInfoScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789 详聊", keywordHit = false }, 1000)
    H.assertTrue(result.score > 0, "联系方式应加分")
    H.assertTrue(result.score <= 5, "单条消息合计不超过 5 分")
end

local function testSingleMessageCapsAtFive()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry,
        { text = "加QQ 123456789 www.abc.com 顶顶顶顶顶", keywordHit = true }, 1000)
    H.assertTrue(result.score <= 5, "多信号命中时合计仍应封顶 5 分")
end

local function testLinkScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "详见 http://example.com", keywordHit = false }, 1000)
    H.assertTrue(result.score > 0, "链接应加分")
end

local function testRepeatTextScoresMoreThanOnce()
    local e = newEngine()
    local entry = newEntry()
    local first = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    local second = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010)
    H.assertTrue(second.score > first.score, "重复内容应继续加分")
end

local function testRepeatDiminishes()
    -- 增量里混入了衰减，只能断言「严格递减」，具体分值由下面的用例覆盖
    local e = newEngine()
    local entry = newEntry()
    -- 第 1 次出现不记分，作为基线
    local s1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000).score
    local s2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010).score
    local s3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1020).score
    local s4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1030).score
    local inc2 = s2 - s1
    local inc3 = s3 - s2
    local inc4 = s4 - s3
    H.assertTrue(inc2 > 0, "第 2 次重复应有加分")
    H.assertTrue(inc3 < inc2, "第三次重复的增量应小于第二次")
    H.assertTrue(inc4 < inc3, "第四次重复的增量应继续递减")
end

local function testRepeatSignalPointsDiminish()
    -- 直接检查信号分值本身（增量里混入了衰减，只能断言严格递减）
    local e = newEngine()
    local entry = newEntry()
    local function signalPoints(result)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "repeatContent" then
                return signal.points
            end
        end
        return 0
    end

    -- 第 1 次出现不计分（还没有「重复」），第 2 次起才计分并递减
    local r1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000)
    local r2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1010)
    local r3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1020)
    local r4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1030)
    local r5 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1040)

    H.assertEqual(signalPoints(r1), 0, "第 1 次出现不算重复")
    H.assertEqual(signalPoints(r2), 2, "第 2 次重复得 2 分")
    H.assertEqual(signalPoints(r3), 1, "第 3 次重复得 1 分")
    H.assertEqual(signalPoints(r4), 0.5, "第 4 次重复得 0.5 分")
    H.assertEqual(signalPoints(r5), 0.5, "第 5 次重复仍是 0.5 分")
end

local function testFloodRateScores()
    local e = newEngine()
    local entry = newEntry()
    local result
    for i = 1, 5 do
        result = ScoreEngine.Evaluate(e, entry, { text = "消息" .. i, keywordHit = false }, 1000 + i)
    end
    H.assertEqual(result.score, 0, "10 秒内 5 条不应触发刷屏加分")
    result = ScoreEngine.Evaluate(e, entry, { text = "消息6", keywordHit = false }, 1006)
    H.assertTrue(result.score > 0, "第 6 条应触发刷屏加分")
end

local function testDecayHalvesScore()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 8
    entry.updated = 1000
    local after = ScoreEngine.DecayedScore(e, entry, 1000 + 600)
    H.assertNear(after, 4, 0.01, "一个半衰期后分值应减半")
end

local function testBlockedWhenAboveThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 10.5
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertTrue(result.blocked, "分值超过阈值应被屏蔽")
    H.assertEqual(result.score, 10.5, "普通消息不应额外加分")
end

local function testNotBlockedBelowThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 9.5
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertFalse(result.blocked, "分值低于阈值不应被屏蔽")
    H.assertEqual(result.score, 9.5, "普通消息不应额外加分")
end

local function testScoreAtThresholdBlocks()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 10
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordHit = false }, 1000)
    H.assertTrue(result.blocked, "等于阈值也应被屏蔽")
end

local function testKeywordHitOnlyCountsWhenEnabled()
    local e = newEngine()
    ScoreEngine.SetConfig(e, { threshold = 10, halfLifeMinutes = 10, keywordCountsAsScore = false })
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "代练", keywordHit = true }, 1000)
    H.assertEqual(result.score, 0, "关闭后关键词命中不计分")

    local e2 = newEngine()
    local entry2 = newEntry()
    local result2 = ScoreEngine.Evaluate(e2, entry2, { text = "代练", keywordHit = true }, 1000)
    H.assertTrue(result2.score > 0, "开启后关键词命中应计分")
end

local function testScoreCapsAtHundred()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 99
    entry.updated = 1000
    for i = 1, 20 do
        entry = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordHit = false }, 1000 + i)
    end
    H.assertTrue(entry.score <= 100, "分值不应超过 100")
end

testContactInfoScores()
testSingleMessageCapsAtFive()
testLinkScores()
testRepeatTextScoresMoreThanOnce()
testRepeatDiminishes()
testRepeatSignalPointsDiminish()
testFloodRateScores()
testDecayHalvesScore()
testBlockedWhenAboveThreshold()
testNotBlockedBelowThreshold()
testScoreAtThresholdBlocks()
testKeywordHitOnlyCountsWhenEnabled()
testScoreCapsAtHundred()
