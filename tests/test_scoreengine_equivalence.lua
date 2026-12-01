-- 等价性回归：把优化前的实现原样抄进来当「标准答案」，
-- 逐条比对优化后的判定结果。
--
-- 这组测试是「等价优化」这条硬要求的护栏：
-- 优化只允许换实现，不允许改判定。
local H = require("tests.harness")

local ScoreEngine = H.loadModule("Core/ScoreEngine.lua")

-- ---------------------------------------------------------------------------
-- 标准答案：优化前的原始实现（原样拷贝，只用于对照）
-- ---------------------------------------------------------------------------

local function oldNormalizeText(text)
    if type(text) ~= "string" then
        return ""
    end
    local lowered = string.lower(text)
    local collapsed = string.gsub(lowered, "%s+", "")
    return collapsed
end

local function oldDetectContact(text)
    local lower = string.lower(text)
    if string.find(lower, "qq", 1, true) then return true end
    if string.find(text, "扣扣") then return true end
    if string.find(text, "微信") then return true end
    if string.find(text, "威信") then return true end
    if string.find(lower, "加v", 1, true) then return true end
    if string.find(lower, "wx", 1, true) then return true end
    if string.find(lower, "%f[%d]1[3-9]%d%d%d%d%d%d%d%d%d") then return true end
    if string.find(lower, "%f[%d]%d%d%d%d%d%d") then return true end
    if string.find(lower, "[%w%.%-_]+@[%w%.%-_]+%.%a+") then return true end
    return false
end

local function oldDetectLink(text)
    if string.find(text, "http://") or string.find(text, "https://") then return true end
    if string.find(text, "www%.") then return true end
    if string.find(text, "%.com") or string.find(text, "%.cn") or string.find(text, "%.net") then return true end
    if string.find(text, "%.cc") or string.find(text, "%.top") or string.find(text, "%.xyz") then return true end
    if string.find(text, "%.vip") or string.find(text, "%.shop") or string.find(text, "%.info") then return true end
    return false
end

local function oldUtf8CharLen(byte)
    if byte >= 0xF0 then return 4 end
    if byte >= 0xE0 then return 3 end
    if byte >= 0xC0 then return 2 end
    return 1
end

local function oldCountChars(text)
    if type(text) ~= "string" then return 0 end
    local count = 0
    local i = 1
    local len = #text
    while i <= len do
        count = count + 1
        i = i + oldUtf8CharLen(string.byte(text, i))
    end
    return count
end

local function oldDetectGarbage(text)
    local runChar, runLen = nil, 0
    local i = 1
    local len = #text
    while i <= len do
        local charLen = oldUtf8CharLen(string.byte(text, i))
        local char = string.sub(text, i, i + charLen - 1)
        if char == runChar then
            runLen = runLen + 1
        else
            runChar = char
            runLen = 1
        end
        if runLen >= 5 then
            return true
        end
        i = i + charLen
    end
    local charCount = oldCountChars(text)
    if charCount >= 2 and charCount <= 6 and not string.find(text, "[\128-\255]") then
        local hasLetter = string.find(text, "%a") ~= nil
        local hasDigit = string.find(text, "%d") ~= nil
        if hasLetter and hasDigit then
            return true
        end
        if charCount >= 4 and hasLetter and string.find(text, "%l") and not string.find(text, "%u") then
            return true
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- 语料
-- ---------------------------------------------------------------------------

