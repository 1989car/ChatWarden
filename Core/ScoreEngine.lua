-- 评分引擎：信号检测、累加、衰减与阈值判定。纯逻辑，时间由参数传入。
--
-- 性能说明（2026-12 重构）：聊天热路径每条消息都会跑一次 Evaluate，
-- 这里的字符串扫描与编辑距离是全插件最重的两段计算。
-- 本文件做的是**等价改写**：判定结果与旧实现逐位一致，
-- 但把「模式匹配 / 字符数组分配 / 无界编辑距离」换成了
-- 「字节扫描 / 原地比较 / 带状提前退出的编辑距离」。
local M = {}

local ScoreEngine = M

-- Core 层不持有界面文本（约束：界面文本集中在 API/Locale.lua），
-- 这里只导出信号「种类」的集合；中文显示名在 API/Locale.lua 的 SIGNAL_NAMES。
ScoreEngine.SIGNAL_KINDS = {
    repeatContent = true,
    floodRate = true,
    contact = true,
    link = true,
    garbage = true,
    variantContent = true,
    periodicPattern = true,
}

local MAX_SCORE = 100
local MAX_SINGLE_MESSAGE_POINTS = 5
local REPEAT_WINDOW = 600          -- 10 分钟
local FLOOD_WINDOW = 10            -- 10 秒
local FLOOD_LIMIT = 5              -- 窗口内超过 5 条开始计分
local REPEAT_TEXT_LIMIT = 10       -- 每个玩家最多记住 10 条最近文本
local VARIANT_THRESHOLD = 0.8      -- 变体相似度阈值（字符级）
local VARIANT_MIN_LENGTH = 6       -- 参与变体比较的最短字符数
local VARIANT_MAX_LENGTH = 48      -- 参与变体比较的最长字符数
local VARIANT_COMPARE_LIMIT = 3    -- 每次最多比较该玩家最近的几条文本

-- ---------------------------------------------------------------------------
-- 字符串工具
-- ---------------------------------------------------------------------------

-- UTF-8 首字节判长：>= 0xF0 四字节、>= 0xE0 三字节、>= 0xC0 两字节、其余一字节。
-- 这是插件原有实现的口径，检测结果必须与旧版逐条一致。
local function utf8CharLen(byte)
    if byte >= 0xF0 then return 4 end
    if byte >= 0xE0 then return 3 end
    if byte >= 0xC0 then return 2 end
    return 1
end

-- ASCII 小写：与 string.lower 等价（C locale 只处理 A-Z，>= 0x80 的字节原样保留）。
-- 实测 C 版比手写字节循环快一个量级，直接用标准库。
local function lowerAscii(text)
    if type(text) ~= "string" then
        return ""
    end
    return string.lower(text)
end

-- 删掉所有空白：等价于 string.gsub(text, "%s+", "")。
-- Lua 5.1 的 %s 匹配空格、\t、\n、\v、\f、\r 这 6 个字节。
-- 实测 C 版比手写字节循环快，直接用标准库。
local function stripWhitespace(text)
    -- 没有空白字符时不必再走一趟 gsub：find 是 C 实现的扫描，比 gsub 便宜。
    if not string.find(text, "%s") then
        return text
    end
    return (string.gsub(text, "%s+", ""))
end

-- ---------------------------------------------------------------------------
-- 配置
-- ---------------------------------------------------------------------------

local function copyConfig(config)
    local out = { threshold = 20, halfLifeMinutes = 30 }
    if type(config) == "table" then
        if type(config.threshold) == "number" then out.threshold = config.threshold end
        if type(config.halfLifeMinutes) == "number" then out.halfLifeMinutes = config.halfLifeMinutes end
    end
    return out
end

function ScoreEngine.New()
    return { config = copyConfig(nil) }
end

function ScoreEngine.SetConfig(engine, config)
    engine.config = copyConfig(config)
end

-- 归一化文本用于重复检测：删除所有空白字符、转小写。
-- 空格与制表符都会被删除，因此仅靠插入空格无法绕过重复检测。
-- 短窗口否决复用同一套规则，避免出现两份不一致的「什么算同一条消息」。
local function normalizeText(text)
    if type(text) ~= "string" then
        return ""
    end
    return stripWhitespace(lowerAscii(text))
end

ScoreEngine.NormalizeText = normalizeText

