-- 小地图按钮：左键 启用/停用（图标颜色同步），右键 打开设置面板，按住左键拖动调整位置。
--
-- 圆环定位沿用 LibDBIcon 的通用做法：按钮挂在 Minimap 上，位置只存一个角度
-- （db.settings.minimapAngle），落点 = Minimap 中心 + 半径 * (cos, sin)。
-- 拖动时按钮跟随光标绕环转，松开时把光标相对小地图中心的角度写回存档。
-- 拖动结束的那次松开会触发 OnClick（按钮注册的是 AnyUp），用 dragged 标记吃掉它，
-- 否则拖完一圈松手会误触发一次左键开关。
--
-- 双环境文件：控件创建全部收进 Init（仅游戏里调用），加载本文件不触碰任何游戏 API；
-- 纯逻辑（角度归一、tooltip 朝向）导出在模块表上，离线测试可直接断言。
local _, ns = ...
ns = ns or {}

ns.MinimapButton = ns.MinimapButton or {}

local MinimapButton = ns.MinimapButton

local L = ns.Locale

-- 按钮挂在小地图圆环上的半径（px，LibDBIcon 同款）
local RING_RADIUS = 78
-- 角度缺省值：小地图左下角（0 = 右侧，逆时针增大；避开自带追踪按钮与时钟）
local DEFAULT_ANGLE = 210

local button = nil

local function db()
    return ns.Storage.GetDB()
end

-- 与 ChatWarden.lua 的 printToPlayer 同款
local function printToPlayer(text)
    local frame = DEFAULT_CHAT_FRAME
    if frame then
        frame:AddMessage("|cff33ff99ChatWarden|r: " .. text)
    else
        print("ChatWarden: " .. text)
    end
end

-- 角度归一到 [0, 360)。存档可能被手改成非数字，atan2 也可能算出 NaN / 无穷
-- （比如 Minimap 的 effectiveScale 拿到 0），都回落到缺省角度。
function MinimapButton.NormalizeAngle(angle)
    if type(angle) ~= "number" or angle ~= angle or math.abs(angle) == math.huge then
        angle = DEFAULT_ANGLE
    end
    return angle % 360
end

-- tooltip 朝向：永远指向小地图圆心一侧（也就是屏幕中心方向），
-- 避免被小地图贴图、屏幕边缘或光标本身挡住。
-- 返回 tooltip 与按钮各自的锚点对，供 SetPoint 使用。
function MinimapButton.PickTooltipAnchor(angle)
    local a = MinimapButton.NormalizeAngle(angle)
    if a >= 45 and a < 135 then
        return "TOP", "BOTTOM"      -- 上半：tooltip 显示在按钮下方
    elseif a >= 135 and a < 225 then
        return "LEFT", "RIGHT"      -- 左半：tooltip 显示在按钮右侧
    elseif a >= 225 and a < 315 then
        return "BOTTOM", "TOP"      -- 下半：tooltip 显示在按钮上方
    else
        return "RIGHT", "LEFT"      -- 右半：tooltip 显示在按钮左侧
    end
end

local function currentAngle()
    return MinimapButton.NormalizeAngle(db().settings.minimapAngle)
end

-- 把按钮摆到圆环指定角度处。
-- GetCenter() 与「光标坐标 / effectiveScale」落在同一坐标系，
-- 所以这里的偏移量可以直接喂给 SetPoint。
local function positionAt(frame, angle)
    if not Minimap or not Minimap.GetCenter then
        return
    end
    local x, y = Minimap:GetCenter()
    if not x then
        return
    end
    x = x + math.cos(math.rad(angle)) * RING_RADIUS
    y = y + math.sin(math.rad(angle)) * RING_RADIUS
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", Minimap, "CENTER", x, y)
end

-- 同步图标颜色：启用时原图，停用时去饱和 + 灰色。
-- 入口有三条：小地图左键、设置面板的复选框、加载时的初始状态。
-- 前两条都汇到 SettingsPanel.SetEnabled，由它回调到这里。
function MinimapButton.Refresh()
    if not button then
        return
    end
    local enabled = db().settings.enabled and true or false
    button.icon:SetDesaturated(not enabled)
    if enabled then
        button.icon:SetVertexColor(1, 1, 1)
    else
        button.icon:SetVertexColor(0.55, 0.55, 0.55)
    end
end

