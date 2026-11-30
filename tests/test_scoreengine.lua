local H = require("tests.harness")
local ScoreEngine = H.loadModule("Core/ScoreEngine.lua")

local function newEngine()
    local e = ScoreEngine.New()
    ScoreEngine.SetConfig(e, {
        threshold = 10,
        halfLifeMinutes = 10,
    })
    return e
end

local function newEntry()
    return { score = 0, updated = 0, recentTexts = {}, recentTimes = {}, reasons = {} }
end

local function testNormalizeRemovesAllWhitespace()
    H.assertEqual(ScoreEngine.NormalizeText("求 带 本"), "求带本", "归一化应删除所有空白")
    H.assertEqual(ScoreEngine.NormalizeText("  求带本  "), "求带本", "首尾空白也应删除")
    H.assertEqual(ScoreEngine.NormalizeText("a b\tc"), "abc", "制表符同样删除")
end

local function testContactInfoScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789 详聊", keywordPoints = 0 }, 1000)
    H.assertTrue(result.score > 0, "联系方式应加分")
    H.assertTrue(result.score <= 5, "单条消息合计不超过 5 分")
end

local function testSingleMessageCapsAtFive()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry,
        { text = "加QQ 123456789 www.abc.com 顶顶顶顶顶", keywordPoints = 1 }, 1000)
    H.assertTrue(result.score <= 5, "多信号命中时合计仍应封顶 5 分")
end

local function testLinkScores()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "详见 http://example.com", keywordPoints = 0 }, 1000)
    H.assertTrue(result.score > 0, "链接应加分")
end

local function testRepeatTextScoresMoreThanOnce()
    local e = newEngine()
    local entry = newEntry()
    local first = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000)
    local second = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1010)
    H.assertTrue(second.score > first.score, "重复内容应继续加分")
end

local function testRepeatDiminishes()
    -- 增量里混入了衰减，只能断言「严格递减」，具体分值由下面的用例覆盖
    local e = newEngine()
    local entry = newEntry()
    -- 第 1 次出现不记分，作为基线
    local s1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000).score
    local s2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1010).score
    local s3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1020).score
    local s4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1030).score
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
    local r1 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000)
    local r2 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1010)
    local r3 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1020)
    local r4 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1030)
    local r5 = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1040)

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
        result = ScoreEngine.Evaluate(e, entry, { text = "消息" .. i, keywordPoints = 0 }, 1000 + i)
    end
    H.assertEqual(result.score, 0, "10 秒内 5 条不应触发刷屏加分")
    result = ScoreEngine.Evaluate(e, entry, { text = "消息6", keywordPoints = 0 }, 1006)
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
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertTrue(result.blocked, "分值超过阈值应被屏蔽")
    H.assertEqual(result.score, 10.5, "普通消息不应额外加分")
end

local function testNotBlockedBelowThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 9.5
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertFalse(result.blocked, "分值低于阈值不应被屏蔽")
    H.assertEqual(result.score, 9.5, "普通消息不应额外加分")
end

local function testScoreAtThresholdBlocks()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 10
    entry.updated = 1000
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertTrue(result.blocked, "等于阈值也应被屏蔽")
end

local function testKeywordPointsAreAdded()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 3 }, 1000)
    H.assertNear(result.score, 3, 0.01, "关键词分值应直接计入总分")
end

local function testZeroKeywordPointsAddNothing()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertEqual(result.score, 0, "0 分不应产生关键词信号")
end

local function testRepeatedScoreWordBlocksAtFourth()
    local e = newEngine()
    local entry = newEntry()
    local blockedAt = nil
    for i = 1, 4 do
        local result = ScoreEngine.Evaluate(e, entry, { text = "求带本", keywordPoints = 2 }, 1000 + i)
        if result.blocked and blockedAt == nil then
            blockedAt = i
        end
    end
    H.assertEqual(blockedAt, 4, "同一玩家连发 4 条同文本的计分关键词应被拦在第 4 条")
