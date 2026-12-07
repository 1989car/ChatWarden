-- 关键词匹配。纯逻辑：输入文本与关键词表，输出命中的关键词。
local M = {}

local KeywordFilter = M

-- 判断一个 UTF-8 字节是否属于中日韩统一表意文字（三字节，首字节 0xE4..0xE9）
local function isHanLeadByte(byte)
    return byte ~= nil and byte >= 0xE4 and byte <= 0xE9
end

-- 判断位置 pos 处的字符是否为汉字。
-- 汉字是 3 字节序列，首字节 0xE4..0xE9。
-- pos 指向字符的首字节；若 pos 落在某字符的续字节上，向前找到它的首字节再判断。
local function isHanAt(text, pos)
    local byte = string.byte(text, pos)
    if byte == nil then
        return false
    end
    if byte < 0x80 then
        return false                       -- ASCII 字符，一定不是汉字
    end
    if byte >= 0xC0 then
        return isHanLeadByte(byte)         -- 首字节
    end
    local scan = pos
    while scan >= 1 do
        local b = string.byte(text, scan)
        if b == nil or b < 0x80 or b >= 0xC0 then
            break
        end
        scan = scan - 1
    end
    return isHanLeadByte(string.byte(text, scan))
end

-- 判断一个词名是否全是空白：等价于 name:match("^%s*$") ~= nil。
-- Lua 5.1 的 %s 匹配空格、\t、\n、\v、\f、\r 这 6 个字节。
local function isBlankName(name)
    for i = 1, #name do
        local byte = string.byte(name, i)
        if byte ~= 32 and not (byte >= 9 and byte <= 13) then
            return false
        end
    end
    return true
end

-- 判断一个词名是否全是 ASCII 字母或数字：等价于 name:match("^[%a%d]+$") ~= nil。
local function isAlnumName(name)
    if name == "" then
        return false
    end
    for i = 1, #name do
        local byte = string.byte(name, i)
        local alnum = (byte >= 0x30 and byte <= 0x39)
            or (byte >= 0x41 and byte <= 0x5A)
            or (byte >= 0x61 and byte <= 0x7A)
        if not alnum then
            return false
        end
    end
    return true
end

-- 邻接字符是否会「延长」这个词。
local function disqualifies(text, neighborPos, keywordIsAlnum)
    local neighbor = string.byte(text, neighborPos)
    if neighbor == nil then
        return false
    end
    if isHanAt(text, neighborPos) then
        return true
    end
    if keywordIsAlnum then
        local isAlnum = (neighbor >= 0x30 and neighbor <= 0x39)
            or (neighbor >= 0x41 and neighbor <= 0x5A)
            or (neighbor >= 0x61 and neighbor <= 0x7A)
        return isAlnum
    end
    return false
end

-- 整词判定：匹配片段的前后不能紧邻「会延长该词」的字符。
-- 汉字邻居一律 disqualify；ASCII 字母数字邻居只在关键词本身是字母数字时才 disqualify。
local function isWholeWord(text, startPos, endPos, keywordIsAlnum)
    if startPos > 1 and disqualifies(text, startPos - 1, keywordIsAlnum) then
        return false
    end
    if disqualifies(text, endPos + 1, keywordIsAlnum) then
        return false
    end
    return true
end

-- 找到首个命中，返回关键词名与结束位置
local function findFirst(self, text, lowerText)
    for i = 1, #self.entries do
        local entry = self.entries[i]
        local startPos = string.find(lowerText, entry.lower, 1, true)
        if startPos then
            local endPos = startPos + #entry.lower - 1
            if entry.wholeWord and not isWholeWord(text, startPos, endPos, entry.isAlnum) then
                -- 整词不成立时继续找下一个出现位置
                local searchFrom = startPos + 1
                while true do
                    startPos = string.find(lowerText, entry.lower, searchFrom, true)
                    if not startPos then
                        break
                    end
                    endPos = startPos + #entry.lower - 1
                    if isWholeWord(text, startPos, endPos, entry.isAlnum) then
                        return entry.name, startPos, endPos
                    end
                    searchFrom = startPos + 1
                end
            else
                return entry.name, startPos, endPos
            end
        end
    end
    return nil
end

function KeywordFilter.New(keywords)
    local self = { entries = {} }
    if type(keywords) == "table" then
        -- 按键排序，保证 MatchAll 的顺序稳定
        local names = {}
        for name in pairs(keywords) do
            -- 存档里可能混进数字键（旧版把关键词存成数组）：那不是关键词名，
            -- 参与排序会触发 "attempt to compare string with number"，直接跳过。
            if type(name) == "string" then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        for _, name in ipairs(names) do
            -- 空关键词名（或纯空白名）会让 string.find(text, "", 1, true) 恒真，
            -- 也就是每条消息都会被拦——必须跳过。
            if not isBlankName(name) then
                local entry = keywords[name]
                self.entries[#self.entries + 1] = {
                    name = name,
                    lower = string.lower(name),
                    -- 条目不是表时按包含处理：不能索引一个非表值
                    wholeWord = type(entry) == "table" and entry.type == "整词",
                    isAlnum = isAlnumName(name),
                }
            end
        end
    end

    -- 实例方法挂在实例上，调用形式为 matcher:Match(text)
    function self:IsEmpty()
        return #self.entries == 0
    end

    function self:Match(text)
        if type(text) ~= "string" or text == "" then
            return nil
        end
        -- findFirst 会带回匹配位置，这里只透出关键词名：
        -- 否则调用方 table.insert(t, f:Match(x)) 会因参数个数不对报错。
        local name = findFirst(self, text, string.lower(text))
        return name
    end

    function self:MatchAll(text)
        local results = {}
        if type(text) ~= "string" or text == "" then
            return results
        end
        local lowerText = string.lower(text)
        for i = 1, #self.entries do
            local entry = self.entries[i]
            local searchFrom = 1
            while true do
                local startPos = string.find(lowerText, entry.lower, searchFrom, true)
                if not startPos then
                    break
                end
                local endPos = startPos + #entry.lower - 1
                if not entry.wholeWord or isWholeWord(text, startPos, endPos, entry.isAlnum) then
                    results[#results + 1] = entry.name
                    break
                end
                searchFrom = startPos + 1
            end
        end
        return results
    end

    return self
end

-- 按存档缓存匹配器：编译一次匹配器（排序 + 逐词预处理）要几十微秒，
-- 每条消息重编一次是纯浪费。失效判断收在这里（词表引用 + 版本号），
-- 调用方改完词表只需让 Storage 的写入函数递增版本号，无需自己管缓存。
local cachedFilter = nil
local cachedVersion = nil
local cachedKeywordsRef = nil

function KeywordFilter.For(db)
    db = db or {}
    local version = db.keywordsVersion
    local ref = db.keywords
    if cachedFilter == nil or cachedVersion ~= version or cachedKeywordsRef ~= ref then
        cachedFilter = KeywordFilter.New(ref or {})
        cachedVersion = version
        cachedKeywordsRef = ref
    end
    return cachedFilter
end

local _, addonNS = ...
if addonNS then
    addonNS.KeywordFilter = M
end

return M
