-- 存档结构、默认值与存档形态归一化。不依赖任何游戏 API。
--
-- 迁移不按版本号门控，而是靠两个幂等的归一化函数（每次 EnsureDefaults 都跑）：
-- 版本号门控会漏掉「已经写着新版本号却仍是旧形态」的存档——
-- 上一轮线上崩溃（attempt to compare string with number）就是这么来的。
--
-- 玩家键值从「小写名字」换成 GUID 的那次迁移不在这里：
-- 新旧键的形态由 Core/PlayerRegistry.lua 定义，迁移也在那里做
-- （PlayerRegistry.NormalizeIdentity），本文件只负责把新字段补齐。
local M = {}

local Storage = M

-- 插件私有表：MergeLegacyScores 在调用时经它引用 ScoreEngine / PlayerRegistry。
-- 离线测试用 loadModuleWithNS 注入同一张表。
local _, addonNS = ...

Storage.CURRENT_VERSION = 4

-- 内置词只收「几乎只出现在广告里」的词：命中即拦截。
-- 交易/组队频道的日常词（招募、出售、带本…）曾是计分词，新模型里已不再是关键词，
-- 评分改由重复内容、刷屏速率、链接、变体内容、周期刷屏这些行为信号决定。
-- 只读：消费方不得修改本数组，否则会污染模块状态。
Storage.BUILTIN_KEYWORDS = {
    { word = "代练" },
    { word = "代打" },
    { word = "工作室" },
    { word = "外挂" },
    { word = "脚本" },
    { word = "代售" },
    { word = "秒团" },
}

-- 旧版（动作模型）的 7 个计分内置词。新模型里没有「加分」这个落点，
-- 它们默认从词表移除；用户显式改成过「拦截」的除外——那是用户留下的意图。
Storage.REMOVED_SCORE_BUILTINS = {
    ["招募"] = true,
    ["收徒"] = true,
    ["拉人"] = true,
    ["出售"] = true,
    ["带本"] = true,
    ["带刷"] = true,
    ["私聊我"] = true,
}

local BUILTIN_BY_NAME = {}
for _, record in ipairs(Storage.BUILTIN_KEYWORDS) do
    BUILTIN_BY_NAME[record.word] = record
end

-- 历史上出现过的全部内置词（含已移除的 7 个计分词）。
-- 旧版数组形态的词条迁成按词名索引时，用它判断「这个词原本是内置词」，
-- 否则旧的计分内置词会被当成用户自建词留下来。
local KNOWN_BUILTIN_NAMES = {}
for word in pairs(BUILTIN_BY_NAME) do
    KNOWN_BUILTIN_NAMES[word] = true
end
for word in pairs(Storage.REMOVED_SCORE_BUILTINS) do
    KNOWN_BUILTIN_NAMES[word] = true
end

local DEFAULT_CHANNEL_FLAGS = {
    general = true,      -- 综合频道
    zone = true,         -- 其它区域频道（交易、寻求组队等）
    custom = true,       -- 自定义频道
    say = true,          -- 说
    yell = true,         -- 喊
    whisper = false,     -- 密语默认不检查
}

