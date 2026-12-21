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

-- 原因种类与它们的显示顺序。设置面板的统计与图例按这个顺序列出，
-- 顺序写死在这里是为了每次打开面板看到的排列都一样。
local REASON_KEYS = { "keyword", "score", "blacklist", "duplicate", "interval" }

-- 每个原因的颜色（0–255 的 RGB 分量）。
-- 聊天里的颜色串与设置面板里的色块都由这张表生成：颜色只写一次，
-- 不会出现「日志里是这个颜色、图例里是另一个颜色」，玩家对不上。
local REASON_RGB = {
    keyword = { 255, 209, 0 },
    score = { 255, 128, 0 },
    blacklist = { 255, 64, 64 },
    duplicate = { 64, 192, 255 },
    interval = { 163, 53, 238 },
}

local REASON_COLORS = {}
for i = 1, #REASON_KEYS do
    local key = REASON_KEYS[i]
    local rgb = REASON_RGB[key]
    REASON_COLORS[key] = string.format("|cff%02x%02x%02x", rgb[1], rgb[2], rgb[3])
end

-- 导出给设置面板：统计、图例与预览都要用到。
FilteredTab.REASON_KEYS = REASON_KEYS
FilteredTab.REASON_COLORS = REASON_COLORS

-- 取某个原因颜色的 RGB 分量（0–1），设置面板画色块用。
-- 未知原因返回 nil，调用方自己决定用不用默认色。
function FilteredTab.GetReasonRGB(reasonKey)
    local rgb = REASON_RGB[reasonKey]
    if not rgb then
        return nil
    end
    return rgb[1] / 255, rgb[2] / 255, rgb[3] / 255
end

local function db()
    return ns.Storage.ActiveDB()
end

-- 时间用客户端全局 date 取本地钟点。GetTime 是「登录后经过的秒数」，
-- 换算不出真实时刻，因此不再参与格式化。
local function formatTime()
    return date("%H:%M:%S")
end

-- 发送者名字的显示文本：套上职业色，并做成可点击的玩家链接。
--
-- 链接由客户端自己的 GetPlayerLink 生成——正常聊天窗里发送者名字用的也是这个函数，
-- 因此点击行为（弹出玩家菜单：密语、加好友、屏蔽等）与正常聊天窗完全一致。
-- 颜色取职业色：GetPlayerInfoByGUID 拿不到职业时保持原样，
-- 与正常聊天窗「拿不到职业就不着色」的兜底一致。
--
-- guid 拿不到（只有名字键）时仍会生成链接：GetPlayerLink 内部按名字解析，
-- 解析不出就退化成名字链接，点击行为与正常聊天窗同样一致。
function FilteredTab.BuildSenderText(sender, guid)
    local name = sender or "?"
    local colored = name

    if guid and type(GetPlayerInfoByGUID) == "function" and RAID_CLASS_COLORS then
        local ok, _, englishClass = pcall(GetPlayerInfoByGUID, guid)
        -- 职业英文键在身份受限状态下可能是机密值：拿它当表键会报错，
        -- 读不了就保持无色（与「拿不到职业就不着色」的兜底一致）
        if ok and englishClass and (not canaccessvalue or canaccessvalue(englishClass)) then
            local classColor = RAID_CLASS_COLORS[englishClass]
            if classColor and classColor.WrapTextInColorCode then
                colored = classColor:WrapTextInColorCode(colored)
            end
        end
    end

    local display = "[" .. colored .. "]"
    if type(GetPlayerLink) == "function" then
        local ok, link = pcall(GetPlayerLink, name, display)
        if ok and type(link) == "string" and link ~= "" then
            return link
        end
    end
    return display
end

-- 组装一行日志文本。发送者部分由调用方准备好（自带一层方括号、颜色与链接），
-- 格式串里不再给它包方括号，否则会显示成两层「[[名字]]」。
-- channelName 是真实频道名（频道基名，如「交易」），有它就不显示「其它区域频道」
-- 这类种类名；老存档记录、说/喊/密语与机密值场景没有它，退回种类名。
function FilteredTab.FormatLine(timeText, reasonKey, reason, senderText, kind, text, channelName)
    local color = REASON_COLORS[reasonKey] or "|cffffffff"
    local channelText = ns.Locale.KIND_NAMES[kind] or tostring(kind or "?")
    if type(channelName) == "string" and channelName ~= "" then
        channelText = channelName
    end
    return string.format(
        ns.Locale.FILTERED_LOG_FORMAT,
        tostring(timeText or formatTime()),
        color .. tostring(reason) .. "|r",
        tostring(senderText or "?"),
        channelText,
        tostring(text or "")
    )
end

