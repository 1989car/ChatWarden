-- 聊天消息右键菜单：把发言玩家加入黑名单或关键词列表。
local _, ns = ...

ns.ContextMenu = ns.ContextMenu or {}

local ContextMenu = ns.ContextMenu

local registered = false

-- 聊天里的玩家链接形如：
--   player:名字-Realm
--   player:名字-Realm:lineID:chatType:chatTarget
local function parsePlayerName(link)
    if type(link) ~= "string" then
        return nil
    end
    local linkType, options = string.match(link, "^([^:]+):(.+)$")
    if linkType ~= "player" then
        return nil
    end
    local name = string.match(options, "^([^:]+)")
    if not name or name == "" then
        return nil
    end
    return name
end

-- EventRegistry 的回调第一个参数是注册者 owner（未显式指定时是内部生成的 ID），
-- 之后才是 TriggerEvent 的实际参数：chatFrame, link, text, button。
local function onHyperlinkClick(owner, chatFrame, link, text, button)
    if button ~= "RightButton" then
        return
    end
    local playerName = parsePlayerName(link)
    if not playerName then
        return
    end

    MenuUtil.CreateContextMenu(chatFrame, function(owner, rootDescription)
        rootDescription:SetTag("MENU_CHATWARDEN_PLAYER")
        rootDescription:CreateTitle(playerName)

        rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_BLACKLIST, function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            db.blacklist[string.lower(playerName)] = { name = playerName, addedAt = ns.ChatHook.Now() }
            ns.SettingsPanel.RebuildLists()
        end)

        rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_KEYWORD, function()
            local db = ns.Storage.GetDB()
            ns.Storage.EnsureDefaults(db)
            db.keywords[playerName] = db.keywords[playerName] or { type = "包含", builtin = false }
            ns.SettingsPanel.RebuildLists()
        end)
    end)
end

function ContextMenu.Register()
    if registered then
        return
    end
    EventRegistry:RegisterCallback("ChatFrame.OnHyperlinkClick", onHyperlinkClick)
    registered = true
end
