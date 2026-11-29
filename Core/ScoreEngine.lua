-- 评分引擎：信号检测、累加、衰减与阈值判定。纯逻辑，时间由参数传入。
local M = {}

local ScoreEngine = M

ScoreEngine.NORMALIZE_SIGNALS = {
    repeatContent = "重复内容",
    floodRate = "刷屏速率",
    contact = "垃圾联系方式",
    link = "链接",
    garbage = "无意义字符",
    keyword = "关键词命中",
}

local MAX_SCORE = 100
local MAX_SINGLE_MESSAGE_POINTS = 5
local REPEAT_WINDOW = 600          -- 10 分钟
local FLOOD_WINDOW = 10            -- 10 秒
local FLOOD_LIMIT = 5              -- 窗口内超过 5 条开始计分
local REPEAT_TEXT_LIMIT = 10       -- 每个玩家最多记住 10 条最近文本

local function copyConfig(config)
    local out = { threshold = 10, halfLifeMinutes = 10, keywordCountsAsScore = true }
    if type(config) == "table" then
        if type(config.threshold) == "number" then out.threshold = config.threshold end
        if type(config.halfLifeMinutes) == "number" then out.halfLifeMinutes = config.halfLifeMinutes end
        if config.keywordCountsAsScore ~= nil then out.keywordCountsAsScore = config.keywordCountsAsScore and true or false end
    end
    return out
end

function ScoreEngine.New()
    return { config = copyConfig(nil) }
end

function ScoreEngine.SetConfig(engine, config)
    engine.config = copyConfig(config)
end

-- 归一化文本用于重复检测：去掉首尾空白、压缩连续空白、转小写
local function normalizeText(text)
    if type(text) ~= "string" then
        return ""
    end
    local lowered = string.lower(text)
    local trimmed = string.gsub(lowered, "^%s*(.-)%s*$", "%1")
    local collapsed = string.gsub(trimmed, "%s+", " ")
    return collapsed
end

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
    -- 手机号：1 开头共 11 位
    if string.find(lower, "%f[%d]1[3-9]%d%d%d%d%d%d%d%d%d%f[%D]") then return true end
    -- 纯长数字串（6 位以上）
    if string.find(lower, "%f[%d]%d%d%d%d%d%d%f[%D]") then return true end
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

-- 统计 UTF-8 字符数（汉字按 3 字节计 1 个字符）
local function countChars(text)
    local count = 0
    local i = 1
    local len = #text
    while i <= len do
        local b = string.byte(text, i)
        local charLen = 1
        if b >= 0xF0 then charLen = 4 elseif b >= 0xE0 then charLen = 3 elseif b >= 0xC0 then charLen = 2 end
        count = count + 1
        i = i + charLen
    end
    return count
end

-- 同一字符连续出现 5 次以上，或短消息乱码
local function detectGarbage(text)
    local runChar, runLen = nil, 0
    local i = 1
    local len = #text
    while i <= len do
        local b = string.byte(text, i)
        local charLen = 1
        if b >= 0xF0 then charLen = 4 elseif b >= 0xE0 then charLen = 3 elseif b >= 0xC0 then charLen = 2 end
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
    -- 乱码短消息：只有「不含汉字」且「字母数字混杂」或「全小写字母」才算乱码。
    -- 注意不能仅用「长度 <= 3」判断——"代练"、"好的"、"消息1" 都是正常中文短消息。
    local charCount = countChars(text)
    if charCount >= 2 and charCount <= 6 and not string.find(text, "[\128-\255]") then
        local hasLetter = string.find(text, "%a") ~= nil
        local hasDigit = string.find(text, "%d") ~= nil
        if hasLetter and hasDigit then
            return true                      -- 如 "a1b2c3"
        end
        if hasLetter and string.find(text, "%l") and not string.find(text, "%u") then
            return true                      -- 如 "asdfgh"
        end
    end
    return false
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
    if elapsed <= 0 then
        return score
    end
    local halfLife = math.max(engine.config.halfLifeMinutes, 0.01) * 60
    return score * (0.5 ^ (elapsed / halfLife))
end

function ScoreEngine.Evaluate(engine, entry, message, now)
    if type(entry) ~= "table" then
        entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
    end
    entry.recentTexts = entry.recentTexts or {}
    entry.recentTimes = entry.recentTimes or {}
    entry.reasons = entry.reasons or {}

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
        entry.recentTexts[normalized] = { count = 1, last = now }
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

    if message and message.keywordHit and engine.config.keywordCountsAsScore then
        addSignal("keyword", 1)
    end

    -- 4) 单条消息合计封顶 5 分
    local total = 0
    for i = 1, #signals do
        total = total + signals[i].points
    end
    if total > MAX_SINGLE_MESSAGE_POINTS then
        local scale = MAX_SINGLE_MESSAGE_POINTS / total
        for i = 1, #signals do
            signals[i].points = signals[i].points * scale
        end
        total = MAX_SINGLE_MESSAGE_POINTS
    end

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
    }
end

local _, addonNS = ...
if addonNS then
    addonNS.ScoreEngine = M
end

return M
