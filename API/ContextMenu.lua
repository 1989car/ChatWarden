-- 玩家菜单：把发言玩家加入黑名单或关键词列表。
--
-- 聊天里的右键菜单由暴雪的好友框架弹出：FriendsFrame_ShowDropdown 组好 contextData
-- 后调用 UnitPopup_OpenMenu("FRIEND"/"FRIEND_OFFLINE", contextData)，
-- 建出的菜单根描述符 tag 为 "MENU_UNIT_FRIEND" / "MENU_UNIT_FRIEND_OFFLINE"
-- （UnitPopupShared.lua:110）。Menu.ModifyMenu 对这些 tag 的后续菜单持续生效
-- （Menu.lua:2767-2788 会同时处理已生成与将来生成的菜单），因此不需要自己弹菜单。
local _, ns = ...

ns.ContextMenu = ns.ContextMenu or {}

local ContextMenu = ns.ContextMenu

local registered = false

-- 在线与离线好友共用一套菜单内容
local MENU_TAGS = { "MENU_UNIT_FRIEND", "MENU_UNIT_FRIEND_OFFLINE" }

local function addToBlacklist(name)
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    db.blacklist[string.lower(name)] = { name = name, addedAt = ns.ChatHook.Now() }
    ns.SettingsPanel.RebuildLists()
end

local function addToWhitelist(name)
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    -- 白名单只做精确匹配，因此这里保留完整名（含 realm），
    -- 与黑名单「只填角色名即跨服」的语义刻意不同。
    db.whitelist[string.lower(name)] = { name = name, addedAt = ns.ChatHook.Now() }
    ns.SettingsPanel.RebuildLists()
end

local function addToKeywords(name)
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    db.keywords[name] = db.keywords[name] or { type = "包含", builtin = false }
    ns.SettingsPanel.RebuildLists()
end

-- 回调签名由 Menu.ModifyMenu 决定：callback(ownerRegion, rootDescription, contextData)
local function modifyPlayerMenu(ownerRegion, rootDescription, contextData)
    if not rootDescription or type(contextData) ~= "table" then
        return
    end
    -- contextData.name 是带 realm 的完整名（可能是「名字-Realm」），空值时无法定位玩家
    local name = contextData.name
    if type(name) ~= "string" or name == "" then
        return
    end

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_BLACKLIST, function()
        addToBlacklist(name)
    end)

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_WHITELIST, function()
        addToWhitelist(name)
    end)

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_KEYWORD, function()
        addToKeywords(name)
    end)
end

function ContextMenu.Register()
    if registered then
        return
    end
    for _, tag in ipairs(MENU_TAGS) do
        Menu.ModifyMenu(tag, modifyPlayerMenu)
    end
    registered = true
end
