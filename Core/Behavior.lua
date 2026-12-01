-- 行为状态：同玩家最小间隔、消息节奏采样、文本精简。
-- 纯逻辑：时间由调用方传入，不读时钟、不读存档、不调用游戏 API，
-- 因此可以像 Core/ScoreEngine.lua 一样离线跑断言。
-- 状态只存在于内存（会话级），不写存档——
-- 理由见 docs/superpowers/specs/2026-12-01-interval-periodic-condense-design.md 第 4 节。
local M = {}

local Behavior = M

-- 每个玩家最后一次被「放行」的时刻（单调浮点时钟）。
local lastAccepted = {}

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
    lastAccepted[senderKey] = now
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

-- 相对偏差：|a-b| / b
local function deviation(a, b)
    if b <= 0 then
        return math.huge
    end
    return math.abs(a - b) / b
end

-- 采样并判断当前是否处于稳定周期。
-- 返回 true 表示节奏稳定（连续三个间隔彼此相近，且都不短于 3 秒）。
function Behavior.Sample(now, senderKey, channelKey)
    local key = senderKey .. "\0" .. channelKey
    local times = samples[key]
    if not times then
        times = {}
        samples[key] = times
    end

    -- 丢掉窗口外的样本
    local kept = {}
    for i = 1, #times do
        if now - times[i] <= SAMPLE_WINDOW then
            kept[#kept + 1] = times[i]
        end
    end
    times = kept
    times[#times + 1] = now
    -- 只保留最近 SAMPLE_LIMIT 个样本
    while #times > SAMPLE_LIMIT do
        table.remove(times, 1)
    end
    samples[key] = times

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

-- 清空全部行为状态（客户端重启即自然清空；供测试与将来的手动重置使用）。
function Behavior.Reset()
    lastAccepted = {}
    samples = {}
end

local _, addonNS = ...
if addonNS then
    addonNS.Behavior = M
end

return M