end

local function testScoreCapsAtHundred()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 99
    entry.updated = 1000
    -- 必须始终传入同一个 entry（不是 Evaluate 的返回值），
    -- 否则每次迭代都拿到一张新的空记录，重复信号永远不累积，测不到上限。
    local result
    for i = 1, 20 do
        result = ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789", keywordPoints = 0 }, 1000 + i)
    end
    H.assertEqual(entry.score, 100, "分值应被压在 100 上限")
    H.assertTrue(result.score <= 100, "返回值也不应超过 100")

    -- 继续发消息仍不应突破上限
    ScoreEngine.Evaluate(e, entry, { text = "加QQ 123456789", keywordPoints = 0 }, 1021)
    H.assertEqual(entry.score, 100, "继续触发也不应突破 100 上限")
end

local function testSignalPointsMatchSpec()
    -- 规格表里的名义分值必须精确成立，而不只是「大于 0」
    local function pointsFor(kind, text, keywordPoints)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordPoints = keywordPoints }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == kind then return signal.points end
        end
        return 0
    end

    H.assertEqual(pointsFor("contact", "加QQ 123456789", 0), 5, "垃圾联系方式名义分值 5")
    H.assertEqual(pointsFor("link", "详见 http://example.com", 0), 3, "链接名义分值 3")
    H.assertEqual(pointsFor("keyword", "代练", 1), 1, "关键词名义分值按传入值计")
end

local function testSignalsKeepNominalPointsWhenCapped()
    local e = newEngine()
    local entry = newEntry()
    local result = ScoreEngine.Evaluate(e, entry,
        { text = "加QQ 123456789 www.abc.com 顶顶顶顶顶", keywordPoints = 1 }, 1000)
    H.assertEqual(result.applied, 5, "单条实际计入的分值应为 5")
    H.assertTrue(result.capped, "应标记为被封顶")
    -- 名义分值保持与规格表一致，不被压缩成小数
    local seen = {}
    for _, signal in ipairs(result.signals) do
        seen[signal.kind] = signal.points
    end
    H.assertEqual(seen.contact, 5, "联系方式的名义分值应为 5（不是被压缩后的小数）")
    H.assertEqual(seen.link, 3, "链接的名义分值应为 3")
end

local function testRepeatWindowExpires()
    local e = newEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000)
    -- 超过 10 分钟（600 秒）后，同一文本不再算重复
    local result = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000 + 601)
    local repeatPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "repeatContent" then repeatPoints = signal.points end
    end
    H.assertEqual(repeatPoints, 0, "超过 10 分钟后不再算重复内容")
end

local function testFloodWindowExpires()
    local e = newEngine()
    local entry = newEntry()
    -- 10 秒窗口内连发 6 条
    for i = 1, 6 do
        ScoreEngine.Evaluate(e, entry, { text = "消息" .. i, keywordPoints = 0 }, 1000 + i)
    end
    -- 间隔超过 10 秒后，窗口内的记录应被清空，不再触发刷屏
    local result = ScoreEngine.Evaluate(e, entry, { text = "消息7", keywordPoints = 0 }, 1000 + 100)
    local floodPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "floodRate" then floodPoints = signal.points end
    end
    H.assertEqual(floodPoints, 0, "超过 10 秒后刷屏窗口应失效")
end

local function testRecoveryWhenScoreFallsBelowThreshold()
    local e = newEngine()
    local entry = newEntry()
    entry.score = 12
    entry.updated = 1000
    local blocked = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000)
    H.assertTrue(blocked.blocked, "超过阈值时应被屏蔽")

    -- 一个半衰期后，分值减半到 6，低于阈值 10，应自动恢复
    local later = ScoreEngine.Evaluate(e, entry, { text = "普通消息", keywordPoints = 0 }, 1000 + 600)
    H.assertFalse(later.blocked, "分值衰减到阈值以下后应自动恢复")
