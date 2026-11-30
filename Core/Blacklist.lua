-- 黑名单查询。键为小写的完整玩家名，支持只填名字时的跨 realm 前缀匹配。
local M = {}

local Blacklist = M

local function normalizeKey(name)
    if type(name) ~= "string" then
        return nil
    end
    local trimmed = string.gsub(name, "^%s*(.-)%s*$", "%1")
    if trimmed == "" then
        return nil
    end
    return string.lower(trimmed)
end

function Blacklist.New(blacklistTable, options)
    local self = {
        entries = {},
        -- exactOnly 供白名单使用：只认完全相同的键，不做跨 realm 前缀扩展。
        exactOnly = options and options.exactOnly and true or false,
    }
    if type(blacklistTable) == "table" then
        for key, value in pairs(blacklistTable) do
            -- 与查询侧用同一套归一化：录入时带的首尾空白必须先去掉，
            -- 否则条目会留在列表里却永远匹配不上。
            local normalized = normalizeKey(key)
            if normalized then
                self.entries[normalized] = {
                    key = normalized,
                    name = (type(value) == "table" and value.name) or key,
                }
            end
        end
    end

    -- 实例方法挂在实例上，调用形式为 list:Contains(name)
    function self:Contains(fullName)
        local key = normalizeKey(fullName)
        if key == nil then
            return false
        end
        if self.entries[key] then
            return true
        end
        if self.exactOnly then
            return false
        end

        local dash = string.find(key, "-", 1, true)
        if dash then
            -- 输入的是完整名：只允许精确匹配，或黑名单里只存了角色名时的跨 realm 匹配
            local bare = string.sub(key, 1, dash - 1)
            return self.entries[bare] ~= nil
        end

        -- 输入的是角色名（不含 realm）：匹配任何以它开头且后面紧跟 '-' 的条目
        local prefix = key .. "-"
        for entryKey in pairs(self.entries) do
            if string.sub(entryKey, 1, #prefix) == prefix then
                return true
            end
        end
        return false
    end

    function self:Add(fullName, displayName)
        local key = normalizeKey(fullName)
        if key == nil then
            return false
        end
        if self.entries[key] then
            return false
        end
        self.entries[key] = { key = key, name = displayName or fullName }
        return true
    end

    function self:Remove(fullName)
        local key = normalizeKey(fullName)
        if key == nil or not self.entries[key] then
            return false
        end
        self.entries[key] = nil
        return true
    end

    function self:List()
        local list = {}
        for _, entry in pairs(self.entries) do
            list[#list + 1] = { key = entry.key, name = entry.name }
        end
        table.sort(list, function(a, b)
            if a.name == b.name then
                return a.key < b.key
            end
            return a.name < b.name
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
