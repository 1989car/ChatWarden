-- 覆盖 API/PipelineWatchdog.lua：失联判定阈值、锁定/重注册/升级/恢复状态机。
-- 状态机用 _inject + ns.ChatHook 桩 + 显式时钟驱动，不依赖任何游戏 API。
-- 时钟基准注意：_tick 的 now 由测试显式给出；每次 tick 前都要把事件心跳
-- _inject 到 now 附近——失联的前提是「事件仍在到」，冻结的事件戳超过
-- EVENT_ACTIVE_WINDOW 后会被判成「没有事件流」而不是失联。
local H = require("tests.harness")

local ns = {}
ns.ChatHook = {
    lastInvocation = 0,
    LastInvocationAt = function() return ns.ChatHook.lastInvocation end,
    disableCalls = 0,
    enableCalls = 0,
    Disable = function() ns.ChatHook.disableCalls = ns.ChatHook.disableCalls + 1 end,
    Enable = function() ns.ChatHook.enableCalls = ns.ChatHook.enableCalls + 1 end,
}
-- Locale.lua 没有 return，靠内部把表挂到 ns 上
local chunk = assert(loadfile("API/Locale.lua"))
chunk("ChatWarden", ns)

local Watchdog = H.loadModuleWithNS("API/PipelineWatchdog.lua", ns)

local prints = {}