end

local function testRecentTextWindowIsCapped()
    local e = newEngine()
    local entry = newEntry()
    -- 发送 15 条不同文本，超过 10 条的记忆上限
    for i = 1, 15 do
        ScoreEngine.Evaluate(e, entry, { text = "文本" .. i, keywordPoints = 0 }, 1000 + i)
    end
    local count = 0
    for _ in pairs(entry.recentTexts) do
        count = count + 1
    end
    H.assertTrue(count <= 10, "记住的最近文本不应超过 10 条")
end

local function testLongDigitRunDetected()
    -- 只有长数字串、没有 qq/微信 等其它特征——用来单独验证「6 位及以上数字串」这条规则。
    -- 注意末尾不能加 %f[%D] frontier：加了之后只匹配「恰好 6 位」，
    -- 真实的 8~10 位 QQ 号反而匹配不到。
    local function pointsFor(text)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordPoints = 0 }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "contact" then return signal.points end
        end
        return 0
    end

    H.assertEqual(pointsFor("87654321"), 5, "8 位数字串应判为联系方式")
    H.assertEqual(pointsFor("1234567890"), 5, "10 位数字串应判为联系方式")
    H.assertEqual(pointsFor("我的号码是87654321"), 5, "句中的 8 位数字串应判为联系方式")
    H.assertEqual(pointsFor("13812345678"), 5, "11 位手机号应判为联系方式")
    H.assertEqual(pointsFor("12345"), 0, "5 位数字不算长数字串")
end

local function testRepeatWithinWindowCounts()
    -- 10 分钟以内仍算重复——用来钉住 REPEAT_WINDOW = 600 这个常量
    local e = newEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = "顶", keywordPoints = 0 }, 1000 + 300)
    local repeatPoints = 0
    for _, signal in ipairs(result.signals) do
        if signal.kind == "repeatContent" then repeatPoints = signal.points end
    end
    H.assertEqual(repeatPoints, 2, "10 分钟以内重复应得 2 分")
end

local function testShortEnglishWordsAreNotGarbage()
    -- 普通英文短词不是乱码——否则玩家发 5 条「ok」就会被误判并屏蔽
    local function garbagePoints(text)
        local e = newEngine()
        local entry = newEntry()
        local result = ScoreEngine.Evaluate(e, entry, { text = text, keywordPoints = 0 }, 1000)
        for _, signal in ipairs(result.signals) do
            if signal.kind == "garbage" then return signal.points end
        end
        return 0
    end

    H.assertEqual(garbagePoints("ok"), 0, "「ok」不应判为乱码")
    H.assertEqual(garbagePoints("hi"), 0, "「hi」不应判为乱码")
    H.assertEqual(garbagePoints("gg"), 0, "「gg」不应判为乱码")
    H.assertEqual(garbagePoints("lol"), 0, "「lol」不应判为乱码")
    H.assertEqual(garbagePoints("asdfgh"), 2, "「asdfgh」应判为乱码")
    H.assertEqual(garbagePoints("a1b2c3"), 2, "「a1b2c3」应判为乱码")
end

local function testNegativeElapsedDecaysToZero()
    -- 客户端重启后 GetTime() 归零、存档里是上次会话的大数值，
    -- 负 elapsed 必须视为「早已过期」，而不是原样保留分值。
    local e = newEngine()
    local entry = { score = 10, updated = 1000, recentTexts = {}, recentTimes = {}, reasons = {} }
    H.assertEqual(ScoreEngine.DecayedScore(e, entry, 500), 0, "负 elapsed 应衰减到 0")
end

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

