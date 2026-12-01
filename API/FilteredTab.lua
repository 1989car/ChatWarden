-- 过滤信息聊天 tab：用暴雪的临时聊天窗机制承载被拦截的消息。
local _, ns = ...

ns.FilteredTab = ns.FilteredTab or {}

local FilteredTab = ns.FilteredTab

local CHAT_TYPE = "CHAT_WARDEN_FILTERED"
local GLOBAL_FRAME_NAME = "ChatWardenFilteredFrame"

local frame = nil

-- 自定义聊天类型必须在任何 FCF 调用之前登记。
-- FCF_SetTemporaryWindowType 会无条件读 ChatTypeInfo[chatType].r/g/b 给标签上色
-- （FloatingChatFrame.lua:859-860），缺这条会直接报错中断整条创建流程。
if ChatTypeInfo and not ChatTypeInfo[CHAT_TYPE] then
    ChatTypeInfo[CHAT_TYPE] = {
        sticky = 0, flashTab = false, flashTabOnGeneral = false,
        ignoreChatTypeProcessing = false, r = 1, g = 1, b = 1,
    }
end

local REASON_COLORS = {
    keyword = "|cffffd100",
    score = "|cffff8000",
    blacklist = "|cffff4040",
    duplicate = "|cff40c0ff",
    interval = "|cffa335ee",
}

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- 时间用客户端全局 date 取本地钟点。GetTime 是「登录后经过的秒数」，
-- 换算不出真实时刻，因此不再参与格式化。
local function formatTime()
    return date("%H:%M:%S")
end

-- 写一行到窗口。窗口与存档记录的格式必须一致，因此统一走这里。
local function addLine(target, timeText, reasonKey, reason, sender, kind, text)
    local color = REASON_COLORS[reasonKey] or "|cffffffff"
    local kindText = ns.Locale.KIND_NAMES[kind] or tostring(kind or "?")
    target:AddMessage(string.format(
        ns.Locale.FILTERED_LOG_FORMAT,
        tostring(timeText or formatTime()),
        color .. tostring(reason) .. "|r",
        tostring(sender or "?"),
        kindText,
        tostring(text or "")
    ))
end

-- 重建窗口后回填存档里的最近记录（最多 logLimit 条），避免玩家看到一个空窗。
local function backfill(target)
    local current = db()
    local log = current.filteredLog
    local limit = current.settings.logLimit or 200
    local first = #log - limit + 1
    if first < 1 then
        first = 1
    end
    for i = first, #log do
        local entry = log[i]
        addLine(target, entry.timeText, entry.reasonKey, entry.reason, entry.sender,
            entry.channel, entry.text)
    end
end

-- 确保窗口可用。frame.inUse 为假表示窗口已被玩家关闭（FCF_Close 会把临时窗的
-- inUse 置回 false），此时必须重建——否则消息会写进一个看不见的隐藏窗口。
-- 注意不能用 IsShown() 判断：Toggle() 主动隐藏窗口时仍要继续静默写入。
function FilteredTab.Ensure()
    if frame and frame.inUse then
        return frame
    end
    local existing = _G[GLOBAL_FRAME_NAME]
    if existing and existing.inUse then
        frame = existing
        return frame
    end

    frame = FCF_OpenTemporaryWindow(CHAT_TYPE, nil, DEFAULT_CHAT_FRAME)
    if not frame then
        return nil
    end

    -- 第三个参数 doNotSave 为真：窗口名只写进本窗口，不写进玩家的聊天窗口设置存档
    FCF_SetWindowName(frame, ns.Locale.TAB_NAME, true)
    _G[GLOBAL_FRAME_NAME] = frame

    -- 该窗口只用于查看：隐藏并禁用输入框，避免玩家在窗口里按回车发消息
    if frame.editBox then
        frame.editBox:Hide()
        frame.editBox:SetEnabled(false)
    end

    -- 显示条数与存档上限一致，否则回填的记录会被窗口自己的默认条数截断
    if frame.SetMaxLines then
        frame:SetMaxLines(db().settings.logLimit or 200)
    end

    backfill(frame)
    return frame
end

function FilteredTab.Get()
    return frame
end

function FilteredTab.Write(decision)
    if type(decision) ~= "table" or not decision.blocked then
        return
    end
    local current = db()
    if not current.settings.filteredTabEnabled then
        return
    end

    local now = ns.ChatHook.Now()
    local timeText = formatTime()
    local limit = current.settings.logLimit or 200
    local target = FilteredTab.Ensure()

    if target then
        -- 窗口显示条数与存档上限保持一致
        if target.SetMaxLines then
            target:SetMaxLines(limit)
        end
        addLine(target, timeText, decision.reasonKey, decision.reason, decision.sender,
            decision.kind, decision.text)
    end

    -- 即使窗口创建失败也要记账，避免「记录」随界面故障一起丢失。
    -- timeText / reasonKey 为窗口重建后的回填服务（时间与原因颜色）。
    current.filteredLog[#current.filteredLog + 1] = {
        time = now,
        timeText = timeText,
        reasonKey = decision.reasonKey,
        channel = decision.kind,
        sender = decision.sender,
        text = decision.text,
        reason = decision.reason,
    }
    while #current.filteredLog > limit do
        table.remove(current.filteredLog, 1)
    end
end

function FilteredTab.Clear()
    local current = db()
    current.filteredLog = {}
    if frame then
        frame:Clear()
    end
end

function FilteredTab.Toggle()
    -- 先记录当前是否可见：窗口被玩家关闭后 Ensure 会重建并显示新窗口，
    -- 那种情况下必须保持「显示」，不能再立刻隐藏。
    local wasVisible = frame ~= nil and frame.inUse and frame:IsShown()
    local target = FilteredTab.Ensure()
    if not target then
        return
    end
    local tab = _G[target:GetName() .. "Tab"]
    if wasVisible then
        target:Hide()
        if tab then
            tab:Hide()
        end
    else
        target:Show()
        if tab then
            tab:Show()
        end
    end
end

function FilteredTab.IsShown()
    return frame ~= nil and frame:IsShown()
end
