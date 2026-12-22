-- 覆盖 API/SettingsPanel.lua 里可脱游戏运行的纯逻辑：半衰期显示格式化。
-- 滑块与 /cwz status 共用 FormatHalfLifeText：整小时以小时计，其余分钟。
local H = require("tests.harness")

local ns = {}
-- Locale.lua 没有 return，靠内部把表挂到 ns 上
local chunk = assert(loadfile("API/Locale.lua"))
chunk("ChatWarden", ns)
-- ChannelDefault 走 Storage.CopyDefaults：把 Storage 一起挂进 ns
ns.Storage = H.loadModule("Core/Storage.lua")
-- 半衰期档位/显示已外迁到 Core/HalfLife.lua，设置面板只是委托
ns.HalfLife = H.loadModule("Core/HalfLife.lua")
-- SetEnabled 委托给 Lifecycle.SetRunning；本测试不触达启停链路，装一个计数桩即可
ns.Lifecycle = { SetRunning = function() return true end }

local SettingsPanel = H.loadModuleWithNS("API/SettingsPanel.lua", ns)

local function testMinutesBelowHour()
    H.assertEqual(SettingsPanel.FormatHalfLifeText(30), "30 分钟", "非整小时分钟值显示分钟")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(1), "1 分钟", "最小值 1 显示分钟")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(59), "59 分钟", "不足一小时保持分钟")
end

local function testWholeHours()
    H.assertEqual(SettingsPanel.FormatHalfLifeText(60), "1 小时", "60 分钟显示 1 小时")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(360), "6 小时", "默认值 360 分钟显示 6 小时")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(4320), "3 天", "4320 分钟（3 天档）显示 3 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(720), "12 小时", "720 分钟显示 12 小时")
end

local function testNonWholeHoursStayMinutes()
    -- 90 分钟不是整小时：保持分钟，避免出现「1.5 小时」的四舍五入误读
    H.assertEqual(SettingsPanel.FormatHalfLifeText(90), "90 分钟", "90 显示分钟")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(61), "61 分钟", "61 显示分钟")
end

local function testRoundsFloats()
    -- 滑块可能给出步进对齐的浮点：先取整再判断
    H.assertEqual(SettingsPanel.FormatHalfLifeText(30.0), "30 分钟", "浮点 30.0 按分钟显示")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(60.0), "1 小时", "浮点 60.0 按小时显示")
end

local function testNilAndJunk()
    -- 兜底：nil / 非数字按 0 显示分钟，不抛错
    H.assertEqual(SettingsPanel.FormatHalfLifeText(nil), "0 分钟", "nil 兜底为 0 分钟")
    H.assertEqual(SettingsPanel.FormatHalfLifeText("abc"), "0 分钟", "非数字兜底为 0 分钟")
end

-- ---------- 天档显示 ----------

local function testDayDisplay()
    H.assertEqual(SettingsPanel.FormatHalfLifeText(1440), "1 天", "1440 分钟显示 1 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(2880), "2 天", "2880 分钟显示 2 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(4320), "3 天", "4320 分钟显示 3 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(10080), "7 天", "10080 分钟显示 7 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(20160), "14 天", "上限 20160 分钟显示 14 天")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(720), "12 小时", "720 分钟仍是小时档")
    H.assertEqual(SettingsPanel.FormatHalfLifeText(1800), "30 小时", "1800 分钟（30 小时）非整天，显示小时")
end

-- ---------- 档位映射 ----------

local function testStopsShape()
    -- 档位表形状：分钟 1..60、小时 2..24、天 2..14，共 96 档
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(1), 1, "第 1 档 = 1 分钟")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(60), 60, "第 60 档 = 60 分钟")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(61), 120, "第 61 档 = 2 小时（120 分钟）")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(83), 1440, "第 83 档 = 24 小时")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(84), 2880, "第 84 档 = 2 天")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(85), 4320, "第 85 档 = 3 天")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(96), 20160, "第 96 档 = 14 天（20160 分钟）")
end

local function testMinutesToPosition()
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(1), 1, "1 分钟 → 第 1 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(30), 30, "30 分钟 → 第 30 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(360), 65, "默认 6 小时 → 第 65 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(60), 60, "60 分钟 → 第 60 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(120), 61, "120 分钟 → 第 61 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(1440), 83, "24 小时 → 第 83 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(2880), 84, "2 天 → 第 84 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(4320), 85, "3 天 → 第 85 档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(20160), 96, "14 天 → 第 96 档")
end

local function testMappingSnapsOffGridValues()
    -- 非档位值吸附最近档位；同为最近时取较大一档（四舍五入口径）
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(45), 45, "45 在分钟段内保持精确")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(90), 61, "90 分钟吸附到 120 分钟（就近取大）")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(0), 1, "0 吸附到最小档")
    H.assertEqual(SettingsPanel.HalfLifeMinutesToPosition(99999), 96, "超大值吸附到最大档")
end

local function testPositionMappingRoundTrip()
    -- 全档位往返一致
    for position = 1, 96 do
        local minutes = SettingsPanel.HalfLifePositionToMinutes(position)
        local back = SettingsPanel.HalfLifeMinutesToPosition(minutes)
        if back ~= position then
            H.assertEqual(back, position, string.format("档位 %d 往返不一致（%d 分钟 → 第 %d 档）", position, minutes, back))
            return
        end
    end
    H.passed = H.passed + 1
end

local function testPositionClampAndFloats()
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(0), 1, "档位 0 夹回第 1 档")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(999), 20160, "档位超界夹回最大档")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(61.4), 120, "小数档位取整")
    H.assertEqual(SettingsPanel.HalfLifePositionToMinutes(nil), 1, "nil 兜底第 1 档")
end

-- ---------- 频道开关的重置默认值 ----------

local function testChannelDefaults()
    -- CopyDefaults 返回 settings 内容表本身，不包 .settings 一层：
    -- 这层形状曾在真机上炸过（attempt to index field 'settings'），离线锁住取值路径
    H.assertEqual(SettingsPanel.ChannelDefault("general"), true, "综合频道重置默认开")
    H.assertEqual(SettingsPanel.ChannelDefault("zone"), true, "其它区域频道重置默认开")
    H.assertEqual(SettingsPanel.ChannelDefault("custom"), true, "自定义频道重置默认开")
    H.assertEqual(SettingsPanel.ChannelDefault("say"), true, "说重置默认开")
    H.assertEqual(SettingsPanel.ChannelDefault("yell"), true, "喊重置默认开")
    H.assertEqual(SettingsPanel.ChannelDefault("whisper"), false, "密语重置默认关")
end

testMinutesBelowHour()
testWholeHours()
testNonWholeHoursStayMinutes()
testRoundsFloats()
testNilAndJunk()
testDayDisplay()
testStopsShape()
testMinutesToPosition()
testMappingSnapsOffGridValues()
testPositionMappingRoundTrip()
testPositionClampAndFloats()
testChannelDefaults()

print("PASS: test_settingspanel")
