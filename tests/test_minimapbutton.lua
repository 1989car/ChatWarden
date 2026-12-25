-- 覆盖小地图按钮：角度归一、tooltip 朝向、左键启停链路（经真实 SettingsPanel.SetEnabled）、
-- 右键开设置（战斗中被拦下）、拖动写回角度并吞掉结尾点击、tooltip 摆位与内容。
-- 控件用假对象记录调用，不依赖客户端；加载与交互都在本文件内完成。
local H = require("tests.harness")

-- ---------- 假对象 ----------

local function makeFakeTexture()
    local t = {
        size = nil, texture = nil, point = nil,
        vertex = nil, desaturated = nil,
    }
    function t:SetSize(w, h) self.size = { w, h } end
    function t:SetTexture(tex) self.texture = tex end
    function t:SetPoint(...) self.point = { ... } end
    function t:SetVertexColor(r, g, b) self.vertex = { r, g, b } end
    function t:SetDesaturated(v) self.desaturated = v end
    function t:ClearAllPoints() self.point = nil end
    return t
end

local function makeFakeFrame()
    local frame = {
        size = nil, points = {}, scripts = {}, textures = {},
        frameStrata = nil, frameLevel = nil,
    }
    function frame:SetSize(w, h) self.size = { w, h } end
    function frame:SetFrameStrata(s) self.frameStrata = s end
    function frame:SetFrameLevel(l) self.frameLevel = l end
    function frame:RegisterForClicks(...) self.clicks = { ... } end
    function frame:RegisterForDrag(...) self.dragButtons = { ... } end
    function frame:SetScript(name, fn) self.scripts[name] = fn end
    function frame:CreateTexture(_, drawLayer)
        local t = makeFakeTexture()
        t.drawLayer = drawLayer
        self.textures[#self.textures + 1] = t
        return t
    end
    function frame:SetHighlightTexture(tex, mode) self.highlight = { tex, mode } end
    function frame:ClearAllPoints() self.points = {} end
    function frame:SetPoint(...)
        self.points[#self.points + 1] = { ... }
    end
    return frame
end

-- ---------- 全局替换（结束前恢复） ----------

local createdFrames = {}
local chatMessages = {}
local cursor = { x = 100, y = 100 }
local inCombat = false
local originalGlobals = {}
local stubbedNames = {}

local function stubGlobal(name, value)
    if originalGlobals[name] == nil then
        originalGlobals[name] = _G[name]
    end
    stubbedNames[name] = true
    _G[name] = value
end

stubGlobal("CreateFrame", function(_, name, parent)
    local frame = makeFakeFrame()
    frame.name = name
    frame.parent = parent
    createdFrames[#createdFrames + 1] = frame
    return frame
end)

stubGlobal("Minimap", {
    GetCenter = function() return 100, 100 end,
    GetEffectiveScale = function() return 1 end,
})

stubGlobal("GetCursorPosition", function() return cursor.x, cursor.y end)

local tooltip = {
    lines = {}, points = {}, owners = {},
    showCount = 0, hideCount = 0,
}
function tooltip:SetOwner(owner, anchor) self.owners[#self.owners + 1] = { owner, anchor } end
function tooltip:ClearAllPoints() self.points = {} end
function tooltip:SetPoint(...) self.points[#self.points + 1] = { ... } end
function tooltip:AddLine(text) self.lines[#self.lines + 1] = text end
function tooltip:Show() self.showCount = self.showCount + 1 end
function tooltip:Hide() self.hideCount = self.hideCount + 1 end
stubGlobal("GameTooltip", tooltip)

stubGlobal("InCombatLockdown", function() return inCombat end)

stubGlobal("DEFAULT_CHAT_FRAME", {
    AddMessage = function(_, text) chatMessages[#chatMessages + 1] = text end,
})

-- ---------- 载入模块 ----------

local chatHookCalls = { Enable = 0, Disable = 0 }
local settingsOpen = 0

local db = {
    settings = { enabled = true },
}

local ns = {
    Storage = {
        ActiveDB = function() return db end,
        GetDB = function() return db end,
    },
    ChatHook = {
        Enable = function() chatHookCalls.Enable = chatHookCalls.Enable + 1 end,
        Disable = function() chatHookCalls.Disable = chatHookCalls.Disable + 1 end,
    },
    SettingsPanel = {
        Open = function() settingsOpen = settingsOpen + 1 end,
    },
}

H.loadModuleWithNS("API/Locale.lua", ns)
H.loadModuleWithNS("API/MinimapButton.lua", ns)
H.loadModuleWithNS("API/Lifecycle.lua", ns)
H.loadModuleWithNS("API/SettingsPanel.lua", ns)

-- 真实 SettingsPanel.Open（走 Settings API）在加载时覆盖了上面的桩。
-- Open 内部不属于本测试范围（实机覆盖），这里重装只计数的桩；
-- 保留真实的是 SetEnabled：启停链路（写存档 + ChatHook + 图标颜色）要用它。
ns.SettingsPanel.Open = function() settingsOpen = settingsOpen + 1 end

local M = ns.MinimapButton
local L = ns.Locale

-- ---------- 纯逻辑：角度归一 ----------

H.assertEqual(M.NormalizeAngle(370), 10, "角度应归一到 0-360")
H.assertEqual(M.NormalizeAngle(-10), 350, "负角度应归一到 0-360")
H.assertEqual(M.NormalizeAngle(0), 0, "0 度保持不变")
H.assertEqual(M.NormalizeAngle(210), 210, "合法角度原样返回")
H.assertEqual(M.NormalizeAngle(0 / 0), 210, "NaN 应回落到缺省角度")
H.assertEqual(M.NormalizeAngle(math.huge), 210, "无穷大角度回落到缺省角度")
H.assertEqual(M.NormalizeAngle("abc"), 210, "非数字回落到缺省角度")
H.assertEqual(M.NormalizeAngle(nil), 210, "nil 回落到缺省角度")

-- ---------- 纯逻辑：tooltip 朝向 ----------

local function assertAnchor(angle, selfPoint, buttonPoint, message)
    local a, b = M.PickTooltipAnchor(angle)
    H.assertEqual(a, selfPoint, message .. "（tooltip 锚点）")
    H.assertEqual(b, buttonPoint, message .. "（按钮锚点）")
end

assertAnchor(90, "TOP", "BOTTOM", "上半区 tooltip 应在按钮下方")
assertAnchor(45, "TOP", "BOTTOM", "45 度应归入上半区")
assertAnchor(135, "LEFT", "RIGHT", "135 度应归入左半区")
assertAnchor(180, "LEFT", "RIGHT", "左半区 tooltip 应在按钮右侧")
assertAnchor(270, "BOTTOM", "TOP", "下半区 tooltip 应在按钮上方")
assertAnchor(0, "RIGHT", "LEFT", "右半区 tooltip 应在按钮左侧")
assertAnchor(-90, "BOTTOM", "TOP", "负角度应按归一后的角度分区")

-- ---------- Init：创建与摆位 ----------

H.assertTrue(M.Init(), "Init 应创建按钮")
H.assertFalse(M.Init(), "重复 Init 应直接返回 false")
H.assertEqual(#createdFrames, 1, "只应创建一个按钮 Frame")

local frame = createdFrames[1]
H.assertEqual(frame.name, "ChatWardenMinimapButton", "按钮应有全局名")
H.assertEqual(frame.parent, _G.Minimap, "按钮应挂在 Minimap 上")
H.assertEqual(frame.size[1], 31, "按钮应为 31px")
H.assertEqual(#frame.textures, 3, "应创建边框、底色、图标三张贴图")
H.assertEqual(frame.textures[3].texture, "Interface\\AddOns\\ChatWarden\\Media\\chatwarden-simple-64",
    "图标应为五色哨徽三栏简化版")
H.assertEqual(frame.textures[3].drawLayer, "ARTWORK", "图标应在 ARTWORK 层")
H.assertNotNil(frame.highlight, "应有鼠标高亮贴图")
H.assertTrue(frame.scripts.OnClick ~= nil, "应注册 OnClick")
H.assertTrue(frame.scripts.OnDragStart ~= nil, "应注册 OnDragStart")
H.assertEqual(frame.clicks[1], "AnyUp", "点击应在松开时触发")
H.assertEqual(frame.dragButtons[1], "LeftButton", "拖动应由左键触发")

-- 存档里没有 minimapAngle 时用缺省角度 210
local p = frame.points[1]
H.assertEqual(p[1], "CENTER", "摆位应以 CENTER 锚定 Minimap")
H.assertEqual(p[2], _G.Minimap, "摆位应相对 Minimap")
H.assertNear(p[4], 100 + 78 * math.cos(math.rad(210)), 0.01, "缺省角度的 x 偏移")
H.assertNear(p[5], 100 + 78 * math.sin(math.rad(210)), 0.01, "缺省角度的 y 偏移")

-- 初始为启用状态：图标不去饱和
H.assertFalse(frame.textures[3].desaturated, "启用时图标应保持原色")

-- ---------- 左键启停 ----------

frame.scripts.OnMouseDown(frame)
frame.scripts.OnClick(frame, "LeftButton")
H.assertEqual(db.settings.enabled, false, "左键应停用插件")
H.assertEqual(chatHookCalls.Disable, 1, "停用应注销聊天过滤器")
H.assertTrue(frame.textures[3].desaturated, "停用后图标应去饱和")
H.assertNear(frame.textures[3].vertex[1], 0.55, 0.001, "停用后图标应灰化")
H.assertEqual(#chatMessages, 1, "切换后应有聊天提示")
H.assertContains(chatMessages[1], L.MINIMAP_TOGGLED_OFF, "提示应为已停用")

frame.scripts.OnMouseDown(frame)
frame.scripts.OnClick(frame, "LeftButton")
H.assertEqual(db.settings.enabled, true, "再点左键应重新启用")
H.assertEqual(chatHookCalls.Enable, 1, "启用应注册聊天过滤器")
H.assertFalse(frame.textures[3].desaturated, "重新启用后图标应恢复原色")

-- ---------- 右键开设置 ----------

frame.scripts.OnMouseDown(frame)
frame.scripts.OnClick(frame, "RightButton")
H.assertEqual(settingsOpen, 1, "非战斗时右键应打开设置面板")

inCombat = true
frame.scripts.OnMouseDown(frame)
frame.scripts.OnClick(frame, "RightButton")
H.assertEqual(settingsOpen, 1, "战斗中不应打开设置面板")
-- 前两条是两次左键切换的提示，第三条才是战斗拦截提示
H.assertEqual(#chatMessages, 3, "战斗被拦下应有聊天提示")
H.assertContains(chatMessages[3], L.MINIMAP_SETTINGS_COMBAT, "提示应为战斗中暂不能打开设置")
inCombat = false

-- ---------- 拖动定位 ----------

cursor.x, cursor.y = 100, 178  -- 小地图正上方：90 度
frame.scripts.OnMouseDown(frame)
frame.scripts.OnDragStart(frame)
H.assertTrue(frame.dragged, "拖动开始应置位 dragged 标记")
H.assertEqual(tooltip.hideCount, 1, "拖动开始应隐藏 tooltip")
H.assertTrue(frame.scripts.OnUpdate ~= nil, "拖动中应有 OnUpdate 跟随光标")
frame.scripts.OnUpdate(frame)
local p2 = frame.points[#frame.points]
H.assertNear(p2[4], 100, 0.01, "拖动中 x 应跟随光标")
H.assertNear(p2[5], 178, 0.01, "拖动中 y 应跟随光标")
frame.scripts.OnDragStop(frame)
H.assertEqual(db.settings.minimapAngle, 90, "松开应把光标角度写回存档")
H.assertNil(frame.scripts.OnUpdate, "松开应移除 OnUpdate")

-- 拖完松手在按钮上的那次点击应被吞掉
frame.scripts.OnClick(frame, "LeftButton")
H.assertEqual(db.settings.enabled, true, "拖动后的点击应被吞掉，开关不变")

-- 新的一次按下复位标记，点击恢复正常
frame.scripts.OnMouseDown(frame)
frame.scripts.OnClick(frame, "LeftButton")
H.assertEqual(db.settings.enabled, false, "新按下的点击应正常生效")

-- ---------- tooltip 摆位与内容（按钮在 90 度：上半区，tooltip 在下方） ----------

frame.scripts.OnEnter(frame)
H.assertEqual(tooltip.owners[1][2], "ANCHOR_NONE", "tooltip 应以 ANCHOR_NONE 手动摆位")
local tp = tooltip.points[1]
H.assertEqual(tp[1], "TOP", "上半区 tooltip 锚点应为 TOP")
H.assertEqual(tp[2], frame, "tooltip 应锚在按钮上")
H.assertEqual(tp[3], "BOTTOM", "上半区按钮锚点应为 BOTTOM")
H.assertEqual(#tooltip.lines, 6, "tooltip 应有标题、状态、空行与三条提示")
H.assertContains(tooltip.lines[1], L.ADDON_NAME, "标题应为插件名")
H.assertContains(tooltip.lines[2], "已停用", "状态行应显示停用")
frame.scripts.OnLeave(frame)
H.assertEqual(tooltip.hideCount, 2, "OnLeave 应再次隐藏 tooltip")

-- ---------- 恢复全局 ----------

for name in pairs(stubbedNames) do
    if originalGlobals[name] ~= nil then
        _G[name] = originalGlobals[name]
    else
        _G[name] = nil
    end
end

