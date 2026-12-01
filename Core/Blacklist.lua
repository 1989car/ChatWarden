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
