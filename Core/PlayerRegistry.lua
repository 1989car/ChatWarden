-- 玩家身份登记表：GUID 与玩家名的对应关系。
--
-- 插件内部用 GUID 作为玩家唯一键：改名不换键，名单因此不会被「改名」绕过，
-- 同名的不同玩家也能区分开。拿不到 GUID 时（NPC、系统消息、部分战网密语）
-- 退回「name: + 小写完整名」，同样不随改名漂移。
--
-- 登记表额外承担三件事：
--   1. 用玩家名反查身份——设置面板里手打名字就能定位到具体角色；
--   2. 记住玩家用过的名字——改名后仍能认出同一个人，并把旧评分合并过来；
--   3. 区分同名的不同玩家——跨服玩家带 realm 后缀，完整名天然不重复。
--
-- 存档结构：
--   db.players[pid] = { guid = , name = , fullName = , lastSeen = , aliases = { } }
--   db.playerNames[小写完整名] = { [pid] = true }
--
-- 不依赖任何游戏 API。
local M = {}

local PlayerRegistry = M

-- 拿不到 GUID 时的键前缀。和 GUID 形态区分开，也和历史版本的「小写名字」键区分开。
local NAME_PREFIX = "name:"

-- 登记表容量上限。超出后按最后出现时间淘汰最久没出现的玩家，
-- 避免存档被大量只出现过一次的陌生玩家撑大。
local MAX_PLAYERS = 500

-- 每个玩家最多保留的历史名字数（改名前用过的名字）。
local MAX_ALIASES = 6

-- 去掉首尾空白。热路径上每条消息要规范化好几次名字，
-- 用一次 string.find 完成（比 gsub 少一趟替换流程），命中整串时不产生新字符串。
local function trim(text)
    if type(text) ~= "string" then
        return nil
    end
    local _, _, trimmed = string.find(text, "^%s*(.-)%s*$")
    if trimmed == nil or trimmed == "" then
        return nil
    end
    return trimmed
end

-- 玩家唯一键：有 GUID 用 GUID，没有 GUID 用 "name:" + 小写完整名。
-- GUID 原样保留大小写——它是客户端给的稳定标识，没有大小写歧义。
function PlayerRegistry.PlayerId(guid, fullName)
    local trimmedGuid = trim(guid)
    if trimmedGuid then
        return trimmedGuid
    end
    local name = trim(fullName)
    if not name then
        return nil
    end
    return NAME_PREFIX .. string.lower(name)
end

-- 只按名字登记时用的键。与 PlayerId(nil, fullName) 等价。
function PlayerRegistry.NameId(fullName)
    local name = trim(fullName)
    if not name then
        return nil
    end
    return NAME_PREFIX .. string.lower(name)
end

