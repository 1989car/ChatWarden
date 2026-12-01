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

-- 清空全部行为状态（客户端重启即自然清空；供测试与将来的手动重置使用）。
function Behavior.Reset()
    lastAccepted = {}
end

local _, addonNS = ...
if addonNS then
    addonNS.Behavior = M
end

return M
