-- 名单条目（黑名单/白名单/评分记录）的增删构造：纯逻辑，无游戏 API。
--
-- 条目结构 {name, fullName, guid, addedAt} 原来在三处各写一份
-- （设置面板的黑/白名单与评分一键拉黑、右键菜单），字段一旦变化要改三处。
-- 现在收在这里：写入方只说「往哪个名单、以什么身份、什么时候」，条目长什么样是本模块的事。
--
-- 名单只认精确身份（与 Core/Blacklist.lua 的查询语义一致）：
-- 键是玩家唯一键（GUID 或 "name:小写完整名"），GUID 键命中不受改名影响，
-- 名字键只和同名同服的玩家匹配。
local M = {}

local ListEditor = M

local _, addonNS = ...

-- 设置面板输入框里的名字 → 可入名单的玩家键。
-- 返回 pid、显示名、错误码（nil 表示成功）：
--   unknown   —— 没见过这个名字，无法定位到具体角色
--   ambiguous —— 同名但分属不同服务器，需要用户补服务器名
function ListEditor.ResolveInput(db, text)
    local registry = addonNS and addonNS.PlayerRegistry
    if not registry then
        return nil, nil, "unknown"
    end
    local resolved = registry.Resolve(db, text)
    if resolved.status ~= "ok" then
        return nil, nil, resolved.status
    end
    local record = resolved.record
    local displayName = (record and record.fullName) or text
    return resolved.pid, displayName, nil
end

-- 把玩家键写入指定名单。db[field] 必须已存在（Storage.EnsureDefaults 保证）。
-- GUID 由登记表反查（PlayerRegistry.GuidFromPid）：GUID 键直接就是 GUID，
-- 名字键登记过才有。now 由调用方传（时间来源属于调用方，测试可以注入固定值）。
function ListEditor.AddPlayer(db, field, pid, displayName, now)
    if type(db) ~= "table" or type(field) ~= "string"
        or type(db[field]) ~= "table" or type(pid) ~= "string" or pid == "" then
        return false
    end
    local guid = nil
    local registry = addonNS and addonNS.PlayerRegistry
    if registry then
        guid = registry.GuidFromPid(db, pid)
    end
    if type(displayName) ~= "string" or displayName == "" then
        displayName = pid
    end
    db[field][pid] = {
        name = displayName,
        fullName = displayName,
        guid = guid,
        addedAt = now or 0,
    }
    return true
end

-- 从名单里删一条。键不存在不算错误也不报错：UI 的删除按钮总是对着列表里的条目。
function ListEditor.RemovePlayer(db, field, key)
    if type(db) ~= "table" or type(field) ~= "string" or type(db[field]) ~= "table" then
        return false
    end
    if db[field][key] == nil then
        return false
    end
    db[field][key] = nil
    return true
end

-- 评分列表的一键拉黑：评分记录的键就是玩家键，名字就是显示名。
function ListEditor.BlacklistScoreEntry(db, item, now)
    if type(item) ~= "table" or type(item.key) ~= "string" or item.key == "" then
        return false
    end
    local displayName = type(item.name) == "string" and item.name or nil
    return ListEditor.AddPlayer(db, "blacklist", item.key, displayName, now)
end

-- 清空全部评分记录。恢复按钮只重置这一张表，不动名单和关键词。
function ListEditor.ResetScores(db)
    if type(db) ~= "table" then
        return false
    end
    db.scores = {}
    return true
end

-- 定位右键菜单给出的这个玩家，返回 pid。
-- 优先用菜单自带的 GUID（好友框架会带上），没有就用玩家登记表按完整名反查，
-- 再没有就退回「只按名字登记」——这种条目同名同服才算命中。
local function resolveIdentity(registry, db, name, guid)
    if type(guid) == "string" and guid ~= "" then
        local pid = registry.PlayerId(guid, name)
        if pid then
            return pid
        end
    end
    local matches = registry.FindByFullName(db, name)
    if #matches == 1 then
        return matches[1]
    end
    return registry.NameId(name)
end

-- 右键菜单入名单：GUID 先登记进身份表（名字 → GUID 的映射因此在入名单之前就有了，
-- 之后在设置面板里直接输入这个名字也能定位到同一个角色），再解析身份、构造条目。
-- 返回写入的玩家键；定位不到身份时返回 nil（宁可不加，也不加一条「可能命中很多人」的条目）。
function ListEditor.AddFromContextMenu(db, field, name, guid, now)
    if type(db) ~= "table" or type(field) ~= "string" or type(db[field]) ~= "table"
        or type(name) ~= "string" or name == "" then
        return nil
    end
    local registry = addonNS and addonNS.PlayerRegistry
    if not registry then
        return nil
    end
    now = now or 0
    if type(guid) == "string" and guid ~= "" then
        local shortName = name
        local dash = string.find(shortName, "-", 1, true)
        if dash then
            shortName = string.sub(shortName, 1, dash - 1)
        end
        registry.Touch(db, guid, name, shortName, now)
    end
    local pid = resolveIdentity(registry, db, name, guid)
    if not pid then
        return nil
    end
    ListEditor.AddPlayer(db, field, pid, name, now)
    return pid
end

if addonNS then
    addonNS.ListEditor = M
end

return M
