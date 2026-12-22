-- 半衰期档位与显示：评分域概念（ScoreEngine 的 halfLifeMinutes），
-- 从设置面板外迁到这里——滑块、/cwz status 等任何展示方都不必依赖 UI 模块。
--
-- 纯逻辑：档位表、档位号与分钟数的双向映射、人话格式化（格式串由调用方注入，
-- Core 层不直接依赖 Locale）。
local M = {}

-- 非均匀档位：1 小时内每档 1 分钟，1–24 小时每档 1 小时，再往上每档 1 天
--（上限 14 天 = 20160 分钟），共 96 档。原生滑块只支持均匀步进，
-- 调用方走「档位」映射：底层滑块范围 1..#STOPS、步进 1，GetValue/SetValue
-- 在档位号与真实分钟数之间转换。
local HALF_LIFE_STOPS = {}
for minutes = 1, 60 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = minutes
end
for hours = 2, 24 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = hours * 60
end
for days = 2, 14 do
    HALF_LIFE_STOPS[#HALF_LIFE_STOPS + 1] = days * 1440
end

M.STOPS = HALF_LIFE_STOPS

-- 存储的分钟数 → 滑块档位号。取最近档位；同为最近时取较大一档（四舍五入口径）。
-- 旧档位之外的历史存档值（如 90 分钟）会在下次拖动时吸附到最近档位。
function M.MinutesToPosition(minutes)
    minutes = math.floor((tonumber(minutes) or 0) + 0.5)
    local best = 1
    for index = 1, #HALF_LIFE_STOPS do
        if math.abs(HALF_LIFE_STOPS[index] - minutes) <= math.abs(HALF_LIFE_STOPS[best] - minutes) then
            best = index
        end
    end
    return best
end

-- 滑块档位号 → 存储的分钟数。拖动可能给出小数，先取整再夹回范围。
function M.PositionToMinutes(position)
    local index = math.floor((tonumber(position) or 1) + 0.5)
    if index < 1 then
        index = 1
    elseif index > #HALF_LIFE_STOPS then
        index = #HALF_LIFE_STOPS
    end
    return HALF_LIFE_STOPS[index]
end

-- 半衰期的统一显示：整小时以小时计（720 → 「12 小时」），整天以天计
--（1440 → 「1 天」），其余分钟（30 → 「30 分钟」）。格式串来自 locale 表
--（键 SLIDER_VALUE_HALF_LIFE / _HOURS / _DAYS），与本模块解耦。
function M.Format(value, locale)
    local minutes = math.floor((tonumber(value) or 0) + 0.5)
    if minutes >= 1440 and minutes % 1440 == 0 then
        return string.format(locale.SLIDER_VALUE_HALF_LIFE_DAYS, minutes / 1440)
    end
    if minutes >= 60 and minutes % 60 == 0 then
        return string.format(locale.SLIDER_VALUE_HALF_LIFE_HOURS, minutes / 60)
    end
    return string.format(locale.SLIDER_VALUE_HALF_LIFE, minutes)
end

local _, addonNS = ...
if addonNS then
    addonNS.HalfLife = M
end

return M