local function showTooltip(frame)
    if not GameTooltip then
        return
    end
    -- ANCHOR_NONE + 手动 SetPoint：tooltip 位置完全由角度决定，不依赖引擎的锚点语义
    GameTooltip:SetOwner(frame, "ANCHOR_NONE")
    GameTooltip:ClearAllPoints()
    local selfPoint, buttonPoint = MinimapButton.PickTooltipAnchor(currentAngle())
    GameTooltip:SetPoint(selfPoint, frame, buttonPoint, 0, 0)
    GameTooltip:AddLine(L.ADDON_NAME)
    local enabled = db().settings.enabled and true or false
    GameTooltip:AddLine(string.format(L.MINIMAP_STATUS_FORMAT,
        enabled and L.MINIMAP_STATUS_ENABLED or L.MINIMAP_STATUS_DISABLED))
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L.MINIMAP_HINT_LEFT)
    GameTooltip:AddLine(L.MINIMAP_HINT_RIGHT)
    GameTooltip:AddLine(L.MINIMAP_HINT_DRAG)
    GameTooltip:Show()
end

-- 拖动用：光标相对小地图中心的角度（度）。
local function angleFromCursor()
    if not Minimap or not Minimap.GetEffectiveScale or not GetCursorPosition then
        return nil
    end
    local scale = Minimap:GetEffectiveScale()
    local mx, my = Minimap:GetCenter()
    if not scale or scale <= 0 or not mx then
        return nil
    end
    local cx, cy = GetCursorPosition()
    return MinimapButton.NormalizeAngle(math.deg(math.atan2(cy / scale - my, cx / scale - mx)))
end

local function onDragUpdate(frame)
    local angle = angleFromCursor()
    if angle then
        positionAt(frame, angle)
    end
end

local function onDragStart(frame)
    frame.dragged = true
    if GameTooltip then
        GameTooltip:Hide()
    end
    frame:SetScript("OnUpdate", onDragUpdate)
end

local function onDragStop(frame)
    frame:SetScript("OnUpdate", nil)
    local angle = angleFromCursor()
    if angle then
        db().settings.minimapAngle = angle
        positionAt(frame, angle)
    end
end

local function onClick(frame, mouseButton)
    -- 拖完松手的那次点击不算数（见文件头注释），标记在下一次按下时复位
    if frame.dragged then
        return
    end
    if mouseButton == "LeftButton" then
        -- 启停统一走 Lifecycle：这里只决定新开关值并打印结果
        ns.Lifecycle.SetRunning(not db().settings.enabled)
        if db().settings.enabled then
            printToPlayer(L.MINIMAP_TOGGLED_ON)
        else
            printToPlayer(L.MINIMAP_TOGGLED_OFF)
        end
    elseif mouseButton == "RightButton" then
        -- 设置面板是受限 UI：战斗中打开会被引擎拦下，提前给一句人话提示
        if InCombatLockdown and InCombatLockdown() then
            printToPlayer(L.MINIMAP_SETTINGS_COMBAT)
            return
        end
        ns.SettingsPanel.Open()
    end
end

-- 创建按钮并摆位。设置面板注册完成后由 ChatWarden.lua 调用；重复调用只生效一次。
function MinimapButton.Init()
    if button or not Minimap then
        return false
    end

    local frame = CreateFrame("Button", "ChatWardenMinimapButton", Minimap)
    frame:SetSize(31, 31)
    frame:SetFrameStrata("MEDIUM")
    frame:SetFrameLevel(8)
    frame:RegisterForClicks("AnyUp")
    frame:RegisterForDrag("LeftButton")

    -- 外圈边框与底色：与暴雪自带的小地图按钮同源贴图
    local overlay = frame:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    overlay:SetPoint("TOPLEFT", 0, 0)

    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetSize(20, 20)
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetPoint("TOPLEFT", 7, -5)
    background:SetVertexColor(0.85, 0.85, 0.85)

    -- 图标用五色哨徽的三栏简化版（≤24px 减法档；.toc 的 IconTexture 是五栏完整版）；
    -- 路径不带扩展名，将来 PNG 换 BLP/TGA 时不用改代码；停用时由 Refresh 去饱和变灰
    local icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(17, 17)
    icon:SetTexture("Interface\\AddOns\\ChatWarden\\Media\\chatwarden-simple-64")
    icon:SetPoint("TOPLEFT", 7, -6)

    frame:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

    frame.icon = icon
    frame.dragged = nil

    -- 每次按下都先复位 dragged：上一次拖动的残留标记不能吞掉这次点击
    frame:SetScript("OnMouseDown", function(f)
        f.dragged = nil
    end)
    frame:SetScript("OnClick", onClick)
    frame:SetScript("OnDragStart", onDragStart)
    frame:SetScript("OnDragStop", onDragStop)
    frame:SetScript("OnEnter", function(f)
        showTooltip(f)
    end)
    frame:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    button = frame
    MinimapButton.Refresh()
    positionAt(button, currentAngle())
    return true
end

local _, addonNS = ...
if addonNS then
    addonNS.MinimapButton = MinimapButton
end

return MinimapButton
