-- 覆盖 API/Lifecycle.lua：启停协调是「过滤器 ⇔ 看门狗 ⇔ 小地图色」不变量的唯一入口。
local H = require("tests.harness")

local db

local function buildNS(opts)
    opts = opts or {}
    db = { settings = { enabled = false } }
    local calls = { enable = 0, disable = 0, wdStart = 0, wdStop = 0, refresh = 0 }
    local ns = {
        Storage = {
            GetDB = function() return db end,
        },
        ChatHook = {
            Enable = function() calls.enable = calls.enable + 1 end,
            Disable = function() calls.disable = calls.disable + 1 end,
        },
        MinimapButton = {
            Refresh = function() calls.refresh = calls.refresh + 1 end,
        },
    }
    if not opts.noWatchdog then
        ns.PipelineWatchdog = {
            Start = function() calls.wdStart = calls.wdStart + 1 end,
            Stop = function() calls.wdStop = calls.wdStop + 1 end,
        }
    end
    return ns, calls
end

local function loadLifecycle(ns)
    return H.loadModuleWithNS("API/Lifecycle.lua", ns)
end

-- 启用：过滤器 + 看门狗 + 小地图刷新全部生效，存档写入 true
local function testEnableAll()
    local ns, calls = buildNS()
    local Lifecycle = loadLifecycle(ns)
    local result = Lifecycle.SetRunning(true)
    H.assertEqual(result, true, "SetRunning 返回最终状态")
    H.assertEqual(db.settings.enabled, true, "存档写入 enabled=true")
    H.assertEqual(calls.enable, 1, "启用时开启过滤器")
    H.assertEqual(calls.wdStart, 1, "启用时启动看门狗")
    H.assertEqual(calls.disable, 0, "启用时不关闭过滤器")
    H.assertEqual(calls.refresh, 1, "同步小地图图标色")
end

-- 停用：过滤器与看门狗同关
local function testDisableAll()
    local ns, calls = buildNS()
    db.settings.enabled = true
    local Lifecycle = loadLifecycle(ns)
    local result = Lifecycle.SetRunning(false)
    H.assertEqual(result, false, "SetRunning 返回最终状态")
    H.assertEqual(db.settings.enabled, false, "存档写入 enabled=false")
    H.assertEqual(calls.disable, 1, "停用时关闭过滤器")
    H.assertEqual(calls.wdStop, 1, "停用时停止看门狗")
    H.assertEqual(calls.enable, 0, "停用时不开过滤器")
end

-- 缺失模块的守卫：离线测试 / 早于 Init 的调用不炸
local function testGuards()
    local ns = buildNS({ noWatchdog = true })
    ns.MinimapButton = nil
    local Lifecycle = loadLifecycle(ns)
    H.assertTrue(Lifecycle.SetRunning(true), "缺看门狗与小地图时不报错")
    H.assertEqual(db.settings.enabled, true, "存档仍正确写入")
end

-- 引导幂等：存档已是 true 时仍要真正 Enable（过滤器尚未启动）
local function testBootstrapIdempotent()
    local ns, calls = buildNS()
    db.settings.enabled = true
    local Lifecycle = loadLifecycle(ns)
    Lifecycle.SetRunning(true)
    H.assertEqual(calls.enable, 1, "引导期即使存档已是 true 也要真正启用")
end

testEnableAll()
testDisableAll()
testGuards()
testBootstrapIdempotent()

print("PASS: test_lifecycle")
