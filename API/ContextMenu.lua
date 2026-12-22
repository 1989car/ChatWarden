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

local function addToList(field, name, guid)
    -- 引导已完成字段补齐，写名单走 ListEditor，无需再跑全量归一化
    local db = ns.Storage.GetDB()
    -- 身份解析（GUID 优先 → 完整名反查 → 只按名字登记）、身份表登记与条目构造
    -- 都收在 Core/ListEditor.AddFromContextMenu：与设置面板共用一套条目结构。
    local pid = ns.ListEditor.AddFromContextMenu(db, field, name, guid, ns.ChatHook.Now())
    if pid then
        ns.SettingsPanel.RebuildLists()
    end
end

local function addToBlacklist(name, guid)
    addToList("blacklist", name, guid)
end

local function addToWhitelist(name, guid)
    addToList("whitelist", name, guid)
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
    -- 好友框架会带上 GUID；聊天里右键玩家链接没有 GUID，此时走登记表反查。
    local guid = contextData.guid

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_BLACKLIST, function()
        addToBlacklist(name, guid)
    end)

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_WHITELIST, function()
        addToWhitelist(name, guid)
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