local function testVariantIgnoresLongText()
    local e = variantEngine()
    local entry = newEntry()
    -- 49 个汉字超过 48 字符上限，不参与变体比较
    local long = string.rep("金", 49)
    ScoreEngine.Evaluate(e, entry, { text = long, keywordPoints = 0 }, 1000)
    local result = ScoreEngine.Evaluate(e, entry, { text = long .. "！", keywordPoints = 0 }, 1010)
    H.assertNil(signalsOf(result).variantContent, "超过 48 字符的消息不参与变体检测")
end

local function testVariantIgnoresExpiredText()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    -- 超过 10 分钟重复窗口后，原文不再作为变体候选
    local result = ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡！", keywordPoints = 0 }, 1700)
    H.assertNil(signalsOf(result).variantContent, "超出 10 分钟窗口的文本不参与变体比较")
end

local function testVariantAnchorsOnFirstText()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡！", keywordPoints = 0 }, 1010)
    local keys = {}
    for key in pairs(entry.recentTexts) do
        keys[#keys + 1] = key
    end
    H.assertEqual(#keys, 1, "变体命中不应新增文本条目")
    H.assertEqual(keys[1], "收金币出点卡", "变体族应锚定在首次出现的那条文本上")
end

local function testVariantLengthBoundary()
    local e = variantEngine()
    local entry = newEntry()
    -- 48 个汉字正好在上限内，只差最后一个字仍算变体
    local base48 = string.rep("金", 47) .. "卡"
    local variant48 = string.rep("金", 47) .. "币"
    ScoreEngine.Evaluate(e, entry, { text = base48, keywordPoints = 0 }, 1000)
    local hit = ScoreEngine.Evaluate(e, entry, { text = variant48, keywordPoints = 0 }, 1010)
    H.assertNear(signalsOf(hit).variantContent or 0, 2, 0.0001, "48 字符以内的文本仍参与变体比较")
    -- 49 个汉字超出上限，不参与比较
    local miss = ScoreEngine.Evaluate(e, entry, { text = string.rep("金", 48) .. "币", keywordPoints = 0 }, 1020)
    H.assertNil(signalsOf(miss).variantContent, "超过 48 字符上限的消息不参与变体检测")
end

local function testVariantSharesCounterWithRepeatContent()
    local e = variantEngine()
    local entry = newEntry()
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1000)
    -- 原样重复 3 次，把这条文本的计数推到 4
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1001)
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1002)
    ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡", keywordPoints = 0 }, 1003)
    -- 变体与重复内容共用同一个计数，因此这次变体只加 0.5 分
    local result = ScoreEngine.Evaluate(e, entry, { text = "收金币出点卡！", keywordPoints = 0 }, 1004)
    H.assertNear(signalsOf(result).variantContent or 0, 0.5, 0.0001,
        "变体与重复内容共用计数，计数已到 4 时变体只加 0.5 分")
end

testNormalizeRemovesAllWhitespace()
testLongDigitRunDetected()
testNegativeElapsedDecaysToZero()
testRepeatWithinWindowCounts()
testShortEnglishWordsAreNotGarbage()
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
testKeywordPointsAreAdded()
testZeroKeywordPointsAddNothing()
testRepeatedScoreWordBlocksAtFourth()
testScoreCapsAtHundred()
testSignalPointsMatchSpec()
testSignalsKeepNominalPointsWhenCapped()
testRepeatWindowExpires()
testFloodWindowExpires()
testRecoveryWhenScoreFallsBelowThreshold()
testRecentTextWindowIsCapped()
testSplitCharsHandlesUtf8()
testSimilarityOfIdenticalText()
testSimilarityOfOneCharDifference()
testSimilarityRejectsLargeLengthGap()
testSimilarityOfEmptyStrings()
testVariantOfPreviousMessageScores()
testVariantIgnoresDistantText()
testVariantIgnoresShortText()
testVariantIgnoresDifferenceText()
testVariantDiminishes()
testVariantIgnoresLongText()
testVariantIgnoresExpiredText()
testVariantAnchorsOnFirstText()
testVariantLengthBoundary()
testVariantSharesCounterWithRepeatContent()