local CORPUS = {
    "",
    " ",
    "   \t\n ",
    "大家晚上好，今天团本还缺人吗",
    "求代练 本人WAR3 15年老玩家 价格好商量 加微信 abc123",
    "www.example.com 打折代购",
    "加qq123456 便宜卖号",
    "asdfghjkl",
    "工作室招募收徒 一对一教学 代练代打都有",
    "同上",
    "13700138000",
    "12345678901",
    "123456789012",
    "13812345678",
    "1381234567",
    "a12345",
    "x 123456 y",
    "add 13700138000 now",
    "12345",
    "123456",
    "111111111111",
    "19999999999",
    "12999999999",
    "1999999999",
    "199999999999",
    "test@example.com",
    "TEST@EXAMPLE.COM",
    "a@b.c",
    "a@b.c1",
    "a@.com",
    "a@..com",
    "@example.com",
    "name@host",
    "name@host.",
    "name@host.x",
    "name@host.1x",
    "QQ群 123456789",
    "qq",
    "QQ",
    "Wx: abc",
    "加V: abc",
    "扣扣",
    "微信",
    "威信",
    "http://example.com",
    "https://example.com/x",
    "HTTP://example.com",
    "www.",
    "WWW.EXAMPLE.COM",
    "a.com",
    "a.cn",
    "a.net",
    "a.cc",
    "a.top",
    "a.xyz",
    "a.vip",
    "a.shop",
    "a.info",
    "a.COM",
    "a.c",
    "aaaaa",
    "aaaaaa",
    "aaaa",
    "aaa",
    "ab",
    "a1",
    "a1b2",
    "a1b2c3",
    "asdfgh",
    "ASDFGH",
    "Ok",
    "hi",
    "gg",
    "lol",
    "消息1",
    "好的",
    "代练",
    "出售",
    "aaaaa代练",
    "代练aaaaa",
    "\228\189\160\229\165\189",      -- 代练（UTF-8）
    "\228\189\160\229\165\189\228\184\173\229\133\142", -- 代练代打
    "\240\159\152\128",               -- 表情（4 字节）
    "\228\189",                       -- 截断的 UTF-8 序列
    "\195",                           -- 单个续字节
    "abc\195\195\195\195\195",       -- 连续续字节
    "same same same same same",
    "s a m e s a m e s a m e s a m e",
    "1234567890",
    "987654321098765432109876543210",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "混合Mixed文本Text123",
    "代练qq微信123456",
}

-- 再补一批由语料两两拼接 / 变体出来的样本，覆盖相似度与扫描的组合
local function buildCorpus()
    local list = {}
    for i, text in ipairs(CORPUS) do
        list[i] = text
    end
    local extra = {}
    for i = 1, #CORPUS do
        for j = 1, #CORPUS do
            if (i + j) % 7 == 0 then
                extra[#extra + 1] = CORPUS[i] .. CORPUS[j]
                extra[#extra + 1] = string.upper(CORPUS[i]) .. CORPUS[j]
                extra[#extra + 1] = string.gsub(CORPUS[i], "%s", "")
            end
        end
    end
    for _, text in ipairs(extra) do
        list[#list + 1] = text
    end
    return list
end

local corpus = buildCorpus()

-- ---------------------------------------------------------------------------
-- 用例
-- ---------------------------------------------------------------------------

-- 1) 归一化文本
for _, text in ipairs(corpus) do
    H.assertEqual(oldNormalizeText(text), ScoreEngine.NormalizeText(text), "归一化不一致: " .. text)
end
H.assertEqual(oldNormalizeText(nil), ScoreEngine.NormalizeText(nil))
H.assertEqual(oldNormalizeText(12345), ScoreEngine.NormalizeText(12345))

-- 2) 联系方式
for _, text in ipairs(corpus) do
    H.assertEqual(oldDetectContact(text), ScoreEngine.DetectContact(text), "联系方式判定不一致: " .. text)
end

-- 3) 链接
for _, text in ipairs(corpus) do
    H.assertEqual(oldDetectLink(text), ScoreEngine.DetectLink(text), "链接判定不一致: " .. text)
end

-- 4) 乱码
for _, text in ipairs(corpus) do
    H.assertEqual(oldDetectGarbage(text), ScoreEngine.DetectGarbage(text), "乱码判定不一致: " .. text)
end

-- 5) 相似度：新实现与「按字符数组比较」的旧实现必须给出一致的结论。
--    相似度是 O(n·m) 的计算，这里只用基础语料做全量两两比较，
--    派生语料按步长抽样，避免把测试本身变成性能测试。
local function compareSimilarity(a, b, threshold)
    local oldScore = ScoreEngine.Similarity(ScoreEngine.SplitChars(a), ScoreEngine.SplitChars(b))
    local newScore = ScoreEngine.TextSimilarityBounded(a, b, threshold)
    if oldScore >= threshold then
        H.assertNotNil(newScore, "相似度应达标但被判不达标: " .. a .. " / " .. b)
        H.assertNear(oldScore, newScore, 1e-9, "相似度数值不一致: " .. a .. " / " .. b)
    elseif newScore ~= nil then
        H.assertTrue(newScore < threshold, "相似度不应达标: " .. a .. " / " .. b)
        H.assertNear(oldScore, newScore, 1e-9, "相似度数值不一致: " .. a .. " / " .. b)
    end
end

for i = 1, #CORPUS do
    for j = 1, #CORPUS do
        compareSimilarity(CORPUS[i], CORPUS[j], 0.8)
    end
