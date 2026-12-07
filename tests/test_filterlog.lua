-- 覆盖 API/FilterLog.lua：判定回调注册与分发容错。
local H = require("tests.harness")

-- FilterLog 只依赖 Locale（用于打印回调错误）
local function loadFilterLog()
    local ns = {
        Locale = { PLUGIN_ERROR = "错误：%s" },
    }
    local FilterLog = H.loadModuleWithNS("API/FilterLog.lua", ns)
    return FilterLog, ns
end

local function testNotifyCallsEveryCallback()
    local FilterLog = loadFilterLog()
    local seen = {}
    FilterLog.OnDecision(function(decision) seen[#seen + 1] = "a:" .. decision.senderKey end)
    FilterLog.OnDecision(function(decision) seen[#seen + 1] = "b:" .. decision.senderKey end)
    FilterLog.Notify({ senderKey = "name:张三-甲" })
    H.assertEqual(seen[1], "a:name:张三-甲", "第一个回调应收到判定")
    H.assertEqual(seen[2], "b:name:张三-甲", "第二个回调也应收到判定")
end

local function testNotifySurvivesCallbackError()
    local FilterLog = loadFilterLog()
    local reached = false
    FilterLog.OnDecision(function() error("回调内部炸了") end)
    FilterLog.OnDecision(function() reached = true end)
    -- 屏蔽 Notify 内部对出错回调的 print，避免污染测试输出
    local realPrint = print
    print = function() end
    FilterLog.Notify({ senderKey = "name:李四-甲" })
    print = realPrint
    H.assertTrue(reached, "单个回调抛错不应打断后续监听者")
end

testNotifyCallsEveryCallback()
testNotifySurvivesCallbackError()

print("PASS: test_filterlog")
