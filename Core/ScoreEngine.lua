-- 评分引擎：信号检测、累加、衰减与阈值判定。纯逻辑，时间由参数传入。
local M = {}

local ScoreEngine = M

-- Core 层不持有界面文本（约束：界面文本集中在 API/Locale.lua），
-- 这里只导出信号「种类」的集合；中文显示名在 API/Locale.lua 的 SIGNAL_NAMES。
ScoreEngine.SIGNAL_KINDS = {
    repeatContent = true,
    floodRate = true,
    contact = true,
    link = true,
    garbage = true,
    keyword = true,
    variantContent = true,
}

local MAX_SCORE = 100
local MAX_SINGLE_MESSAGE_POINTS = 5
local REPEAT_WINDOW = 600          -- 10 分钟
local FLOOD_WINDOW = 10            -- 10 秒
local FLOOD_LIMIT = 5              -- 窗口内超过 5 条开始计分
local REPEAT_TEXT_LIMIT = 10       -- 每个玩家最多记住 10 条最近文本
local VARIANT_THRESHOLD = 0.8      -- 变体相似度阈值（字符级）
local VARIANT_MIN_LENGTH = 6       -- 参与变体比较的最短字符数
local VARIANT_MAX_LENGTH = 48      -- 参与变体比较的最长字符数
local VARIANT_COMPARE_LIMIT = 3    -- 每次最多比较该玩家最近的几条文本

local function copyConfig(config)
    local out = { threshold = 10, halfLifeMinutes = 10 }
    if type(config) == "table" then
        if type(config.threshold) == "number" then out.threshold = config.threshold end
        if type(config.halfLifeMinutes) == "number" then out.halfLifeMinutes = config.halfLifeMinutes end
    end
    return out
end

function ScoreEngine.New()
    return { config = copyConfig(nil) }
end

function ScoreEngine.SetConfig(engine, config)
    engine.config = copyConfig(config)
end

-- 归一化文本用于重复检测：去掉首尾空白、删除所有空白字符、转小写。
-- 空格与制表符都会被删除，因此仅靠插入空格无法绕过重复检测。
-- 短窗口否决复用同一套规则，避免出现两份不一致的「什么算同一条消息」。
local function normalizeText(text)
    if type(text) ~= "string" then
        return ""
    end
    local lowered = string.lower(text)
    local trimmed = string.gsub(lowered, "^%s*(.-)%s*$", "%1")
    local collapsed = string.gsub(trimmed, "%s+", "")
    return collapsed
end

ScoreEngine.NormalizeText = normalizeText

-- 同一信号重复触发时的递减加分：第 2 次 2 分，第 3 次 1 分，第 4 次起 0.5 分
local function diminishingPoints(count)
    if count <= 1 then return 0 end
    if count == 2 then return 2 end
    if count == 3 then return 1 end
    return 0.5
end

-- 垃圾联系方式。关键词大小写不敏感，因此在转小写后的文本上匹配 ASCII 部分。
local function detectContact(text)
    local lower = string.lower(text)
    if string.find(lower, "qq", 1, true) then return true end
    if string.find(text, "扣扣") then return true end
    if string.find(text, "微信") then return true end
    if string.find(text, "威信") then return true end
    if string.find(lower, "加v", 1, true) then return true end
    if string.find(lower, "wx", 1, true) then return true end
    -- 手机号：1 开头共 11 位。注意末尾**不能**加 %f[%D] frontier——
    -- 那会要求第 11 位后面紧跟非数字，导致 12 位以上的号码反而漏判。
    if string.find(lower, "%f[%d]1[3-9]%d%d%d%d%d%d%d%d%d") then return true end
    -- 纯长数字串（6 位及以上）。同样不能加末尾 frontier——
    -- 加了之后只匹配「恰好 6 位」，真实的 8~10 位 QQ 号反而匹配不到。
    if string.find(lower, "%f[%d]%d%d%d%d%d%d") then return true end
    -- 邮箱
    if string.find(lower, "[%w%.%-_]+@[%w%.%-_]+%.%a+") then return true end
    return false