-- 同时给出小写文本与归一化文本：同一条消息的重复检查、评分、联系方式检测
-- 共用同一份小写结果，避免重复调用 string.lower。
function ScoreEngine.PrepareText(text)
    if type(text) ~= "string" then
        return "", ""
    end
    local lowered = lowerAscii(text)
    return lowered, stripWhitespace(lowered)
end

-- 同一信号重复触发时的递减加分：第 2 次 2 分，第 3 次 1 分，第 4 次起 0.5 分
local function diminishingPoints(count)
    if count <= 1 then return 0 end
    if count == 2 then return 2 end
    if count == 3 then return 1 end
    return 0.5
end

-- ---------------------------------------------------------------------------
-- 信号检测
-- ---------------------------------------------------------------------------

-- 垃圾联系方式。关键词大小写不敏感，因此在转小写后的文本上匹配 ASCII 部分。
-- lower 由调用方算好并传入（避免同一条消息重复小写化）。
local function detectContact(text, lower)
    lower = lower or lowerAscii(text)
    if string.find(lower, "qq", 1, true) then return true end
    if string.find(text, "扣扣", 1, true) then return true end
    if string.find(text, "微信", 1, true) then return true end
    if string.find(text, "威信", 1, true) then return true end
    if string.find(lower, "加v", 1, true) then return true end
    if string.find(lower, "wx", 1, true) then return true end
    -- 数字串：等价于「存在 6 个连续数字」。
    -- 旧实现用的是两条 frontier 模式：
    --   %f[%d]1[3-9]%d%d%d%d%d%d%d%d%d —— 1 开头共 11 位以上的号码
    --   %f[%d]%d%d%d%d%d%d              —— 6 位及以上数字串
    -- frontier 要求数字串从「非数字→数字」的边界开始，等价于「极大连续数字段」。
    -- 第一条完全被第二条覆盖（11 位必然也是 6 位以上的极大段），
    -- 于是两条的并集就是「存在长度 >= 6 的极大数字段」，
    -- 而「极大段 >= 6」又等价于「文本里存在 6 个连续数字」——一条 C 层模式即可判定。
    -- 模式末尾不能加 frontier：那会要求数字段恰好 6 位，8~10 位 QQ 号反而匹配不到。
    -- 绝大多数聊天内容里一个数字都没有，先用一次 C 层查找挡掉整串扫描。
    if string.find(lower, "%d") and string.find(lower, "%d%d%d%d%d%d") then
        return true
    end
    -- 邮箱：模式本身要求出现 '@'，先用一次纯文本查找挡掉绝大多数消息。
    if string.find(lower, "@", 1, true) and string.find(lower, "[%w%.%-_]+@[%w%.%-_]+%.%a+") then
        return true
    end
    return false
end

-- 链接。旧实现用的是 string.find(text, "www%.") / "%.com" 这类写法，
-- 里面的 % 只是转义的点，等价于纯文本查找 "www." / ".com"。
local function detectLink(text)
    if string.find(text, "http://", 1, true) then return true end
    if string.find(text, "https://", 1, true) then return true end
    if string.find(text, "www.", 1, true) then return true end
    -- 剩下的后缀都含 '.'，没有点就一定不匹配。
    if not string.find(text, ".", 1, true) then
        return false
    end
    if string.find(text, ".com", 1, true) then return true end
    if string.find(text, ".cn", 1, true) then return true end
    if string.find(text, ".net", 1, true) then return true end
    if string.find(text, ".cc", 1, true) then return true end
    if string.find(text, ".top", 1, true) then return true end
    if string.find(text, ".xyz", 1, true) then return true end
    if string.find(text, ".vip", 1, true) then return true end
    if string.find(text, ".shop", 1, true) then return true end
    if string.find(text, ".info", 1, true) then return true end
    return false
end

