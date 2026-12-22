-- 覆盖 Core/HalfLife.lua：半衰期档位、双向映射与人话格式化（格式串注入式）。
-- 设置面板的委托路径已在 test_settingspanel 覆盖；这里直接测 Core 模块本身。
local H = require("tests.harness")

local HalfLife = H.loadModule("Core/HalfLife.lua")

-- 与 Locale 无关的假格式串：验证 Format 只做取整/选单位，不关心文案
local fakeLocale = {
    SLIDER_VALUE_HALF_LIFE = "%d 分钟",
    SLIDER_VALUE_HALF_LIFE_HOURS = "%d 小时",
    SLIDER_VALUE_HALF_LIFE_DAYS = "%d 天",
}

local function testStops()
    H.assertEqual(#HalfLife.STOPS, 96, "档位总数 96：60 分钟 + 23 小时 + 13 天")
    H.assertEqual(HalfLife.STOPS[1], 1, "首档 1 分钟")
    H.assertEqual(HalfLife.STOPS[60], 60, "第 60 档仍是 60 分钟")
    H.assertEqual(HalfLife.STOPS[61], 120, "第 61 档进入小时段（2 小时）")
    H.assertEqual(HalfLife.STOPS[#HalfLife.STOPS], 20160, "末档 14 天")
end

local function testMappingRoundtrip()
    H.assertEqual(HalfLife.PositionToMinutes(96), 20160, "末档映射")
    H.assertEqual(HalfLife.MinutesToPosition(20160), 96, "上限分钟映射")
    for position = 1, #HalfLife.STOPS do
        local minutes = HalfLife.PositionToMinutes(position)
        H.assertEqual(HalfLife.MinutesToPosition(minutes), position, "档位往返一致：" .. position)
    end
end

local function testFormat()
    H.assertEqual(HalfLife.Format(30, fakeLocale), "30 分钟", "分钟档")
    H.assertEqual(HalfLife.Format(720, fakeLocale), "12 小时", "整小时")
    H.assertEqual(HalfLife.Format(1440, fakeLocale), "1 天", "整天优先于小时")
    H.assertEqual(HalfLife.Format(1800, fakeLocale), "30 小时", "非整天回落小时")
    H.assertEqual(HalfLife.Format(nil, fakeLocale), "0 分钟", "nil 兜底")
    H.assertEqual(HalfLife.Format(30.4, fakeLocale), "30 分钟", "小数四舍五入取整")
end

testStops()
testMappingRoundtrip()
testFormat()

print("PASS: test_halflife")
