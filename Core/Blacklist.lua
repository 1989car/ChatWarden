-- 名单查询。键是玩家唯一键（player id）：有 GUID 时是 GUID，
-- 没有 GUID 时是 "name:" + 小写完整名。
--
-- 名单只认精确身份：
--   - GUID 键命中即命中，玩家改名也不受影响；
--   - 只按名字登记的条目只和「同名同服」的玩家匹配。
-- 旧版「只填角色名就跨 realm 通配」的行为已按设计取消：
-- 同名不同服是不同的人，通配会拦错人。
local M = {}

local Blacklist = M

-- 键原样保留（只去首尾空白）：GUID 大小写敏感，只有名字键才由调用方做小写化。
local function normalizeKey(key)
    if type(key) ~= "string" then
        return nil
    end
    local trimmed = string.gsub(key, "^%s*(.-)%s*$", "%1")
    if trimmed == "" then
        return nil
    end
    return trimmed
end

-- 直接查名单原始表：热路径上每条消息都要问一次「这个玩家在名单里吗」。
--
-- 旧实现是每条消息 Blacklist.New(db.blacklist)，逐条 trim、逐条建表，
-- 在 60 条黑名单 + 30 条白名单时是每条消息几百微秒的最大头。
-- 这里改成直接查表，O(1)。
--
-- 语义与快照版 Contains 完全一致：只要键存在就算命中（值是 false 也算命中）。
-- 前提是名单键已归一（去首尾空白）：写入侧用的都是玩家唯一键
-- （PlayerRegistry.PlayerId / NameId），本身就是去好空白的；
-- 手改过的配置由 Storage.EnsureDefaults 在加载时统一归一。
function Blacklist.Contains(listTable, pid, fallbackPid)
    if type(listTable) ~= "table" then
        return false
    end
    if pid ~= nil and listTable[pid] ~= nil then
        return true
    end
    if fallbackPid ~= nil and listTable[fallbackPid] ~= nil then
        return true
    end
    return false
end

function Blacklist.New(listTable)
    local self = {
        entries = {},
    }
    if type(listTable) == "table" then
        for key, value in pairs(listTable) do
            -- 与查询侧用同一套归一化：录入时带的首尾空白必须先去掉，
            -- 否则条目会留在列表里却永远匹配不上。
            local normalized = normalizeKey(key)
            if normalized then
                self.entries[normalized] = {
                    key = normalized,
                    name = (type(value) == "table" and value.name) or key,
                    fullName = (type(value) == "table" and value.fullName) or nil,
                    guid = (type(value) == "table" and value.guid) or nil,
                }
            end
        end
    end

    -- 实例方法挂在实例上，调用形式为 list:Contains(pid, fallbackPid)
    -- pid 是玩家的唯一键；fallbackPid 是「只按名字登记」的键，
    -- 用来让按名字加进来的条目也能命中已知身份的同一个玩家。
    function self:Contains(pid, fallbackPid)
        if pid and self.entries[pid] then
            return true
        end
        if fallbackPid and self.entries[fallbackPid] then
            return true
        end
        return false
    end

    function self:Add(pid, displayName, fullName, guid)
        local key = normalizeKey(pid)
        if key == nil then
            return false
        end
        if self.entries[key] then
            return false
        end
        self.entries[key] = {
            key = key,
            name = displayName or fullName or key,
            fullName = fullName,
            guid = guid,
        }
        return true
    end

    function self:Remove(pid)
        local key = normalizeKey(pid)
        if key == nil or not self.entries[key] then
            return false
        end
        self.entries[key] = nil
        return true
    end

    function self:List()
        local list = {}
        for _, entry in pairs(self.entries) do
            list[#list + 1] = {
                key = entry.key,
                name = entry.name,
                fullName = entry.fullName,
                guid = entry.guid,
            }
        end
        table.sort(list, function(a, b)
            if a.name ~= b.name then
                return a.name < b.name
            end
            if (a.fullName or "") ~= (b.fullName or "") then
                return (a.fullName or "") < (b.fullName or "")
            end
            return a.key < b.key
        end)
        return list
    end

    return self
end

local _, addonNS = ...
if addonNS then
    addonNS.Blacklist = M
end

return M