end

for i = 1, #corpus do
    local j = ((i * 37) % #corpus) + 1
    compareSimilarity(corpus[i], corpus[j], 0.8)
end

-- 6) 低阈值下的相似度必须完全一致（带状计算覆盖到的格子都要算对）
for i = 1, #CORPUS do
    for j = 1, #CORPUS do
        if (i * 17 + j) % 3 == 0 then
            local a = CORPUS[i]
            local b = CORPUS[j]
            local oldScore = ScoreEngine.Similarity(ScoreEngine.SplitChars(a), ScoreEngine.SplitChars(b))
            local newScore = ScoreEngine.TextSimilarityBounded(a, b, 0.2)
            if newScore ~= nil then
                H.assertNear(oldScore, newScore, 1e-9, "低阈值相似度不一致: " .. a .. " / " .. b)
            end
        end
    end
end

-- 7) 变体检测：同样的最近文本集合下，新旧实现要挑出同一条候选。
local function pickVariant(entry, normalized, now)
    -- 旧版 findVariant 的逐字拷贝
    local chars = ScoreEngine.SplitChars(normalized)
    local charCount = #chars
    if charCount < 6 or charCount > 48 then
        return nil
    end
    local top = {}
    for key, candidate in pairs(entry.recentTexts) do
        if key ~= normalized and type(candidate) == "table" and candidate.last
            and candidate.last <= now and (now - candidate.last) <= 600 then
            local position = #top + 1
            for i = 1, #top do
                if candidate.last > top[i].last then
                    position = i
                    break
                end
            end
            if position <= 3 then
                table.insert(top, position, { text = key, last = candidate.last, info = candidate })
                if #top > 3 then
                    table.remove(top)
                end
            end
        end
    end
    local bestInfo = nil
    local bestScore = 0
    for i = 1, #top do
        local candidateChars = ScoreEngine.SplitChars(top[i].text)
        local candidateCount = #candidateChars
        if candidateCount >= 6 and candidateCount <= 48 then
            local score = ScoreEngine.Similarity(chars, candidateChars)
            if score > bestScore then
                bestScore = score
                bestInfo = top[i].info
            end
        end
    end
    if bestScore >= 0.8 then
        return bestInfo
    end
    return nil
end

local VARIANT_TEXTS = {
    "加微信 abc123 便宜",
    "加微信 abc124 便宜",
    "加微信 abc125 便宜",
    "工作室招募收徒",
    "工作室招骋收徒",
    "收徒 代练 代打",
    "大家晚上好今天团本还缺人吗",
    "同 上",
    "卖号加qq123456",
    "卖号加qq123457",
}

-- 变体分支只有在「新文本」上才会触发（与已有文本完全相同时走重复分支），
-- 所以这里把待测文本本身排除在候选之外，再比较新旧实现挑中的是不是同一条。
for i = 1, #VARIANT_TEXTS do
    local message = VARIANT_TEXTS[i]
    local now = 1000

    local recentTexts = {}
    local k = 1
    for index, text in ipairs(VARIANT_TEXTS) do
        if index ~= i then
            recentTexts[text] = { count = 1, last = now - k }
            k = k + 1
        end
    end

    local entry = { recentTexts = recentTexts }
    local oldPick = pickVariant(entry, ScoreEngine.NormalizeText(message), now)

    local engine = ScoreEngine.New()
    engine.config.threshold = 999
    local probe = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
    for text, info in pairs(recentTexts) do
        probe.recentTexts[text] = { count = info.count, last = info.last }
    end
    ScoreEngine.Evaluate(engine, probe, { text = message, periodic = false }, now)

    -- 变体命中会把被匹配文本的 count 加一，这里据此反查新实现挑中的那条。
    local newPick = nil
    for text, info in pairs(probe.recentTexts) do
        if info.count > 1 then
            if newPick ~= nil then
                H.assertTrue(false, "变体只能命中一条候选: " .. message)
            end
            newPick = info
        end
    end

    if oldPick == nil then
        H.assertNil(newPick, "变体不应被识别: " .. message)
    else
        H.assertNotNil(newPick, "变体应被识别: " .. message)
        -- 两边的候选表是不同对象，按候选的唯一时间戳比对即可。
        H.assertEqual(oldPick.last, newPick.last, "变体选中的候选不一致: " .. message)
    end
end

-- 断言结果由 tests/run.lua 统一汇总，这里不单独报告。
