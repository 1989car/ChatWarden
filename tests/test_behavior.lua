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
