-- 过滤信息聊天 tab：用暴雪的临时聊天窗机制承载被拦截的消息。
local _, ns = ...

ns.FilteredTab = ns.FilteredTab or {}

local FilteredTab = ns.FilteredTab

local CHAT_TYPE = "CHAT_WARDEN_FILTERED"
local GLOBAL_FRAME_NAME = "ChatWardenFilteredFrame"

local frame = nil

local REASON_COLORS = {
    keyword = "|cffffd100",
    score = "|cffff8000",
    blacklist = "|cffff4040",
}

local function db()
    local value = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(value)
    return value
end

-- GetTime 是「登录后经过的秒数」，这里只用于展示时段，不做日期换算。
local function formatTime(timestamp)
    local seconds = math.floor(timestamp) % 60
    local minutes = math.floor(timestamp / 60) % 60
    local hours = math.floor(timestamp / 3600) % 24
    return string.format("%02d:%02d:%02d", hours, minutes, seconds)
end

-- 确保窗口存在。窗口可能被玩家关闭，因此每次写入前都走一遍这里。
function FilteredTab.Ensure()
    if frame and frame:IsShown() then
        return frame
    end
    local existing = _G[GLOBAL_FRAME_NAME]
    if existing then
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
    local target = FilteredTab.Ensure()

    if target then
        local color = REASON_COLORS[decision.reasonKey] or "|cffffffff"
        local kindText = ns.Locale.KIND_NAMES[decision.kind] or tostring(decision.kind or "?")
        target:AddMessage(string.format(
            ns.Locale.FILTERED_LOG_FORMAT,
            formatTime(now),
            color .. tostring(decision.reason) .. "|r",
            tostring(decision.sender or "?"),
            kindText,
            tostring(decision.text or "")
        ))
    end

    -- 即使窗口创建失败也要记账，避免「记录」随界面故障一起丢失
    current.filteredLog[#current.filteredLog + 1] = {
        time = now,
        channel = decision.kind,
        sender = decision.sender,
        text = decision.text,
        reason = decision.reason,
    }
    local limit = current.settings.logLimit or 200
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
    local target = FilteredTab.Ensure()
    if not target then
        return
    end
    local tab = _G[target:GetName() .. "Tab"]
    if target:IsShown() then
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
