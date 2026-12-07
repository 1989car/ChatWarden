-- WoW 聊天载荷适配：把聊天事件参数（arg1..arg14）翻译成插件内部概念。
--
-- 这是 ChatHook 里所有「触碰游戏 API / 载荷机密值」的代码的归属地：
-- 机密值保护、发送者规范化、豁免查询、频道判定。过滤管线本身
-- （去重、判定、通知）留在 API/ChatHook.lua，不接触这些全局。
--
-- 双环境文件：游戏里由 .toc 加载（... 是插件私有表），
-- 离线测试由 loadModuleWithNS 加载。全局函数（canaccessvalue、
-- C_ChatInfo 等）取不到时都走保守路径。
local _, ns = ...
ns = ns or {}

ns.ChatPayload = ns.ChatPayload or {}

local ChatPayload = ns.ChatPayload

-- 载荷里的 GUID 在聊天锁定期间可能是机密值，对它做任何字符串操作都可能报错。
-- 先确认可访问再用；取不到就按「没有身份」处理，退回名字键。
function ChatPayload.AccessibleGuid(guid)
    if type(guid) ~= "string" then
        return nil
    end
    if canaccessvalue and not canaccessvalue(guid) then
        return nil
    end
    if guid == "" then
        return nil
    end
    return guid
end

-- 读取并规范化发送者信息。
-- 载荷 arg2 是带 realm 的完整名，arg12 是发送者 GUID。
-- 返回三个值：玩家唯一键（pid）、完整名（显示用，跨服玩家带 realm 后缀）、短名（去掉 realm）。
-- 内部一律用 pid 做键，前台一律用完整名显示——这样同名不同服的玩家在列表里分得开。
function ChatPayload.NormalizeSender(rawName, guid)
    if type(rawName) ~= "string" or rawName == "" then
        return nil, nil, nil
    end
    local shortName = rawName
    if Ambiguate then
        shortName = Ambiguate(rawName, "none")
    else
        local dash = string.find(shortName, "-", 1, true)
        if dash then
            shortName = string.sub(shortName, 1, dash - 1)
        end
    end
    local pid = ns.PlayerRegistry and ns.PlayerRegistry.PlayerId(ChatPayload.AccessibleGuid(guid), rawName) or nil
    if not pid then
        return nil, nil, nil
    end
    return pid, rawName, shortName
end

-- 队伍 / 团队成员判定。UnitInParty / UnitInRaid 接受的是 unitToken（"party1"、"raid3"），
-- 传玩家名恒为 false，因此只能用载荷里的 GUID 逐个比对。
local function isGroupMemberByGUID(guid)
    if type(guid) ~= "string" or guid == "" or not canaccessvalue(guid) then
        return false
    end
    if IsInRaid and IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            if UnitGUID("raid"..i) == guid then return true end
        end
    elseif IsInGroup and IsInGroup() then
        for i = 1, GetNumGroupMembers() do
            if UnitGUID("party"..i) == guid then return true end
        end
    end
    return false
end

-- 判断发送者是否属于豁免对象。
-- 好友判定用 pcall 兜住「社交系统未加载」的情况；队伍与团队统一算「队友」。
function ChatPayload.SenderExemptions(shortName, guid)
    local info = { isFriend = false, isGuildMember = false, isPartyMember = false, isRaidMember = false }
    local inGroup = isGroupMemberByGUID(guid)
    info.isPartyMember = inGroup
    info.isRaidMember = inGroup
    if not shortName then
        return info
    end
    if C_FriendList and C_FriendList.IsFriend and guid then
        local ok, result = pcall(C_FriendList.IsFriend, guid)
        info.isFriend = (ok and result) and true or false
    end
    if C_GuildInfo and C_GuildInfo.MemberExistsByName then
        local ok, result = pcall(C_GuildInfo.MemberExistsByName, shortName)
        info.isGuildMember = (ok and result) and true or false
    end
    return info
end

-- 频道上下文：由 zoneChannelID 与 GetChannelInfoFromIdentifier 判定
function ChatPayload.ChannelContext(zoneChannelID, channelBaseName)
    local context = { isGeneralChannel = false, isCustomChannel = false }
    -- 频道基名（综合、交易、自定义频道名……）可读时随上下文带出，过滤信息窗口的
    -- 频道位用它代替「其它区域频道」这类种类名。机密值上不能读内容，与
    -- AccessibleGuid 同一套守卫顺序：先 type 再 canaccessvalue，通过后才比对空串。
    if type(channelBaseName) == "string"
            and (not canaccessvalue or canaccessvalue(channelBaseName))
            and channelBaseName ~= "" then
        context.channelName = channelBaseName
    end
    if type(zoneChannelID) == "number" and zoneChannelID > 0 and C_ChatInfo then
        local generalID = C_ChatInfo.GetGeneralChannelID()
        if generalID and zoneChannelID == generalID then
            context.isGeneralChannel = true
            return context
        end
    end
    if type(channelBaseName) == "string" and channelBaseName ~= "" and C_ChatInfo then
        local info = C_ChatInfo.GetChannelInfoFromIdentifier(channelBaseName)
        if info and info.channelType == Enum.PermanentChatChannelType.Custom then
            context.isCustomChannel = true
        end
    end
    return context
end

return ChatPayload