end

local function detectLink(text)
    if string.find(text, "http://") or string.find(text, "https://") then return true end
    if string.find(text, "www%.") then return true end
    if string.find(text, "%.com") or string.find(text, "%.cn") or string.find(text, "%.net") then return true end
    if string.find(text, "%.cc") or string.find(text, "%.top") or string.find(text, "%.xyz") then return true end
    if string.find(text, "%.vip") or string.find(text, "%.shop") or string.find(text, "%.info") then return true end
    return false
end

-- UTF-8 首字节判长：>= 0xF0 四字节、>= 0xE0 三字节、>= 0xC0 两字节、其余一字节。
local function utf8CharLen(byte)
    if byte >= 0xF0 then return 4 end
    if byte >= 0xE0 then return 3 end
    if byte >= 0xC0 then return 2 end
    return 1
end

-- 按 UTF-8 切分字符：逐段取字符，非法字节各自成一个元素。
function ScoreEngine.SplitChars(text)
    local out = {}
    if type(text) ~= "string" then return out end
    local i = 1
    local len = #text
    while i <= len do
        local charLen = utf8CharLen(string.byte(text, i))
        out[#out + 1] = string.sub(text, i, i + charLen - 1)
        i = i + charLen
    end
    return out
end

-- 字符级 Levenshtein 归一化相似度：1 - 编辑距离 / 较长长度。
-- 长度差超过 25% 直接判 0；编辑距离用两行滚动数组计算，空间 O(min)。
function ScoreEngine.Similarity(a, b)
    local lenA = #a
    local lenB = #b
    local maxLen = lenA > lenB and lenA or lenB
    if maxLen == 0 then return 1 end
    if math.abs(lenA - lenB) / maxLen > 0.25 then return 0 end
    -- 令 b 是较短的一侧，滚动数组按 b 的长度开
    if lenB > lenA then
        a, b = b, a
        lenA, lenB = lenB, lenA
    end
    local prev, cur = {}, {}
    for j = 0, lenB do prev[j] = j end
    for i = 1, lenA do
        cur[0] = i
        for j = 1, lenB do
            local cost = 0
            if a[i] ~= b[j] then cost = 1 end
            local best = prev[j] + 1          -- 删除
            local inserted = cur[j - 1] + 1   -- 插入
            if inserted < best then best = inserted end
            local replaced = prev[j - 1] + cost -- 替换
            if replaced < best then best = replaced end
            cur[j] = best
        end
        prev, cur = cur, prev
    end
    return 1 - prev[lenB] / maxLen
end

-- 统计 UTF-8 字符数（汉字按 3 字节计 1 个字符）
local function countChars(text)
    if type(text) ~= "string" then return 0 end
    local count = 0
    local i = 1
    local len = #text
    while i <= len do
        count = count + 1
        i = i + utf8CharLen(string.byte(text, i))
    end
    return count
end

-- 同一字符连续出现 5 次以上，或短消息乱码
local function detectGarbage(text)
    local runChar, runLen = nil, 0
    local i = 1
    local len = #text
    while i <= len do
        local charLen = utf8CharLen(string.byte(text, i))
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
    -- 乱码短消息：只有「不含汉字」且「字母数字混杂」或「较长的小写字母串」才算乱码。
    -- 注意不能仅用「长度 <= 3」判断——"代练"、"好的"、"消息1" 都是正常中文短消息。
    -- 纯小写分支要求至少 4 个字符：否则 "ok"、"hi"、"gg"、"lol" 这类普通英文词
    -- 也会被判成乱码，攒够 5 条就会误伤正常玩家。
    local charCount = countChars(text)
    if charCount >= 2 and charCount <= 6 and not string.find(text, "[\128-\255]") then
        local hasLetter = string.find(text, "%a") ~= nil
        local hasDigit = string.find(text, "%d") ~= nil
        if hasLetter and hasDigit then
            return true                      -- 如 "a1b2c3"
        end
        if charCount >= 4 and hasLetter and string.find(text, "%l") and not string.find(text, "%u") then
            return true                      -- 如 "asdfgh"
        end
    end
    return false
end

-- 变体检测：在该玩家最近的文本里找出与本条消息字符级最相似的一条。
-- 命中意味着「同一条话的不同写法」，只加评分、不硬拦。
-- 候选范围：该玩家最近 VARIANT_COMPARE_LIMIT 条文本，且仍在 10 分钟重复窗口内。
-- 两侧文本都先归一化（删空白、转小写），因此空白与大小写差异不算「不同字」。
local function findVariant(entry, normalized, now)
    local chars = ScoreEngine.SplitChars(normalized)
    local charCount = #chars
    if charCount < VARIANT_MIN_LENGTH or charCount > VARIANT_MAX_LENGTH then
        return nil
    end

    -- 一次遍历挑出 last 最大的几条候选，按 last 从大到小排列（不排序整个列表）
    local top = {}
    for key, candidate in pairs(entry.recentTexts) do
        if key ~= normalized and type(candidate) == "table" and candidate.last
            and (now - candidate.last) <= REPEAT_WINDOW then
            local position = #top + 1
            for i = 1, #top do
                if candidate.last > top[i].last then
                    position = i
                    break
                end
            end
            if position <= VARIANT_COMPARE_LIMIT then
                table.insert(top, position, { text = key, last = candidate.last, info = candidate })
                if #top > VARIANT_COMPARE_LIMIT then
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
        if candidateCount >= VARIANT_MIN_LENGTH and candidateCount <= VARIANT_MAX_LENGTH then
            -- Similarity 内部已按「字符数差超过 25%」预筛为 0，这里不必再筛一次
            local score = ScoreEngine.Similarity(chars, candidateChars)
            if score > bestScore then
                bestScore = score
                bestInfo = top[i].info
            end
        end
    end

    if bestScore >= VARIANT_THRESHOLD then
        return bestInfo, bestScore
    end
    return nil, bestScore
end

function ScoreEngine.DecayedScore(engine, entry, now)
    if type(entry) ~= "table" then
        return 0
    end
    local score = entry.score or 0
    local updated = entry.updated or 0
    if score <= 0 then
        return 0
    end
    local elapsed = now - updated
    if elapsed < 0 then
        -- 时间倒退只可能来自客户端重启（GetTime 归零）或系统时钟回拨。
        -- 此时存档里的分值已经无法按真实经过时间折算，按「早已过期」处理。
        return 0
    end
    if elapsed == 0 then
        return score
    end
    local halfLife = math.max((engine.config or {}).halfLifeMinutes or 10, 0.01) * 60
    return score * (0.5 ^ (elapsed / halfLife))
end

function ScoreEngine.Evaluate(engine, entry, message, now)
    if engine.config == nil then
        engine.config = copyConfig(nil)
    end
    if type(entry) ~= "table" then
        entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
    end
    entry.recentTexts = entry.recentTexts or {}
    entry.recentTimes = entry.recentTimes or {}
    entry.reasons = entry.reasons or {}

    -- 存档里的 recentTexts 可能是旧版本的扁平结构（{ [text] = count }）。
    -- 遇到非表值就当作一条新的记录重建，避免 info.count 取值报错。
    for key, value in pairs(entry.recentTexts) do
        if type(value) ~= "table" then
            entry.recentTexts[key] = { count = value, last = entry.updated or now }
        end
    end

    local text = type(message) == "table" and message.text or ""
    local normalized = normalizeText(text)

    -- 1) 先把旧分值衰减到当前时刻
    local score = ScoreEngine.DecayedScore(engine, entry, now)

    -- 2) 清理过期窗口，只保留 FLOOD_WINDOW 秒内的消息时间戳
    local keptTimes = {}
    for i = 1, #entry.recentTimes do
        if now - entry.recentTimes[i] <= FLOOD_WINDOW then
            keptTimes[#keptTimes + 1] = entry.recentTimes[i]
        end
    end
    entry.recentTimes = keptTimes
    entry.recentTimes[#entry.recentTimes + 1] = now

    -- 3) 计算各类信号
    local signals = {}
    local function addSignal(kind, points)
        if points > 0 then
            signals[#signals + 1] = { kind = kind, points = points }
        end
    end

    -- 重复内容：仅当该文本在 10 分钟窗口内出现过才算重复。
    -- recentTexts[文本] = { count = 出现次数, last = 最近一次出现的时间戳 }
    local info = entry.recentTexts[normalized]
    if info and (now - info.last) <= REPEAT_WINDOW then
        local count = info.count + 1
        addSignal("repeatContent", diminishingPoints(count))
        info.count = count
        info.last = now
    else
        -- 新文本：先看它是不是已有文本的「变体」（同一条话的不同写法）。
        -- 命中就并入被匹配文本的计数，不再单独插一条——否则每个变体都从第 2 次算起，
        -- 递减加分永远停在 +2。变体只加评分，不改变拦截原因的优先级。
        local variantInfo = findVariant(entry, normalized, now)
        if variantInfo then
            local count = variantInfo.count + 1
            addSignal("variantContent", diminishingPoints(count))
            variantInfo.count = count
            variantInfo.last = now
        else
            entry.recentTexts[normalized] = { count = 1, last = now }
        end
    end

    -- 刷屏速率：窗口内消息数超出上限后开始计分。
    -- 溢出 1 条时是「第 2 次」触发（对应递减表的 +2），所以传入 overflow + 1。
    if #entry.recentTimes > FLOOD_LIMIT then
        addSignal("floodRate", diminishingPoints(#entry.recentTimes - FLOOD_LIMIT + 1))
    end

    if detectContact(text) then
        addSignal("contact", 5)
    end

    if detectLink(text) then
        addSignal("link", 3)
    end

    if detectGarbage(text) then
        addSignal("garbage", 2)
    end

    -- 关键词分由调用方按词的动作算好：block 词 1 分、score 词按权重，同条消息只计一次。
    local keywordPoints = message and message.keywordPoints or 0
    if keywordPoints > 0 then
        addSignal("keyword", keywordPoints)
    end

    -- 4) 单条消息合计封顶 5 分。
    -- signals 里保留每个信号的「名义分值」（与规格表一致），
    -- 只有实际计入分值的合计被压缩到 5 分——否则过滤信息 tab 会显示
    -- 「垃圾联系方式 3.57 分」这种与规格表对不上的小数。
    local nominal = 0
    for i = 1, #signals do
        nominal = nominal + signals[i].points
    end
    local capped = nominal > MAX_SINGLE_MESSAGE_POINTS
    local applied = capped and MAX_SINGLE_MESSAGE_POINTS or nominal
    local total = applied

    score = score + total
    if score > MAX_SCORE then
        score = MAX_SCORE
    end

    -- 5) 记住的最近文本数量有上限：超出时淘汰最久未出现的一条
    local textCount = 0
    for _ in pairs(entry.recentTexts) do
        textCount = textCount + 1
    end
    if textCount > REPEAT_TEXT_LIMIT then
        local oldest = nil
        local oldestTime = nil
        for key, value in pairs(entry.recentTexts) do
            if oldestTime == nil or value.last < oldestTime then
                oldestTime = value.last
                oldest = key
            end
        end
        if oldest then
            entry.recentTexts[oldest] = nil
        end
    end

    -- 6) 记录触发过的原因
    for i = 1, #signals do
        entry.reasons[signals[i].kind] = true
    end

    entry.score = score
    entry.updated = now

    return {
        score = score,
        blocked = score >= engine.config.threshold,
        signals = signals,
        applied = applied,     -- 本条实际计入的分值（已封顶）
        capped = capped,       -- 是否因单条封顶而被压缩
        entry = entry,         -- 就地更新后的评分记录（调用方可取用）
    }
end

local _, addonNS = ...
if addonNS then
    addonNS.ScoreEngine = M
end

return M
