-- 存档结构、默认值与版本迁移。不依赖任何游戏 API。
local M = {}

local Storage = M

Storage.CURRENT_VERSION = 2

-- 内置词按确定性分两类：
-- block 只收「几乎只出现在广告里」的词；score 是交易/组队频道的日常词，
-- 命中后按 weight 计入评分，由阈值与衰减决定是否屏蔽。
-- 只读：消费方不得修改本数组，否则会污染模块状态。
Storage.BUILTIN_KEYWORDS = {
    { word = "代练", action = "block" },
    { word = "代打", action = "block" },
    { word = "工作室", action = "block" },
    { word = "外挂", action = "block" },
    { word = "脚本", action = "block" },
    { word = "代售", action = "block" },
    { word = "秒团", action = "block" },
    { word = "招募", action = "score", weight = 2 },
    { word = "收徒", action = "score", weight = 2 },
    { word = "拉人", action = "score", weight = 2 },
    { word = "出售", action = "score", weight = 2 },
    { word = "带本", action = "score", weight = 2 },
    { word = "带刷", action = "score", weight = 2 },
    { word = "私聊我", action = "score", weight = 2 },
}

local BUILTIN_BY_NAME = {}
for _, record in ipairs(Storage.BUILTIN_KEYWORDS) do
    BUILTIN_BY_NAME[record.word] = record
end

local DEFAULT_CHANNEL_FLAGS = {
    general = true,      -- 综合频道
    zone = true,         -- 其它区域频道（交易、寻求组队等）
    custom = true,       -- 自定义频道
    say = true,          -- 说
    yell = true,         -- 喊
    whisper = true,      -- 密语
}

local DEFAULT_SETTINGS = {
    enabled = true,
    keywordEnabled = true,
    scoreEnabled = true,
    filteredTabEnabled = true,
    threshold = 20,
    halfLifeMinutes = 30,
    exemptFriends = true,
    keywordCountsAsScore = true,
    logLimit = 200,
    channels = DEFAULT_CHANNEL_FLAGS,
}

function Storage.CopyDefaults()
    local copy = {}
    for key, value in pairs(DEFAULT_SETTINGS) do
        if type(value) == "table" then
            local inner = {}
            for k, v in pairs(value) do
                inner[k] = v
            end
            copy[key] = inner
        else
            copy[key] = value
        end
    end
    return copy
end

-- 把 v1 存档的关键词补上动作字段。只写 action / weight，绝不覆盖 type：
-- 用户可能把内置词改成了「整词」，那是他的选择。
-- 返回被迁移的条目数，便于测试与后续诊断。
function Storage.Migrate(db, fromVersion)
    if type(db) ~= "table" or (tonumber(fromVersion) or 1) >= Storage.CURRENT_VERSION then
        return 0
    end
    local migrated = 0
    for name, entry in pairs(db.keywords or {}) do
        if type(entry) == "table" and entry.action == nil then
            local builtin = entry.builtin and BUILTIN_BY_NAME[name]
            if builtin then
                entry.action = builtin.action
                if builtin.weight then
                    entry.weight = builtin.weight
                end
            else
                entry.action = "block"
            end
            migrated = migrated + 1
        end
    end
    return migrated
end

