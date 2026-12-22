-- 行为状态：同玩家最小间隔、消息节奏采样、重复文本压缩。
-- 纯逻辑：时间由调用方传入，不读时钟、不读存档、不调用游戏 API，
-- 因此可以像 Core/ScoreEngine.lua 一样离线跑断言。
-- 状态只存在于内存（会话级），不写存档——
-- 理由：跨会话累积的行为节奏没有参考价值，写进存档只会污染存档形态。
local M = {}

local Behavior = M

-- 被追踪的条目上限：长时间挂机时，按玩家记的间隔状态与按 (玩家, 频道) 分的样本
-- 都会无限增长。超过上限就丢掉最久没有活动的那些条目——被丢掉的人相当于
-- 「新来的」，下次发言重新计时，不会误伤任何人。
local MAX_TRACKED_PLAYERS = 256
local MAX_SAMPLE_GROUPS = 1024

-- 丢掉最久没有活动的一批条目，直到数量回到上限以内。
-- newestOf 返回条目的最后活动时间。返回处理后的条目数。
local function evictOldest(store, limit, newestOf)
    local count = 0
    for _ in pairs(store) do
        count = count + 1
    end
    -- 没超上限就什么都不用做。这条路径每条消息都会走，
    -- 先数个数再决定要不要建排序表，避免白建一张表再丢掉。
    if count <= limit then
        return count
    end
    local entries = {}
    for key, value in pairs(store) do
        entries[#entries + 1] = { key = key, newest = newestOf(value) }
    end
    table.sort(entries, function(a, b) return a.newest < b.newest end)
    for i = 1, count - limit do
        store[entries[i].key] = nil
    end
    return limit
end

-- 每个玩家最后一次被「放行」的时刻（单调浮点时钟）。
local lastAccepted = {}
local lastAcceptedCount = 0

-- 该玩家是否触发了最小间隔。
-- minInterval <= 0 表示关闭该规则；没有历史记录时不触发。
function Behavior.CheckInterval(now, senderKey, minInterval)
    if type(minInterval) ~= "number" or minInterval <= 0 then
        return false
    end
    local last = lastAccepted[senderKey]
    if last == nil then
        return false
    end
    return (now - last) < minInterval
end

-- 记录一次放行，作为该玩家间隔计时的起点。
-- 被拦下的消息不应调用它：被拒绝的消息不消耗配额。
function Behavior.MarkAccepted(now, senderKey)
    if lastAccepted[senderKey] == nil then
        lastAcceptedCount = lastAcceptedCount + 1
    end
    lastAccepted[senderKey] = now
    if lastAcceptedCount > MAX_TRACKED_PLAYERS then
        -- 一次淘汰一批，避免每条消息都扫一遍全部条目
        lastAcceptedCount = evictOldest(lastAccepted, MAX_TRACKED_PLAYERS * 3 / 4,
            function(value) return value end)
    end
end

-- 样本窗口（秒）：超过窗口的样本直接丢弃
local SAMPLE_WINDOW = 300
-- 每组最多保留的样本数
local SAMPLE_LIMIT = 6
-- 间隔下限（秒）：小于它算「连发」，交给 ScoreEngine 的 floodRate 处理
local SAMPLE_MIN_INTERVAL = 3
-- 相邻间隔的相对偏差上限，与 Acamar 的 deviation_threshold 一致
local DEVIATION_LIMIT = 0.25

-- 每个 (玩家, 频道) 的最近消息时间戳
local samples = {}
local sampleGroupCount = 0

-- 相对偏差：|a-b| / b
local function deviation(a, b)
    if b <= 0 then
        return math.huge
    end
    return math.abs(a - b) / b
end

-- 采样并判断当前是否处于稳定周期。
-- 返回 true 表示节奏稳定（连续三个间隔彼此相近，且都不短于 3 秒）。
-- 采样键的上一份结果：连续消息通常来自同一个玩家和频道，记住上一次的拼接结果即可。
local lastSampleSender = nil
local lastSampleChannel = nil
local lastSampleKey = nil

function Behavior.Sample(now, senderKey, channelKey)
    -- 采样键：同一个玩家在同一个频道的连续消息，键是不变的。
    -- 用上一次的结果做记忆，省掉每条消息一次的字符串拼接。
    if senderKey ~= lastSampleSender or channelKey ~= lastSampleChannel then
        lastSampleSender = senderKey
        lastSampleChannel = channelKey
        lastSampleKey = senderKey .. "\0" .. channelKey
    end
    local key = lastSampleKey
    local times = samples[key]
    if not times then
        times = {}
        samples[key] = times
        sampleGroupCount = sampleGroupCount + 1
    end

    -- 丢掉窗口外的样本（原地压缩，不新建表）
    local count = #times
    local kept = 0
    for i = 1, count do
        local sampled = times[i]
        if now - sampled <= SAMPLE_WINDOW then
            kept = kept + 1
            times[kept] = sampled
        end
    end
    for i = kept + 1, count do
        times[i] = nil
    end
    kept = kept + 1
    times[kept] = now
    -- 只保留最近 SAMPLE_LIMIT 个样本
    while kept > SAMPLE_LIMIT do
        table.remove(times, 1)
        kept = kept - 1
    end

    if sampleGroupCount > MAX_SAMPLE_GROUPS then
        sampleGroupCount = evictOldest(samples, MAX_SAMPLE_GROUPS * 3 / 4,
            function(list) return list[#list] or 0 end)
    end

    -- 需要 5 个样本，也就是 4 个间隔
    if #times < 5 then
        return false
    end

    local d1 = times[2] - times[1]
    local d2 = times[3] - times[2]
    local d3 = times[4] - times[3]
    local d4 = times[5] - times[4]
    if d1 < SAMPLE_MIN_INTERVAL or d2 < SAMPLE_MIN_INTERVAL
        or d3 < SAMPLE_MIN_INTERVAL or d4 < SAMPLE_MIN_INTERVAL then
        return false
    end

    return deviation(d1, d2) <= DEVIATION_LIMIT
        and deviation(d2, d3) <= DEVIATION_LIMIT
        and deviation(d3, d4) <= DEVIATION_LIMIT
end

-- 少于这么多字符不值得压缩。门槛只挡「连重复单元都拼不出来的碎句」，
-- 真正的收益判断收在 ChatHook.BuildTransformedArgs：压缩后不比原文短就不改写。
-- 实测案例（交易频道刷屏）：3 组「[召唤大地公主]」共 24 个字符，
-- 旧的 30 字符门槛把它整条挡在门外，而那次改写本可省掉近一半字节。
local CONDENSE_MIN_LENGTH = 12
-- 候选周期上限：超过这个长度的重复单元不压缩。
-- 真实刷屏常见「短语 + 长填充符」形态，单元可达几十个字符
-- （实例：塑造者之台来个N + 18 个波浪线 = 25 字符），16 挡不住这类消息；
-- 48 已覆盖 255 字节聊天上限内还能完整重复两次的实用单元。
local CONDENSE_MAX_PERIOD = 48
-- 快速否决用：d >= 3 的周期要求 chars[1..3] 在 B(d)+1 处重现，
-- 而 B(d) <= 48 字符 * 4 字节 = 192。
local CONDENSE_PREFIX_LIMIT = CONDENSE_MAX_PERIOD * 4 + 1

-- 按 UTF-8 切分字符（Core 层自带，不依赖 ScoreEngine）
local function utf8Chars(text)
    local chars = {}
    local i = 1
    local n = #text
    while i <= n do
        local b = string.byte(text, i)
        local len = 1
        if b >= 240 then
            len = 4
        elseif b >= 224 then
            len = 3
        elseif b >= 192 then
            len = 2
        end
        chars[#chars + 1] = string.sub(text, i, i + len - 1)
        i = i + len
    end
    return chars
end

-- 把整段重复的文本压成「重复单元 + 次数 + 尾部」。
-- 只处理整段重复：不是整段重复的文本一律不改写。
-- 末组不完整但恰为重复单元的前缀时（分隔符只写在组与组之间、或最后一组
-- 被输入截断，都是这种形态），并进次数后丢弃——留在尾部会把又一份重复
-- 原文原样带进摘要，精简就失去了意义。次数因此按「出现了几组」理解，
-- 末组允许不完整。
-- 不可压缩时返回 nil，否则返回 { head = string, count = number, tail = string }。
--
-- 快速否决（2026-12 语料重放后加入）：本函数挂在放行路径上，
-- 语料里 97% 的消息不是整段重复，却都要为它们构建一次字符数组。
-- 周期 d 的胜出要求 chars[d+1] == chars[1]，于是：
--   * d >= 3 时 chars[1..3] 组成的串必须在 B(d)+1 <= 193 字节处重现；
--   * d = 1/2 时前几个字符必须直接相等（字节比较，等宽字符下与
--     utf8Chars 的字符串比较同义；比较是必要条件，误放行的交给下面的全量扫描）。
-- 三次纯文本 find 与两次子串比较都是 C 实现，绝大多数消息在此被否决，
-- 不再触碰 utf8Chars。判定结果与旧实现逐位一致（语料 + 1.3 万随机用例验证）。
function Behavior.Condense(text)
    if type(text) ~= "string" then
        return nil
    end
    -- 字节数 < 12 必然字符数 < 12：短消息不做任何解码
    if #text < CONDENSE_MIN_LENGTH then
        return nil
    end

    local b1 = string.byte(text, 1)
    local w1 = 1
    if b1 >= 240 then
        w1 = 4
    elseif b1 >= 224 then
        w1 = 3
    elseif b1 >= 192 then
        w1 = 2
    end
    local i2 = 1 + w1
    local b2 = string.byte(text, i2)
    local w2 = 1
    if b2 >= 240 then
        w2 = 4
    elseif b2 >= 224 then
        w2 = 3
    elseif b2 >= 192 then
        w2 = 2
    end
    local prefixWidth = i2 + w2 -- 前 2 个字符的字节宽
    local b3 = string.byte(text, prefixWidth + 1)
    local w3 = 1
    if b3 >= 240 then
        w3 = 4
    elseif b3 >= 224 then
        w3 = 3
    elseif b3 >= 192 then
        w3 = 2
    end
    local unit3Width = prefixWidth + w3 -- 前 3 个字符的字节宽

    local pos = string.find(text, string.sub(text, 1, unit3Width), unit3Width + 1, true)
    if pos == nil or pos > CONDENSE_PREFIX_LIMIT then
        -- d >= 3 已排除；d = 1（chars[2] == chars[1]）与
        -- d = 2（chars[1..2] == chars[3..4]）用字节比较直接检验
        if string.sub(text, 1, w1) ~= string.sub(text, i2, w1 * 2)
            and string.sub(text, 1, prefixWidth) ~= string.sub(text, prefixWidth + 1, prefixWidth * 2) then
            return nil
        end
    end

    local chars = utf8Chars(text)
    local n = #chars
    if n < CONDENSE_MIN_LENGTH then
        return nil
    end

    for d = 1, CONDENSE_MAX_PERIOD do
        local k = math.floor(n / d)
        if k < 2 then
            break
        end
        local repeated = true
        for i = d + 1, k * d do
            if chars[i] ~= chars[i - d] then
                repeated = false
                break
            end
        end
        if repeated then
            local head = {}
            for i = 1, d do
                head[i] = chars[i]
            end
            -- 尾组并算：尾部若恰为单元的前缀（末组被截断、分隔符只写在
            -- 组与组之间，都是这种形态），按「多出一组」计入次数并丢弃
            -- 尾部——留在尾部会把又一份重复原文原样带进摘要。
            local tailStart = k * d + 1
            local extra = 0
            if tailStart <= n then
                extra = 1
                for i = tailStart, n do
                    if chars[i] ~= chars[i - tailStart + 1] then
                        extra = 0
                        break
                    end
                end
            end
            local tail = {}
            if extra == 0 then
                for i = tailStart, n do
                    tail[#tail + 1] = chars[i]
                end
            end
            return {
                head = table.concat(head),
                count = k + extra,
                tail = table.concat(tail),
            }
        end
    end

    return nil
end

-- 清空全部行为状态（客户端重启即自然清空；供测试与将来的手动重置使用）。
-- 采样键记忆化（lastSample*）一并清空：它是 Behavior.Sample 的私有缓存，
-- 不清也能算对（下次比较会重算），但留着就是跨 Reset 的隐藏状态。
function Behavior.Reset()
    lastAccepted = {}
    lastAcceptedCount = 0
    samples = {}
    sampleGroupCount = 0
    lastSampleSender = nil
    lastSampleChannel = nil
    lastSampleKey = nil
end

-- 当前追踪的条目数：玩家间隔状态与 (玩家, 频道) 样本分组。
-- 供测试断言内存占用有界。
function Behavior.TrackedCounts()
    return { players = lastAcceptedCount, groups = sampleGroupCount }
end

local _, addonNS = ...
if addonNS then
    addonNS.Behavior = M
end

return M
