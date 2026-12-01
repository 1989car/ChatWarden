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

-- 定位右键菜单里的这个玩家，返回 pid 与 GUID。
-- 优先用菜单自带的 GUID（好友框架会带上），没有就用玩家登记表按完整名反查，
-- 再没有就退回「只按名字登记」——这种条目同名同服才算命中。
local function resolveIdentity(db, name, guid)
    if ns.PlayerRegistry then
        if type(guid) == "string" and guid ~= "" then
            local pid = ns.PlayerRegistry.PlayerId(guid, name)
            if pid then
                return pid, guid
            end
        end
        local matches = ns.PlayerRegistry.FindByFullName(db, name)
        if #matches == 1 then
            local record = ns.PlayerRegistry.Get(db, matches[1])
            return matches[1], record and record.guid
        end
        return ns.PlayerRegistry.NameId(name), nil
    end
    if type(guid) == "string" and guid ~= "" then
        return guid, guid
    end
    return "name:" .. string.lower(name), nil
end

local function addToList(field, name, guid)
    local db = ns.Storage.GetDB()
    ns.Storage.EnsureDefaults(db)
    -- 菜单给出的 GUID 先登记进身份表：名字 → GUID 的映射因此在入名单之前就有了，
    -- 之后在设置面板里直接输入这个名字也能定位到同一个角色。
    if ns.PlayerRegistry and type(guid) == "string" and guid ~= "" then
        local shortName = name
        local dash = string.find(shortName, "-", 1, true)
        if dash then
            shortName = string.sub(shortName, 1, dash - 1)
        end
        ns.PlayerRegistry.Touch(db, guid, name, shortName, ns.ChatHook.Now())
    end
    local pid, resolvedGuid = resolveIdentity(db, name, guid)
    if not pid then
        return
    end
    db[field][pid] = {
        name = name,
        fullName = name,
        guid = resolvedGuid,
        addedAt = ns.ChatHook.Now(),
    }
    ns.SettingsPanel.RebuildLists()
end

local function addToBlacklist(name, guid)
    addToList("blacklist", name, guid)
end

local function addToWhitelist(name, guid)
    addToList("whitelist", name, guid)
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
    -- 好友框架会带上 GUID；聊天里右键玩家链接没有 GUID，此时走登记表反查。
    local guid = contextData.guid

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_BLACKLIST, function()
        addToBlacklist(name, guid)
    end)

    rootDescription:CreateButton(ns.Locale.CONTEXT_ADD_WHITELIST, function()
        addToWhitelist(name, guid)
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