local DEFAULT_SETTINGS = {
    enabled = true,
    keywordEnabled = true,
    scoreEnabled = true,
    filteredTabEnabled = true,
    threshold = 20,
    halfLifeMinutes = 360,   -- 6 小时
    exemptFriends = true,
    logLimit = 500,
    minIntervalSamePlayer = 3,
    condenseEnabled = true,
    -- 原始聊天语料记录（调试用，见 API/RawLog.lua）：默认关。
    rawLogEnabled = false,
    -- 小地图按钮在小地图圆环上的角度（度，0 = 右侧，逆时针增大）。拖动时写回。
    minimapAngle = 210,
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

-- 动作模型（每词一个 block / score）→ 拦截模型（命中即拦）的迁移：
--   1. 旧的 7 个计分内置词（招募、收徒、拉人、出售、带本、带刷、私聊我）从词表移除，
--      并写入 removedBuiltin，防止以后重新注入；用户显式改成过「拦截」的除外。
--   2. 用户自建且动作为「加分」的词转成拦截词：新模型下它没有别的落点。
--   3. 所有词条上残留的 action / weight 字段删除，词条收敛为 { type, builtin }。
-- 与版本号无关：旧存档可能已经写着新的 version，却仍然是旧形态
-- （上一轮线上崩溃的根因就是「存档写着 version=2 却留着数组形态的关键词」）。
-- 幂等：每次 EnsureDefaults 都跑一遍，跑多少遍结果都一样。
-- 返回被改动的条目数，便于测试与诊断。
function Storage.NormalizeKeywordActions(db)
    if type(db) ~= "table" or type(db.keywords) ~= "table" then
        return 0
    end
    if type(db.removedBuiltin) ~= "table" then
        db.removedBuiltin = {}
    end

    local keywords = db.keywords
    local names = {}
    for name in pairs(keywords) do
        if type(name) == "string" then
            names[#names + 1] = name
        end
    end
    table.sort(names)

    local changed = 0
    for _, name in ipairs(names) do
        local entry = keywords[name]
        if type(entry) == "table" then
            local isRemovedScoreBuiltin = entry.builtin == true and Storage.REMOVED_SCORE_BUILTINS[name] == true
            if isRemovedScoreBuiltin and entry.action ~= "block" then
                keywords[name] = nil
                db.removedBuiltin[name] = true
                changed = changed + 1
            else
                if entry.action ~= nil or entry.weight ~= nil then
                    entry.action = nil
                    entry.weight = nil
                    changed = changed + 1
                end
                if type(entry.type) ~= "string" or entry.type == "" then
                    entry.type = "包含"
                end
                if entry.builtin == nil then
                    entry.builtin = false
                end
            end
        end
    end
    return changed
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
            local matchType = "包含"
            if type(entry) == "table" then
                if type(entry.type) == "string" and entry.type ~= "" then
                    matchType = entry.type
                end
            end

            -- 旧版的 action / weight 一律丢弃：新模型里只有「拦截」一种动作
            keywords[word] = {
                type = matchType,
                builtin = KNOWN_BUILTIN_NAMES[word] == true,
            }
            migrated = migrated + 1
        end

        -- 数字键一律清掉：留着它，排序时就会和字符串键比较而报错
        keywords[item.key] = nil
    end
    return migrated
end

-- 词表版本号：词表内容一变就 +1。
-- 热路径用它判断编译好的关键词匹配器是否过期（见 API/ChatHook.lua）。
function Storage.BumpKeywordsVersion(db)
    if type(db) ~= "table" then
        return
    end
    db.keywordsVersion = (db.keywordsVersion or 0) + 1
end

-- 新增（或保留已有）关键词。词条默认「包含」匹配；已存在的词条原样保留——
-- 用户设置过的匹配模式不能被添加操作覆盖。版本号在这里递增：
-- 调用方改词表只需走这两个写入函数，热路径缓存自然失效，不可能忘。
function Storage.SetKeyword(db, name)
    if type(db) ~= "table" or type(name) ~= "string" or name == "" then
        return
    end
    if type(db.keywords) ~= "table" then
        db.keywords = {}
    end
    db.keywords[name] = db.keywords[name] or { type = "包含", builtin = false }
    Storage.BumpKeywordsVersion(db)
end

-- 删除关键词。内置词被删除时记入 removedBuiltin（否则下次 EnsureDefaults 会补回来）；
-- 非内置词直接移除。版本号递增，热路径缓存随之失效。
function Storage.RemoveKeyword(db, name)
    if type(db) ~= "table" or type(db.keywords) ~= "table" then
        return
    end
    local entry = db.keywords[name]
    if type(entry) ~= "table" then
        return
    end
    if entry.builtin then
        if type(db.removedBuiltin) ~= "table" then
            db.removedBuiltin = {}
        end
        db.removedBuiltin[name] = true
    end
    db.keywords[name] = nil
    Storage.BumpKeywordsVersion(db)
end

-- 名单键归一：把带首尾空白的键去掉空白。
-- 热路径直接查名单原始表，键必须和写入时一致。
-- 正常写入方用的都是玩家唯一键（本来就干净），这里兜住手改过的存档。
local function normalizeListKeys(list)
    if type(list) ~= "table" then
        return 0
    end
    local changed = 0
    local moved = {}
    for key, value in pairs(list) do
        if type(key) == "string" then
            local _, _, trimmed = string.find(key, "^%s*(.-)%s*$")
            if trimmed ~= key and trimmed ~= "" and list[trimmed] == nil and moved[trimmed] == nil then
                moved[trimmed] = value
                list[key] = nil
                changed = changed + 1
            end
        end
    end
    for key, value in pairs(moved) do
        list[key] = value
    end
    return changed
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

    -- 版本号写在最后：它只是存档形态的标记，不参与迁移判断。
    -- 迁移全部由幂等的归一化函数完成（NormalizeKeywords / NormalizeKeywordActions），
    -- 它们每次都跑——旧存档可能已经写着新的 version，却仍然是旧形态。
    if type(db.settings) ~= "table" then
        db.settings = {}
    end
    -- 旧版的「关键词命中计入评分」开关已经删除，存档里不留孤儿字段
    db.settings.keywordCountsAsScore = nil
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
    -- 原始聊天语料缓冲：环形数组（旧→新），容量与挤出逻辑在 API/RawLog.lua。
    if type(db.rawLog) ~= "table" then
        db.rawLog = {}
    end
    -- 玩家身份登记表：GUID ↔ 名字的对应关系，供按名字反查身份与改名跟随使用。
    if type(db.players) ~= "table" then
        db.players = {}
    end
    if type(db.playerNames) ~= "table" then
        db.playerNames = {}
    end

    -- 旧版数组形态的关键词要先折成按词名索引：
    -- 否则它和新写入的内置词混在一张表里，排序会报 "attempt to compare string with number"。
    -- 两个归一化函数都返回实际改动数，版本号只按真实改动递增（见下方版本号注释）。
    local migratedKeywords = Storage.NormalizeKeywords(db)

    -- 动作模型 → 拦截模型：删掉旧的计分内置词，清掉所有词条上的 action / weight。
    local migratedActions = Storage.NormalizeKeywordActions(db)

    local injectedBuiltins = 0
    for _, record in ipairs(Storage.BUILTIN_KEYWORDS) do
        if db.keywords[record.word] == nil and not db.removedBuiltin[record.word] then
            db.keywords[record.word] = {
                type = "包含",
                builtin = true,
            }
            injectedBuiltins = injectedBuiltins + 1
        end
    end

    -- 版本号语义是「词表内容变了」（热路径据此重编匹配器，见 API/ChatHook.lua）。
    -- 只在词表真的被迁移/注入改动，或首次初始化（还没有版本号）时递增；
    -- 引导之外的重复 EnsureDefaults 不再因读路径副作用稀释这个语义。
    if migratedKeywords + migratedActions + injectedBuiltins > 0 or db.keywordsVersion == nil then
        Storage.BumpKeywordsVersion(db)
    end

    -- 名单键归一：热路径直接查名单原始表，不再逐条重建快照。
    normalizeListKeys(db.blacklist)
    normalizeListKeys(db.whitelist)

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

-- 引导期专用取库：取当前存档并做一次全量补默认 + 迁移归一化。
-- 只允许在 ADDON_LOADED 等引导时机调用——归一化含全词表扫描与排序，
-- 做进普通读路径会让每次开关/滑块读写都白跑一遍，还会稀释版本号语义。
-- 引导完成后的所有读写方（API 层与斜杠命令）一律直接 GetDB()：
-- 字段齐全性已由引导保证，词表写入的缓存失效由 SetKeyword / RemoveKeyword 负责。
function Storage.ActiveDB()
    local db = Storage.GetDB()
    Storage.EnsureDefaults(db)
    return db
end

-- 合并两条评分记录：分值先各自衰减到当前时刻再相加，
-- 文本计数取并集（同一文本保留较大的计数与较新的时间戳），信号原因取并集。
local function mergeScoreEntries(engine, target, source, now)
    local ScoreEngine = addonNS.ScoreEngine
    local targetScore = ScoreEngine.DecayedScore(engine, target, now)
    local sourceScore = ScoreEngine.DecayedScore(engine, source, now)
    target.score = targetScore + sourceScore
    target.updated = now

    if type(target.recentTexts) ~= "table" then
        target.recentTexts = {}
    end
    for key, info in pairs(source.recentTexts or {}) do
        local existing = target.recentTexts[key]
        if type(info) == "table" then
            if type(existing) == "table" then
                existing.count = math.max(existing.count or 0, info.count or 0)
                existing.last = math.max(existing.last or 0, info.last or 0)
            else
                target.recentTexts[key] = { count = info.count or 0, last = info.last or 0 }
            end
        elseif existing == nil then
            -- 旧版存档里 recentTexts 可能是扁平的 { [文本] = 次数 }，原样搬过去，
            -- 下次 Evaluate 会把它归一化。
            target.recentTexts[key] = info
        end
    end

    if type(target.recentTimes) ~= "table" then
        target.recentTimes = {}
    end
    for _, stamp in ipairs(source.recentTimes or {}) do
        target.recentTimes[#target.recentTimes + 1] = stamp
    end

    if type(target.reasons) ~= "table" then
        target.reasons = {}
    end
    for kind, hit in pairs(source.reasons or {}) do
        target.reasons[kind] = hit
    end
    return target
end

-- 旧版评分记录按「小写完整名」索引。换成 GUID 键之后，同一个人的历史分值会留在旧键上
-- （改名更是直接断掉关联）。这里把该玩家用过的名字键合并到 GUID 键上。
-- 返回合并掉的记录数。调用时经 addonNS 引用 ScoreEngine / PlayerRegistry；
-- 任一缺失时返回 0（与迁移前的守卫语义一致）。
function Storage.MergeLegacyScores(db, pid, fullName, now, halfLifeMinutes)
    if type(db) ~= "table" or type(db.scores) ~= "table" then
        return 0
    end
    if not addonNS or not addonNS.PlayerRegistry or not addonNS.ScoreEngine then
        return 0
    end
    local legacyKeys = addonNS.PlayerRegistry.LegacyScoreKeys(db, pid, fullName)
    if #legacyKeys == 0 then
        return 0
    end
    -- 先确认真的有待合并的旧记录，再建评分引擎：这条路径每条消息都会走到。
    local pending = {}
    for _, legacyKey in ipairs(legacyKeys) do
        if legacyKey ~= pid and type(db.scores[legacyKey]) == "table" then
            pending[#pending + 1] = legacyKey
        end
    end
    if #pending == 0 then
        return 0
    end
    local engine = addonNS.ScoreEngine.New()
    addonNS.ScoreEngine.SetConfig(engine, {
        threshold = 0,
        halfLifeMinutes = halfLifeMinutes or 360,
    })
    local merged = 0
    for _, legacyKey in ipairs(pending) do
        local legacy = db.scores[legacyKey]
        if type(legacy) == "table" then
            local target = db.scores[pid]
            if type(target) ~= "table" then
                target = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
            end
            mergeScoreEntries(engine, target, legacy, now)
            db.scores[pid] = target
            db.scores[legacyKey] = nil
            merged = merged + 1
        end
    end
    return merged
end

if addonNS then
    addonNS.Storage = M
end

return M