-- 按 UTF-8 切分字符：逐段取字符，非法字节各自成一个元素。
function ScoreEngine.SplitChars(text)
    local out = {}
    if type(text) ~= "string" then return out end
    local i = 1
    local len = #text
    while i <= len do
        local charLen = utf8CharLen(string.byte(text, i))
        out[#out + 1] = string.sub(text, i, i + charLen - 1)
        i = i + charLen
    end
    return out
end

-- 文本解码缓存：把一条文本拆成「每个字符一个整数编码」的数组。
-- 变体比较会拿同一条文本反复比（一条新消息 vs 该玩家最近 3 条），
-- 解码一次、比较多次，比每次现拆便宜一个量级。
-- 缓存有上限，超了整体清空，避免聊天久了无限增长。
-- 缓存条目按「聊天里最近出现过的文本」估：一群人在聊时，
-- 每个玩家的最近几条文本都要留着比对，64 条不够用（会反复清空、反复重解码）。
local DECODE_CACHE_LIMIT = 256
local decodeCache = {}
local decodeCacheSize = 0

local function decodeText(text)
    local cached = decodeCache[text]
    if cached then
        return cached
    end
    local codes = {}
    local count = 0
    local len = #text
    local i = 1
    local byteAt = string.byte
    while i <= len do
        local b1 = byteAt(text, i)
        local code
        if b1 < 0xC0 then
            -- 单字节字符（ASCII 或孤立的续字节）：一个字节就是一个字符
            code = b1
            i = i + 1
        else
            -- 多字节字符：首字节定长，后面缺的字节补 0。
            -- 每类字符用各自的基数（2/3/4 字节），量级互不重叠；
            -- 完整字符的续字节恒 ≥0x80、截断字符补 0，
            -- 所以「截断的多字节字符」不会和「完整字符」或别的类别撞码
            -- （旧实现按字符串比较，它们不相等）。
            local charLen = 2
            if b1 >= 0xF0 then
                charLen = 4
            elseif b1 >= 0xE0 then
                charLen = 3
            end
            -- 实际取到的字节数：文本末尾的多字节字符可能被截断。
            local actual = len - i + 1
            if actual > charLen then actual = charLen end
            local merged
            if charLen == 2 then
                merged = b1 * 256
                if actual >= 2 then merged = merged + byteAt(text, i + 1) end
            elseif charLen == 3 then
                merged = b1 * 65536
                if actual >= 2 then merged = merged + byteAt(text, i + 1) * 256 end
                if actual >= 3 then merged = merged + byteAt(text, i + 2) end
            else
                merged = b1 * 16777216
                if actual >= 2 then merged = merged + byteAt(text, i + 1) * 65536 end
                if actual >= 3 then merged = merged + byteAt(text, i + 2) * 256 end
                if actual >= 4 then merged = merged + byteAt(text, i + 3) end
            end
            code = merged
            i = i + charLen
        end
        count = count + 1
        codes[count] = code
    end
    local decoded = { codes = codes, count = count }
    if decodeCacheSize >= DECODE_CACHE_LIMIT then
        decodeCache = {}
        decodeCacheSize = 0
    end
    decodeCache[text] = decoded
    decodeCacheSize = decodeCacheSize + 1
    return decoded
end

-- 字符级「连续 5 个相同字符」检测。
-- 旧实现把文本按 UTF-8 切成字符数组再逐个比较字符串（每个字符都要新建字符串），
-- 这里改成逐字符比较字节：不需要切数组，也不用建编码表。
-- 字符长度按 utf8CharLen 的口径判定；末尾被截断的多字节字符按实际字节数参与比较
-- （旧实现的 string.sub 同样会截断），因此「长度不同」就算两个字符不同。
local function hasFiveIdenticalChars(text)
    -- C 层预筛：连续 5 个相同字符，要么是 5 个相同的单字节，
    -- 要么是 5 个相同的多字节序列。两种各用一条模式找一次，
    -- 都不匹配就可以直接判定为否，省掉整趟逐字符扫描。
    -- 模式可能误报（例如 5 个相同的续字节），所以命中后仍要走下面的精确判定。
    if not string.find(text, "(.)%1%1%1%1")
        and not string.find(text, "([\192-\255][\128-\191]*)%1%1%1%1") then
        return false
    end
    local len = #text
    local i = 1
    local run = 0
    local prevB1, prevB2, prevB3, prevB4, prevActual
    while i <= len do
        local b1, b2, b3, b4 = string.byte(text, i, i + 3)
        local charLen = 1
        if b1 >= 0xC0 then
            if b1 >= 0xF0 then
                charLen = 4
            elseif b1 >= 0xE0 then
                charLen = 3
            else
                charLen = 2
            end
        end
        local actual = len - i + 1
        if actual > charLen then actual = charLen end
        local same = false
        if prevActual == actual and b1 == prevB1 then
            same = true
            if actual >= 2 and b2 ~= prevB2 then same = false end
            if same and actual >= 3 and b3 ~= prevB3 then same = false end
            if same and actual >= 4 and b4 ~= prevB4 then same = false end
        end
        if same then
            run = run + 1
            if run >= 5 then
                return true
            end
        else
            run = 1
        end
        prevB1, prevB2, prevB3, prevB4, prevActual = b1, b2, b3, b4, actual
        i = i + charLen
    end
    return false
end

local function detectGarbage(text)
    if type(text) ~= "string" or text == "" then
        return false
    end

    -- 纯 ASCII（没有高位字节）：一个字节就是一个字符，
    -- 字符数就是字节数，连续 5 个相同字符也能直接用 C 层模式找。
    -- 这一路全部交给 C 的正则引擎，比逐字符扫快一个数量级。
    if not string.find(text, "[\128-\255]") then
        if string.find(text, "(.)%1%1%1%1") then
            return true
        end
        local count = #text
        if count >= 2 and count <= 6 then
            local hasLetter = string.find(text, "%a") ~= nil
            local hasDigit = string.find(text, "%d") ~= nil
            if hasLetter and hasDigit then
                return true                      -- 如 "a1b2c3"
            end
            if count >= 4 and hasLetter and string.find(text, "%l") and not string.find(text, "%u") then
                return true                      -- 如 "asdfgh"
            end
        end
        return false
    end

    -- 含多字节字符：旧实现这一路只有「连续 5 个相同字符」会判乱码
    -- （短消息乱码规则要求整条消息没有高位字节，所以这里不适用）。
    return hasFiveIdenticalChars(text)
end

-- ---------------------------------------------------------------------------
-- 相似度
-- ---------------------------------------------------------------------------

-- 字符级 Levenshtein 归一化相似度：1 - 编辑距离 / 较长长度。
-- 长度差超过 25% 直接判 0；编辑距离用两行滚动数组计算，空间 O(min)。
-- 入参是「字符数组」（见 SplitChars），对外语义不变。
function ScoreEngine.Similarity(a, b)
    local lenA = #a
    local lenB = #b
    local maxLen = lenA > lenB and lenA or lenB
    if maxLen == 0 then return 1 end
    if math.abs(lenA - lenB) / maxLen > 0.25 then return 0 end
    -- 令 b 是较短的一侧，滚动数组按 b 的长度开
    if lenB > lenA then
        a, b = b, a
        lenA, lenB = lenB, lenA
    end
    local prev, cur = {}, {}
    for j = 0, lenB do prev[j] = j end
    for i = 1, lenA do
        cur[0] = i
        for j = 1, lenB do
            local cost = 0
            if a[i] ~= b[j] then cost = 1 end
            local best = prev[j] + 1          -- 删除
            local inserted = cur[j - 1] + 1   -- 插入
            if inserted < best then best = inserted end
            local replaced = prev[j - 1] + cost -- 替换
            if replaced < best then best = replaced end
            cur[j] = best
        end
        prev, cur = cur, prev
    end
    return 1 - prev[lenB] / maxLen
end

-- 字符编码数组上的带状编辑距离：只计算 |行号 - 列号| <= band 的格子。
-- 任何一条代价 <= band 的路径都不会越出这条带子，因此带内结果就是精确编辑距离；
-- 越界时返回 nil（表示「相似度明显低于阈值」，调用方只需知道它不达标）。
-- Lua 5.1 没有位运算符，用字面量代替 2^30。
local BAND_INF = 1073741824
local dpPrev = {}
local dpCur = {}

local function editDistanceCodes(codesA, offsetA, lenA, codesB, offsetB, lenB, band)
    if lenA == 0 then
        return (lenB <= band) and lenB or nil
    end
    if lenB == 0 then
        return (lenA <= band) and lenA or nil
    end

    local prev, cur = dpPrev, dpCur
    for j = 0, lenB do
        prev[j] = (j <= band) and j or BAND_INF
    end

    for i = 1, lenA do
        local codeA = codesA[offsetA + i]
        local jStart = i - band
        if jStart < 1 then jStart = 1 end
        local jEnd = i + band
        if jEnd > lenB then jEnd = lenB end

        cur[0] = (i <= band) and i or BAND_INF
        -- 带外格子取无穷大：它们不可能出现在代价 <= band 的路径上。
        if jStart > 1 then cur[jStart - 1] = BAND_INF end
        if jEnd < lenB then cur[jEnd + 1] = BAND_INF end

        local rowMin = BAND_INF
        for j = jStart, jEnd do
            local cost = 0
            if codeA ~= codesB[offsetB + j] then cost = 1 end
            local best = prev[j] + 1             -- 删除
            local inserted = cur[j - 1] + 1      -- 插入
            if inserted < best then best = inserted end
            local replaced = prev[j - 1] + cost  -- 替换
            if replaced < best then best = replaced end
            cur[j] = best
            if best < rowMin then rowMin = best end
        end

        -- 行内最小值是最终编辑距离的下界：一旦超过 band 就不可能达标。
        if rowMin > band then
            return nil
        end

        prev, cur = cur, prev
    end

    local dist = prev[lenB]
    if dist > band then
        return nil
    end
    return dist
end

-- 文本级相似度（内部与对外都按 UTF-8 字符比较，与 Similarity(SplitChars(a),SplitChars(b)) 等价）。
-- threshold 只用来决定「相似度明显不达标时提前返回 nil」，
-- 返回值仍是精确相似度，调用方按原阈值比较即可。
function ScoreEngine.TextSimilarityBounded(textA, textB, threshold, lenA, lenB)
    if type(textA) ~= "string" or type(textB) ~= "string" then
        return nil
    end
    local decodedA = decodeText(textA)
    local decodedB = decodeText(textB)
    local codesA = decodedA.codes
    local codesB = decodedB.codes
    lenA = lenA or decodedA.count
    lenB = lenB or decodedB.count
    local maxLen = lenA > lenB and lenA or lenB
    if maxLen == 0 then return 1 end
    if math.abs(lenA - lenB) / maxLen > 0.25 then return nil end
    local band = math.floor((1 - threshold) * maxLen) + 1
    if band > maxLen then band = maxLen end
    -- 长度差本身就超过 band 时，相似度必然低于阈值，直接判定不达标。
    if math.abs(lenA - lenB) > band then return nil end
    -- 公共前缀与公共后缀：编辑距离在这两段之外完全一致，只算中间不同的部分。
    -- 「同一条消息改了几个字」这种最常见的相似场景，能省掉整段 DP。
    local limit = lenA < lenB and lenA or lenB
    local prefix = 0
    while prefix < limit and codesA[prefix + 1] == codesB[prefix + 1] do
        prefix = prefix + 1
    end
    local suffix = 0
    local rest = limit - prefix
    while suffix < rest and codesA[lenA - suffix] == codesB[lenB - suffix] do
        suffix = suffix + 1
    end
    local midA = lenA - prefix - suffix
    local midB = lenB - prefix - suffix
    if midA == 0 and midB == 0 then
        return 1
    end
    local dist = editDistanceCodes(codesA, prefix, midA, codesB, prefix, midB, band)
    if dist == nil then return nil end
    return 1 - dist / maxLen
end

-- 变体检测：在该玩家最近的文本里找出与本条消息字符级最相似的一条。
-- 命中意味着「同一条话的不同写法」，只加评分、不硬拦。
-- 候选范围：该玩家最近 VARIANT_COMPARE_LIMIT 条文本，且仍在 10 分钟重复窗口内。
-- 两侧文本都先归一化（删空白、转小写），因此空白与大小写差异不算「不同字」。
local function findVariant(entry, normalized, now)
    local charCount = decodeText(normalized).count
    if charCount < VARIANT_MIN_LENGTH or charCount > VARIANT_MAX_LENGTH then
        return nil
    end

    -- 一次遍历挑出 last 最大的几条候选，按 last 从大到小排列（不排序整个列表）
    -- candidate.last > now 表示时钟回拨或客户端重启留下的未来时间戳，按过期处理
    -- 候选最多 3 条，用定长数组存：table.insert/table.remove 每条消息都要搬数组。
    local topText = {}
    local topLast = {}
    local topInfo = {}
    local topCount = 0
    for key, candidate in pairs(entry.recentTexts) do
        if key ~= normalized and type(candidate) == "table" and candidate.last
            and candidate.last <= now and (now - candidate.last) <= REPEAT_WINDOW then
            local position = topCount + 1
            for i = 1, topCount do
                if candidate.last > topLast[i] then
                    position = i
                    break
                end
            end
            if position <= VARIANT_COMPARE_LIMIT then
                -- 整体后移一格，腾出位置给新候选；超出上限的旧候选直接丢掉。
                local last = topCount
                if last >= VARIANT_COMPARE_LIMIT then
                    last = VARIANT_COMPARE_LIMIT - 1
                end
                for i = last, position, -1 do
                    topText[i + 1] = topText[i]
                    topLast[i + 1] = topLast[i]
                    topInfo[i + 1] = topInfo[i]
                end
                topText[position] = key
                topLast[position] = candidate.last
                topInfo[position] = candidate
                if topCount < VARIANT_COMPARE_LIMIT then
                    topCount = topCount + 1
                end
            end
        end
    end

    local bestInfo = nil
    local bestScore = 0
    for i = 1, topCount do
        -- 候选文本的字符数走解码缓存：同一批候选在后续消息里会反复出现，
        -- 缓存命中后这一步几乎免费。
        local candidateText = topText[i]
        local candidateCount = decodeText(candidateText).count
        if candidateCount >= VARIANT_MIN_LENGTH and candidateCount <= VARIANT_MAX_LENGTH then
            -- 相似度内部已按「字符数差超过 25%」预筛，这里不必再筛一次
            local score = ScoreEngine.TextSimilarityBounded(
                normalized, candidateText, VARIANT_THRESHOLD, charCount, candidateCount)
            if score and score > bestScore then
                bestScore = score
                bestInfo = topInfo[i]
            end
        end
    end

    if bestScore >= VARIANT_THRESHOLD then
        return bestInfo
    end
    return nil
end

function ScoreEngine.DecayedScore(engine, entry, now)
    if type(entry) ~= "table" then
        return 0
    end
    local score = entry.score or 0
    local updated = entry.updated or 0
    if score <= 0 then
        return 0
    end
    local elapsed = now - updated
    if elapsed < 0 then
        -- 时间倒退只可能来自客户端重启（GetTime 归零）或系统时钟回拨。
        -- 此时存档里的分值已经无法按真实经过时间折算，按「早已过期」处理。
        return 0
    end
    if elapsed == 0 then
        return score
    end
    local halfLife = math.max((engine.config or {}).halfLifeMinutes or 30, 0.01) * 60
    return score * (0.5 ^ (elapsed / halfLife))
end

local function addSignal(signals, kind, points)
    if points > 0 then
        signals[#signals + 1] = { kind = kind, points = points }
    end
end

-- Evaluate 会为每条消息跑一遍信号检测，是整条热路径里最重的一段。
-- normalizedText / loweredText 可由调用方算好后传入（同一条消息只算一次）。
function ScoreEngine.Evaluate(engine, entry, message, now, normalizedText, loweredText)
    if engine.config == nil then
        engine.config = copyConfig(nil)
    end
    if type(entry) ~= "table" then
        entry = { score = 0, updated = now, recentTexts = {}, recentTimes = {}, reasons = {} }
    end
    entry.recentTexts = entry.recentTexts or {}
    entry.recentTimes = entry.recentTimes or {}
    entry.reasons = entry.reasons or {}

    -- 存档里的 recentTexts 可能是旧版本的扁平结构（{ [text] = count }）。
    -- 遇到非表值就当作一条新的记录重建，避免 info.count 取值报错。
    for key, value in pairs(entry.recentTexts) do
        if type(value) ~= "table" then
            entry.recentTexts[key] = { count = value, last = entry.updated or now }
        end
    end

    local text = type(message) == "table" and message.text or ""
    local lower = loweredText or lowerAscii(text)
    local normalized = normalizedText or stripWhitespace(lower)

    -- 1) 先把旧分值衰减到当前时刻
    local score = ScoreEngine.DecayedScore(engine, entry, now)

    -- 2) 清理过期窗口，只保留 FLOOD_WINDOW 秒内的消息时间戳（原地压缩，不另建表）
    local kept = 0
    for i = 1, #entry.recentTimes do
        local stamp = entry.recentTimes[i]
        if now - stamp <= FLOOD_WINDOW then
            kept = kept + 1
            entry.recentTimes[kept] = stamp
        end
    end
    for i = #entry.recentTimes, kept + 1, -1 do
        entry.recentTimes[i] = nil
    end
    entry.recentTimes[#entry.recentTimes + 1] = now

    -- 3) 计算各类信号
    local signals = {}

    -- 重复内容：仅当该文本在 10 分钟窗口内出现过才算重复。
    -- recentTexts[文本] = { count = 出现次数, last = 最近一次出现的时间戳 }
    local info = entry.recentTexts[normalized]
    if info and (now - info.last) <= REPEAT_WINDOW then
        local count = info.count + 1
        addSignal(signals, "repeatContent", diminishingPoints(count))
        info.count = count
        info.last = now
    else
        -- 新文本：先看它是不是已有文本的「变体」（同一条话的不同写法）。
        -- 命中就并入被匹配文本的计数，不再单独插一条——否则每个变体都从第 2 次算起，
        -- 递减加分永远停在 +2。变体只加评分，不改变拦截原因的优先级。
        local variantInfo = findVariant(entry, normalized, now)
        if variantInfo then
            local count = variantInfo.count + 1
            addSignal(signals, "variantContent", diminishingPoints(count))
            variantInfo.count = count
            variantInfo.last = now
        else
            entry.recentTexts[normalized] = { count = 1, last = now }
        end
    end

    -- 刷屏速率：窗口内消息数超出上限后开始计分。
    -- 溢出 1 条时是「第 2 次」触发（对应递减表的 +2），所以传入 overflow + 1。
    if #entry.recentTimes > FLOOD_LIMIT then
        addSignal(signals, "floodRate", diminishingPoints(#entry.recentTimes - FLOOD_LIMIT + 1))
    end

    if detectContact(text, lower) then
        addSignal(signals, "contact", 5)
    end

    if detectLink(text) then
        addSignal(signals, "link", 3)
    end

    if detectGarbage(text) then
        addSignal(signals, "garbage", 2)
    end

    -- 节奏型重复：行为层判定出「节奏稳定」时加固定分。
    -- 固定分而非递减：每一次命中都是一条独立的新消息，不是同一现象的重复计数。
    if type(message) == "table" and message.periodic then
        addSignal(signals, "periodicPattern", 3)
    end

    -- 4) 单条消息合计封顶 5 分。
    -- signals 里保留每个信号的「名义分值」（与规格表一致），
    -- 只有实际计入分值的合计被压缩到 5 分——否则过滤信息 tab 会显示
    -- 「垃圾联系方式 3.57 分」这种与规格表对不上的小数。
    local nominal = 0
    for i = 1, #signals do
        nominal = nominal + signals[i].points
    end
    local capped = nominal > MAX_SINGLE_MESSAGE_POINTS
    local applied = capped and MAX_SINGLE_MESSAGE_POINTS or nominal
    local total = applied

    score = score + total
    if score > MAX_SCORE then
        score = MAX_SCORE
    end

    -- 5) 记住的最近文本数量有上限：超出时淘汰最久未出现的一条
    local textCount = 0
    for _ in pairs(entry.recentTexts) do
        textCount = textCount + 1
    end
    if textCount > REPEAT_TEXT_LIMIT then
        local oldest = nil
        local oldestTime = nil
        for key, value in pairs(entry.recentTexts) do
            if oldestTime == nil or value.last < oldestTime then
                oldestTime = value.last
                oldest = key
            end
        end
        if oldest then
            entry.recentTexts[oldest] = nil
        end
    end

    -- 6) 记录触发过的原因
    for i = 1, #signals do
        entry.reasons[signals[i].kind] = true
    end

    entry.score = score
    entry.updated = now

    return {
        score = score,
        blocked = score >= engine.config.threshold,
        signals = signals,
        applied = applied,     -- 本条实际计入的分值（已封顶）
        capped = capped,       -- 是否因单条封顶而被压缩
        entry = entry,         -- 就地更新后的评分记录（调用方可取用）
    }
end

-- 导出内部检测器：供等价性回归测试直接对照旧实现。
ScoreEngine.DetectContact = detectContact
ScoreEngine.DetectLink = detectLink
ScoreEngine.DetectGarbage = detectGarbage

local _, addonNS = ...
if addonNS then
    addonNS.ScoreEngine = M
end

return M