-- 旧版存档把关键词存成数组：{ {word="代练", score=2, action="block"}, ... }。
-- 这种表里数组下标（数字键）与词名（字符串键）混在一起，一旦拿去 table.sort，
-- Lua 会拿数字和字符串比较，直接抛 "attempt to compare string with number"——
-- 设置面板（SettingsPanel）与关键词匹配（KeywordFilter）两个消费方都会崩。
-- 这里把数组形态折成按词名索引，并把数字键全部清掉。
-- 与版本号无关：旧存档可能已经写过 version=2，却仍然留着数组形态的关键词。
-- 返回被迁移的条目数，便于测试与诊断。
function Storage.NormalizeKeywords(db)
    if type(db) ~= "table" or type(db.keywords) ~= "table" then
        return 0
    end

    local keywords = db.keywords
    -- 先把要处理的数组条目收集起来：边遍历边删会漏项
    local legacy = {}
    for key, entry in pairs(keywords) do
        if type(key) == "number" then
            legacy[#legacy + 1] = { key = key, entry = entry }
        end
    end
    if #legacy == 0 then
        return 0
    end

    local migrated = 0
    for _, item in ipairs(legacy) do
        local entry = item.entry
        local word
        if type(entry) == "string" then
            word = entry
        elseif type(entry) == "table" and type(entry.word) == "string" then
            word = entry.word
        end

        -- 词名已存在（新版形态的条目更可信）时，只丢数组槽位，不覆盖新条目
        if word and word ~= "" and keywords[word] == nil then
            local action = "block"
            local matchType = "包含"
            if type(entry) == "table" then
                if entry.action == "score" or entry.action == "block" then
                    action = entry.action
                end
                if type(entry.type) == "string" and entry.type ~= "" then
                    matchType = entry.type
                end
            end

            local normalized = {
                type = matchType,
                action = action,
                builtin = BUILTIN_BY_NAME[word] ~= nil,
            }
            if action == "score" then
                -- 旧版用 score 记权重，新版叫 weight
                local weight
                if type(entry) == "table" then
                    weight = tonumber(entry.weight) or tonumber(entry.score)
                end
                normalized.weight = math.max(1, math.min(5, weight or 2))
            end
            keywords[word] = normalized
            migrated = migrated + 1
        end

        -- 数字键一律清掉：留着它，排序时就会和字符串键比较而报错
        keywords[item.key] = nil
    end
    return migrated
end

function Storage.EnsureDefaults(db)
    if type(db) ~= "table" then
        -- 入参不是表时，优先复用已有的全局存档——直接新建会覆盖用户数据。
        -- 只有全局也不存在时才创建并回写，保证「首次运行写入默认词表」这条链路不失效。
        local existing = _G.ChatWardenDB
        if type(existing) == "table" then
            db = existing
        else
            db = {}
            _G.ChatWardenDB = db
        end
    end

    -- 版本号必须在迁移之后再写：老存档没有 version 字段，
    -- 若在此处直接赋成当前版本，下面的 Migrate 会以为已经迁过而整体跳过。
    local oldVersion = tonumber(db.version) or 1

    if type(db.settings) ~= "table" then
        db.settings = {}
    end
    local defaults = Storage.CopyDefaults()
    for key, value in pairs(defaults) do
        if type(value) == "table" then
            if type(db.settings[key]) ~= "table" then
                db.settings[key] = {}
            end
            for k, v in pairs(value) do
                if db.settings[key][k] == nil then
                    db.settings[key][k] = v
                end
            end
        elseif db.settings[key] == nil then
            db.settings[key] = value
        end
    end

    if type(db.keywords) ~= "table" then
        db.keywords = {}
    end
    if type(db.removedBuiltin) ~= "table" then
        db.removedBuiltin = {}
    end
    if type(db.blacklist) ~= "table" then
        db.blacklist = {}
    end
    if type(db.scores) ~= "table" then
        db.scores = {}
    end
    if type(db.whitelist) ~= "table" then
        db.whitelist = {}
    end
    if type(db.recentMessages) ~= "table" then
        db.recentMessages = {}
    end
    if type(db.filteredLog) ~= "table" then
        db.filteredLog = {}
    end

    -- 旧版数组形态的关键词要先折成按词名索引：
    -- 否则它和新写入的内置词混在一张表里，排序会报 "attempt to compare string with number"。
    Storage.NormalizeKeywords(db)

    for _, record in ipairs(Storage.BUILTIN_KEYWORDS) do
        if db.keywords[record.word] == nil and not db.removedBuiltin[record.word] then
            db.keywords[record.word] = {
                type = "包含",
                action = record.action,
                weight = record.weight,
                builtin = true,
            }
        end
    end

    Storage.Migrate(db, oldVersion)
    db.version = Storage.CURRENT_VERSION

    return db
end

function Storage.GetDB()
    -- 客户端通常会在插件代码执行前创建 ChatWardenDB 全局；
    -- 但本客户端早期版本有过「写入但未恢复」的报告，所以这里兜住全局缺席的情况，
    -- 否则整条「读盘→补默认→写回」链路会静默失效。
    local db = _G.ChatWardenDB
    if type(db) ~= "table" then
        db = {}
        _G.ChatWardenDB = db
    end
    return db
end

local _, addonNS = ...
if addonNS then
    addonNS.Storage = M
end

return M