-- 写一行到窗口。窗口与存档记录的格式必须一致，因此统一走这里。
local function addLine(target, timeText, reasonKey, reason, senderText, kind, text, channelName)
    target:AddMessage(FilteredTab.FormatLine(timeText, reasonKey, reason, senderText, kind, text, channelName))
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
        -- 存档里存过格式化好的发送者文本就直接用（颜色与链接与当初一致）；
        -- 旧存档没有这个字段时按现在的规则重新生成。
        local senderText = entry.senderText
        if type(senderText) ~= "string" or senderText == "" then
            senderText = FilteredTab.BuildSenderText(entry.sender, entry.guid)
        end
        addLine(target, entry.timeText, entry.reasonKey, entry.reason, senderText,
            entry.channel, entry.text, entry.channelName)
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

    -- 该窗口默认只用于查看：隐藏输入框，避免玩家在窗口里按回车发消息。
    --
    -- 但不禁用输入框：点击记录里的发送者名字时，客户端会照正常聊天窗的流程
    -- 激活这个输入框并把密语目标写进去（ChatFrameUtil.ActivateChat → editBox:Show()），
    -- 输入框被禁用的话玩家就没法把密语正文打完，右键菜单那条路也会跟着受影响。
    if frame.editBox then
        frame.editBox:Hide()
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

    -- 发送者的 GUID：玩家键本身就是 GUID 时直接取到，
    -- 只有名字键时才需要查登记表。职业色与玩家链接都靠它。
    local guid = nil
    if ns.PlayerRegistry and ns.PlayerRegistry.GuidFromPid then
        guid = ns.PlayerRegistry.GuidFromPid(current, decision.senderKey)
    end
    local senderText = FilteredTab.BuildSenderText(decision.sender, guid)

    if target then
        -- 窗口显示条数与存档上限保持一致
        if target.SetMaxLines then
            target:SetMaxLines(limit)
        end
        addLine(target, timeText, decision.reasonKey, decision.reason, senderText,
            decision.kind, decision.text, decision.channelName)
    end

    -- 即使窗口创建失败也要记账，避免「记录」随界面故障一起丢失。
    -- timeText / reasonKey 为窗口重建后的回填服务（时间与原因颜色）；
    -- senderText 存格式化后的发送者（带颜色与链接），sender 存纯名字给预览用；
    -- channelName 存真实频道名（可能为 nil），回填时才能还原频道位。
    current.filteredLog[#current.filteredLog + 1] = {
        time = now,
        timeText = timeText,
        reasonKey = decision.reasonKey,
        channel = decision.kind,
        channelName = decision.channelName,
        sender = decision.sender,
        senderText = senderText,
        guid = guid,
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

-- 打开（而不是切换）过滤信息 tab。设置面板里的「打开过滤信息 tab」按钮用它：
-- 玩家点了按钮就一定看到窗口，不会因为窗口本来开着而被关掉。
function FilteredTab.Open()
    local target = FilteredTab.Ensure()
    if not target then
        return false
    end
    target:Show()
    local tab = _G[target:GetName() .. "Tab"]
    if tab then
        tab:Show()
    end
    return true
end

-- 取存档里的记录（最新的在最后）。设置面板用它做只读预览与原因计数。
function FilteredTab.GetLog()
    return db().filteredLog or {}
end

-- 取最近若干条记录，最新的排在最前面。设置面板的只读预览用它：
-- 存档里的记录是按时间往后追加的，玩家最关心的是刚刚被拦下的那几条。
function FilteredTab.GetRecent(limit)
    local log = FilteredTab.GetLog()
    local total = #log
    local count = math.min(total, math.max(limit or 0, 0))
    local recent = {}
    for index = 1, count do
        recent[index] = log[total - index + 1]
    end
    return recent
end

-- 按原因分类计数，用于设置面板的「拦截原因统计」。
-- 只统计存档里的记录，因此与预览条数无关：存档有多少就数多少。
function FilteredTab.CountByReason()
    local counts = {}
    local log = FilteredTab.GetLog()
    for i = 1, #log do
        local key = log[i].reasonKey
        if key then
            counts[key] = (counts[key] or 0) + 1
        end
    end
    return counts
end

-- 按「字」截断（中文按字算，不按字节），超长内容后面补省略号。
-- 设置面板的预览行空间有限，超长的发送者与消息内容要收一收。
function FilteredTab.TruncateChars(text, maxChars)
    if type(text) ~= "string" then
        return ""
    end
    local limit = maxChars or 0
    if limit <= 0 then
        return ""
    end
    local count = 0
    for index = 1, #text do
        local byte = string.byte(text, index)
        -- UTF-8 的续字节（10xxxxxx）不算独立的一个字
        if byte < 0x80 or byte >= 0xC0 then
            count = count + 1
            if count > limit then
                return string.sub(text, 1, index - 1) .. "…"
            end
        end
    end
    return text
end

-- 生成设置面板「只读预览」用的行数据：最新的在前，每行给出
-- 时间、原因文本（含颜色）、发送者与消息内容。
-- 这里只出数据，控件怎么摆由设置面板负责。
function FilteredTab.BuildPreview(limit, reasonChars, textChars)
    local recent = FilteredTab.GetRecent(limit)
    local rows = {}
    for index = 1, #recent do
        local entry = recent[index]
        rows[index] = {
            timeText = tostring(entry.timeText or ""),
            reason = FilteredTab.TruncateChars(entry.reason or entry.reasonKey or "", reasonChars or 12),
            color = REASON_COLORS[entry.reasonKey] or "",
            sender = tostring(entry.sender or "?"),
            text = FilteredTab.TruncateChars(entry.text or "", textChars or 40),
        }
    end
    return rows, #FilteredTab.GetLog()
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