-- 复位状态机与打印缓冲，并摆好失联场景：
-- 回调停在 processedAgo 秒前，事件心跳落在 now - eventAge 秒。
local function reset(processedAgo, now, eventAge)
    Watchdog._reset()
    prints = {}
    ns.ChatHook.lastInvocation = now - processedAgo
    Watchdog._inject(nil, nil)
    Watchdog._inject(function(text) prints[#prints + 1] = text end, now - eventAge)
end

-- ---------- Evaluate 纯判定 ----------

local function testEvaluateHealthy()
    -- 事件 10 秒前到，回调 11 秒前处理过：差距 1 秒，健康
    H.assertFalse(Watchdog.Evaluate(1000, 990, 989), "事件与回调几乎同步时应判定健康")
end

local function testEvaluateStalled()
    -- 事件 10 秒前还在到，回调停留在 200 秒前：失联
    H.assertTrue(Watchdog.Evaluate(1000, 990, 800), "事件在到而回调长期不来应判定失联")
end

local function testEvaluateQuietChat()
    -- 最近 300 秒没有任何事件：无法判定（比如无人说话的野外），不算失联
    H.assertFalse(Watchdog.Evaluate(1000, 700, 100), "事件流停止时不应误报失联")
end

local function testEvaluateTransientLockdown()
    -- 过图锁定只持续几秒：差距不足阈值，不报
    H.assertFalse(Watchdog.Evaluate(1000, 990, 880), "短暂锁定（差距 110 秒）不应报警")
end

local function testEvaluateNilStamps()
    H.assertFalse(Watchdog.Evaluate(1000, nil, 900), "没有事件时间戳时不判定")
    H.assertFalse(Watchdog.Evaluate(1000, 990, nil), "没有回调时间戳时不判定")
end

-- ---------- 状态机：锁定卡死分支 ----------

local function testLockdownAnnouncesReloadAdvice()
    reset(200, 1000, 10)
    local action = Watchdog._tick(1000, true)
    H.assertEqual(action, "lockdown", "锁定失联首次巡检应进入 lockdown 分支")
    H.assertEqual(#prints, 1, "首次锁定应打印一条提示")
    H.assertContains(prints[1], "/reload", "锁定提示应给出 /reload 自救方法")
    H.assertContains(prints[1], "190", "锁定提示应带失联时长")
    H.assertEqual(Watchdog.GetStats().incidents, 1, "进入失联分支应计一次事故")
end

local function testLockdownRemindsOnInterval()
    reset(200, 1000, 10)
    Watchdog._tick(1000, true)
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1100 - 10)
    local action = Watchdog._tick(1100, true)
    H.assertEqual(action, "none", "重播间隔内不应重复打印")
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1600 - 10)
    local action2 = Watchdog._tick(1600, true)
    H.assertEqual(action2, "remind", "超过重播间隔应再次提醒")
    H.assertEqual(#prints, 2, "提醒后共两条提示")
    H.assertContains(prints[2], "仍被客户端锁定", "重播应说明锁定仍在持续")
end

local function testRecoveryAfterLockdown()
    reset(200, 1000, 10)
    Watchdog._tick(1000, true)
    -- 回调恢复：处理时间戳跟上事件
    ns.ChatHook.lastInvocation = 991
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1004)
    local action = Watchdog._tick(1005, false)
    H.assertEqual(action, "recover", "回调恢复后应走 recover 分支")
    H.assertContains(prints[#prints], "已恢复", "恢复应打印确认")
    H.assertEqual(Watchdog.GetStats().incidents, 1, "恢复不改变事故计数")
    H.assertContains(Watchdog.Describe(), "正常", "恢复后状态应回到正常")
end

-- ---------- 状态机：注册丢失分支 ----------

local function testReregisterBranch()
    reset(200, 1000, 10)
    local action = Watchdog._tick(1000, false)
    H.assertEqual(action, "rereg", "非锁定失联应先自动重注册")
    H.assertEqual(ns.ChatHook.disableCalls, 1, "重注册应先 Disable")
    H.assertEqual(ns.ChatHook.enableCalls, 1, "重注册应再 Enable")
    H.assertEqual(Watchdog.GetStats().reregisters, 1, "重注册应计数")
    H.assertEqual(#prints, 1, "重注册应打印一条说明")
    H.assertContains(prints[1], "重新注册", "重注册应打印说明")
end

local function testEscalateWhenReregFails()
    reset(200, 1000, 10)
    Watchdog._tick(1000, false)
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1100 - 10)
    local action = Watchdog._tick(1100, false)
    H.assertEqual(action, "none", "升级截止前不应升级")
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1150 - 10)
    local action2 = Watchdog._tick(1150, false)
    H.assertEqual(action2, "escalate", "重注册后仍失联应升级提示")
    H.assertContains(prints[#prints], "reload", "升级提示应建议 /reload")
end

local function testLockdownOverridesReregState()
    reset(200, 1000, 10)
    Watchdog._tick(1000, false) -- 先进入 rereg
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1100 - 10)
    local action = Watchdog._tick(1100, true) -- 锁定变为真
    H.assertEqual(action, "lockdown", "失联原因变为锁定时应转入锁定分支")
    H.assertContains(prints[#prints], "锁定", "应打印锁定提示而非继续等升级")
    H.assertEqual(Watchdog.GetStats().incidents, 1, "同一场失联的原因切换不计新事故")
end

-- ---------- Describe（/cwz 状态行）----------
-- Describe 内部用 behaviorNow()（离线即 os.time），场景时间戳用同一基准。

local function testDescribeHealthy()
    reset(1, os.time(), 2)
    H.assertContains(Watchdog.Describe(), "正常", "健康时应显示「正常」")
end

local function testDescribeLockdown()
    reset(200, os.time(), 5)
    Watchdog._tick(os.time(), true)
    H.assertContains(Watchdog.Describe(), "锁定", "锁定失联时状态应显示锁定")
end

local function testDescribeEscalated()
    reset(200, os.time(), 5)
    Watchdog._tick(os.time(), false)
    Watchdog._inject(function(text) prints[#prints + 1] = text end, os.time() + 140)
    Watchdog._tick(os.time() + 150, false)
    H.assertContains(Watchdog.Describe(), "重注册无效", "升级后状态应说明重注册无效")
end

-- ---------- 环境守卫 ----------

local function testStartOffline()
    -- 本地解释器没有 CreateFrame / C_Timer：Start 应安静拒绝，不报错
    H.assertFalse(Watchdog.Start(), "离线环境 Start 应返回 false")
    H.assertFalse(Watchdog.IsRunning(), "离线环境不应进入运行态")
end

local function testStopTogglesRunning()
    -- Stop 在未运行时调用应无副作用
    Watchdog.Stop()
    H.assertFalse(Watchdog.IsRunning(), "Stop 后应不在运行态")
end

-- ---------- 宽限期 ----------

local function testGraceSuppressesStartupFalseAlarm()
    -- 模拟刚 Start（graceUntil = now + 120）后 30 秒内没有任何消息：
    -- 回调时间戳还是 0（登录后没人说过话），不能把「尚无消息」当失联
    Watchdog._reset()
    ns.ChatHook.lastInvocation = 0
    Watchdog._inject(nil, 1000) -- Start 时的事件戳 ≈ 1000，宽限到 1120
    Watchdog._setGrace(1000 + 120)
    local action = Watchdog._tick(1030, false)
    H.assertEqual(action, "none", "宽限期内不应判定失联")
    H.assertEqual(Watchdog.GetStats().incidents, 0, "宽限期内不应计事故")
end

local function testGraceExpiresIntoNormalDetection()
    -- 宽限期过后：仍无消息 → 事件窗过期，判健康；消息在到而回调不来 → 照常报警
    Watchdog._reset()
    ns.ChatHook.lastInvocation = 0
    Watchdog._inject(nil, 1000)
    Watchdog._setGrace(1000 + 120)
    H.assertEqual(Watchdog._tick(1180, false), "none", "宽限期刚过、事件已停时不应报警")
    Watchdog._inject(function(text) prints[#prints + 1] = text end, 1180 - 10)
    H.assertEqual(Watchdog._tick(1185, false), "rereg", "宽限期后事件在到而回调不来应照常报警")
end

local function testDescribeDuringGrace()
    -- 宽限期内 Describe 应回「正常」而不是失联
    Watchdog._reset()
    ns.ChatHook.lastInvocation = 0
    Watchdog._inject(nil, os.time())
    Watchdog._setGrace(os.time() + 120)
    H.assertContains(Watchdog.Describe(), "正常", "宽限期内状态应显示正常")
end

testEvaluateHealthy()
testEvaluateStalled()
testEvaluateQuietChat()
testEvaluateTransientLockdown()
testEvaluateNilStamps()
testLockdownAnnouncesReloadAdvice()
testLockdownRemindsOnInterval()
testRecoveryAfterLockdown()
testReregisterBranch()
testEscalateWhenReregFails()
testLockdownOverridesReregState()
testDescribeHealthy()
testDescribeLockdown()
testDescribeEscalated()
testStartOffline()
testStopTogglesRunning()
testGraceSuppressesStartupFalseAlarm()
testGraceExpiresIntoNormalDetection()
testDescribeDuringGrace()

print("PASS: test_watchdog")