-- 判断键是不是玩家唯一键。历史版本用「小写玩家名」当键，
-- 这类键在新模型里永远匹配不上，迁移时会被丢弃。
function PlayerRegistry.IsPlayerKey(key)
    local trimmed = trim(key)
    if not trimmed then
        return false
    end
    if string.sub(trimmed, 1, #NAME_PREFIX) == NAME_PREFIX then
        return true
    end
    -- GUID 形态：Player-1234-0000ABCD（生物是 Creature-0-1234-...）
    return string.match(trimmed, "^[%a]+%-%d+%-%d") ~= nil
end

-- 登记一次观测到的玩家：更新名字、记住别名、刷新最后出现时间。
-- 返回 pid 与登记记录；无法确定身份时返回 nil。
-- pid 可由调用方传入：调用方通常已经算过一次（聊天过滤里就是），
-- 传进来可以省掉一次重复的规范化。
function PlayerRegistry.Touch(db, guid, fullName, shortName, now, pid)
    if type(db) ~= "table" then
        return nil
    end
    local full = trim(fullName)
    if not full then
        return nil
    end
    local trimmedGuid = trim(guid)
    local resolvedPid = pid
    if not resolvedPid then
        resolvedPid = PlayerRegistry.PlayerId(trimmedGuid, full)
    end
    if not resolvedPid then
        return nil
    end
    pid = resolvedPid
    db.players = type(db.players) == "table" and db.players or {}
    db.playerNames = type(db.playerNames) == "table" and db.playerNames or {}

    local record = db.players[pid]
    local isNew = type(record) ~= "table"
    if isNew then
        record = { aliases = {} }
        db.players[pid] = record
    end
    if type(record.aliases) ~= "table" then
        record.aliases = {}
    end

    if trimmedGuid then
        record.guid = trimmedGuid
    end
    record.fullName = full
    record.name = trim(shortName) or record.name or full
    record.lastSeen = now or record.lastSeen or 0

    -- 名字别名：记住玩家用过的每个名字，改名后仍能认出同一个人。
    local lowered = string.lower(full)
    local known = false
    for _, alias in ipairs(record.aliases) do
        if alias == lowered then
            known = true
            break
        end
    end
    if not known then
        record.aliases[#record.aliases + 1] = lowered
        while #record.aliases > MAX_ALIASES do
            table.remove(record.aliases, 1)
        end
    end

    -- 名字索引：用于「用名字反查身份」。
    local bucket = db.playerNames[lowered]
    if type(bucket) ~= "table" then
        bucket = {}
        db.playerNames[lowered] = bucket
    end
    bucket[pid] = true

    if isNew then
        PlayerRegistry.Prune(db)
    end
    return pid, record
end

-- 从玩家键取 GUID。
-- 键本身就是 GUID 时直接返回；「name:」开头的名字键要查登记表（登记过才有 GUID）。
-- 用途：过滤信息窗口要给发送者名字上职业色并做成玩家链接，两样都需要 GUID。
function PlayerRegistry.GuidFromPid(db, pid)
    if type(pid) ~= "string" or pid == "" then
        return nil
    end
    if string.sub(pid, 1, #NAME_PREFIX) ~= NAME_PREFIX then
        return pid
    end
    local record = PlayerRegistry.Get(db, pid)
    return record and record.guid or nil
end

-- 取登记记录。
function PlayerRegistry.Get(db, pid)
    if type(db) ~= "table" or type(db.players) ~= "table" then
        return nil
    end
    local record = db.players[pid]
    if type(record) ~= "table" then
        return nil
    end
    return record
end

-- 删掉一个玩家登记（连带清理名字索引）。
function PlayerRegistry.Forget(db, pid)
    if type(db) ~= "table" or type(db.players) ~= "table" then
        return false
    end
    if db.players[pid] == nil then
        return false
    end
    db.players[pid] = nil
    if type(db.playerNames) == "table" then
        for lowered, bucket in pairs(db.playerNames) do
            if type(bucket) == "table" and bucket[pid] then
                bucket[pid] = nil
                if next(bucket) == nil then
                    db.playerNames[lowered] = nil
                end
            end
        end
    end
    return true
end

-- 容量超限时淘汰最久没出现的玩家。返回淘汰数量。
function PlayerRegistry.Prune(db)
    if type(db) ~= "table" or type(db.players) ~= "table" then
        return 0
    end
    local count = 0
    for _ in pairs(db.players) do
        count = count + 1
    end
    if count <= MAX_PLAYERS then
        return 0
    end

    local list = {}
    for pid, record in pairs(db.players) do
        list[#list + 1] = { pid = pid, lastSeen = (type(record) == "table" and record.lastSeen) or 0 }
    end
    table.sort(list, function(a, b)
        if a.lastSeen == b.lastSeen then
            return a.pid < b.pid
        end
        return a.lastSeen < b.lastSeen
    end)

    -- 多淘汰一点，避免每来一个新玩家就触发一次淘汰
    local target = count - MAX_PLAYERS + math.floor(MAX_PLAYERS / 10)
    local removed = 0
    while target > 0 and #list > 0 do
        local oldest = table.remove(list, 1)
        PlayerRegistry.Forget(db, oldest.pid)
        removed = removed + 1
        target = target - 1
    end
    return removed
end

-- 按完整名精确查找玩家键，返回命中的 pid 列表（可能多个）。
function PlayerRegistry.FindByFullName(db, fullName)
    local result = {}
    local name = trim(fullName)
    if not name or type(db) ~= "table" or type(db.playerNames) ~= "table" then
        return result
    end
    local bucket = db.playerNames[string.lower(name)]
    if type(bucket) == "table" then
        for pid in pairs(bucket) do
            result[#result + 1] = pid
        end
    end
    table.sort(result)
    return result
end

-- 用玩家名反查身份。
-- 返回 { status = "ok" | "ambiguous" | "unknown", pid = , record = , candidates = }。
--
-- 「张三」这种只写了角色名的输入会同时匹配「张三-甲」「张三-乙」——
-- 同名不同服必须让用户补服务器名，否则会拦错人。因此多个候选一律判为 ambiguous。
function PlayerRegistry.Resolve(db, text)
    local name = trim(text)
    if not name then
        return { status = "unknown" }
    end
    if type(db) ~= "table" or type(db.playerNames) ~= "table" then
        return { status = "unknown" }
    end

    -- 直接给了 GUID
    if string.sub(name, 1, #NAME_PREFIX) ~= NAME_PREFIX and PlayerRegistry.IsPlayerKey(name) then
        local record = PlayerRegistry.Get(db, name)
        if record then
            return { status = "ok", pid = name, record = record }
        end
        return { status = "unknown" }
    end

    local lowered = string.lower(name)
    local pids = {}
    local seen = {}

    local function collect(bucket)
        if type(bucket) ~= "table" then
            return
        end
        for pid in pairs(bucket) do
            if not seen[pid] then
                seen[pid] = true
                pids[#pids + 1] = pid
            end
        end
    end

    collect(db.playerNames[lowered])
    -- 同名的跨服玩家也算候选：只填角色名时说不清指的是哪个服
    local prefix = lowered .. "-"
    for candidateName, bucket in pairs(db.playerNames) do
        if string.sub(candidateName, 1, #prefix) == prefix then
            collect(bucket)
        end
    end

    if #pids == 0 then
        return { status = "unknown" }
    end
    table.sort(pids)
    if #pids > 1 then
        return { status = "ambiguous", candidates = pids }
    end
    return { status = "ok", pid = pids[1], record = PlayerRegistry.Get(db, pids[1]) }
end

-- 旧版评分记录按「小写完整名」索引，这里给出该玩家可能对应旧键的集合：
-- 当前名字，加上他用过的历史名字（改名后旧记录就落在其中）。
function PlayerRegistry.LegacyScoreKeys(db, pid, fullName)
    local keys = {}
    if type(fullName) == "string" and fullName ~= "" then
        keys[1] = string.lower(fullName)
    end
    local record = PlayerRegistry.Get(db, pid)
    if record then
        local aliases = record.aliases
        if type(aliases) == "table" then
            for i = 1, #aliases do
                local alias = aliases[i]
                if type(alias) == "string" and alias ~= "" then
                    local lowered = string.lower(alias)
                    -- 别名之间互不重复（Touch 保证），只需跳过与当前全名相同的那一个。
                    -- 即使存档里有重复别名也不影响结果：合并后旧记录会被删掉。
                    if lowered ~= keys[1] then
                        keys[#keys + 1] = lowered
                    end
                end
            end
        end
    end
    return keys
end

-- 玩家键值升级为 GUID 后，历史存档里「用小写名字当键」的名单条目永远匹配不上，
-- 留着只会让用户以为名单还在生效。直接丢弃，并返回丢弃数量：
-- { blacklist = n, whitelist = n }。
function PlayerRegistry.NormalizeIdentity(db)
    local dropped = { blacklist = 0, whitelist = 0 }
    if type(db) ~= "table" then
        return dropped
    end
    for _, field in ipairs({ "blacklist", "whitelist" }) do
        local list = db[field]
        if type(list) == "table" then
            for key in pairs(list) do
                if not PlayerRegistry.IsPlayerKey(key) then
                    list[key] = nil
                    dropped[field] = dropped[field] + 1
                end
            end
        end
    end
    return dropped
end

-- 把「只按名字登记」的名单条目升级成 GUID 条目。
-- 聊天里右键添加时拿不到 GUID，只能按名字记；等这个玩家再次发言拿到 GUID 后，
-- 把条目换成 GUID 键——之后他改名也不会从名单里脱身。
-- 返回升级的条目数。
function PlayerRegistry.UpgradeNameEntries(db, pid, fullName, guid)
    if type(db) ~= "table" or type(guid) ~= "string" or guid == "" then
        return 0
    end
    local namePid = PlayerRegistry.NameId(fullName)
    if not namePid then
        return 0
    end
    local upgraded = 0
    for _, field in ipairs({ "blacklist", "whitelist" }) do
        local list = db[field]
        if type(list) == "table" and type(list[namePid]) == "table" then
            local entry = list[namePid]
            if list[pid] == nil then
                list[pid] = {
                    name = entry.fullName or entry.name or fullName,
                    fullName = entry.fullName or fullName,
                    guid = guid,
                    addedAt = entry.addedAt,
                }
            end
            list[namePid] = nil
            upgraded = upgraded + 1
        end
    end
    return upgraded
end

local _, addonNS = ...
if addonNS then
    addonNS.PlayerRegistry = M
end

return M
