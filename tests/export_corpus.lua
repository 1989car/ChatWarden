-- 语料导出：从 ChatWarden 的 SavedVariables 存档里抽出原始聊天语料缓冲（db.rawLog），
-- 写成独立的 Lua 数据文件（`return { ... }` 形式的记录数组）。
--
-- 本文件跑在本机解释器里（不是游戏环境），用法：
--   lua5.1.exe tests/export_corpus.lua "WTF\Account\<账号>\SavedVariables\ChatWarden.lua"
-- 不带 -o 时默认导出到 tests/corpus.lua（约定的语料存放位置，已被 .gitignore 挡住）。
--
-- 存档由客户端在登出 //reload 时写入；导出前先在游戏里开「记录原始聊天语料」并
-- 攒够消息，然后正常退出（或 /reload）让客户端落盘。
-- 产物可被离线测试 dofile 后重放回过滤管线；记录字段见 API/RawLog.lua 顶部注释。

local M = {}

-- 从存档文件里取 ChatWardenDB。存档是「全局赋值」的 Lua 文件，
-- 用空环境执行它，避免把里面的全局漏进本脚本环境。
function M.LoadSavedVariables(path)
    local chunk, err = loadfile(path)
    if not chunk then
        error("无法读取存档文件 " .. path .. "：" .. tostring(err))
    end
    local env = {}
    setfenv(chunk, env)
    chunk()
    local db = env.ChatWardenDB
    if type(db) ~= "table" then
        error("存档里没有 ChatWardenDB 表（插件还没保存过设置？）：" .. path)
    end
    return db
end

-- 序列化一个值。表的所有键显式写出（语料的 args 是稀疏表，[3] 可能是 nil，
-- 隐式数组形态会在洞处截断）；整数键按数值升序、其余按键名排序，输出稳定。
local function serialize(value, indent)
    local valueType = type(value)
    if valueType == "string" then
        return string.format("%q", value)
    elseif valueType == "number" then
        return string.format("%.14g", value)
    elseif valueType == "boolean" then
        return tostring(value)
    elseif valueType == "table" then
        local keys = {}
        for key in pairs(value) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b)
            local typeA, typeB = type(a), type(b)
            if typeA == "number" and typeB == "number" then
                return a < b
            end
            if typeA == "number" then
                return true
            end
            if typeB == "number" then
                return false
            end
            return tostring(a) < tostring(b)
        end)
        if #keys == 0 then
            return "{}"
        end
        local parts = {}
        for _, key in ipairs(keys) do
            local keyText
            if type(key) == "number" then
                keyText = "[" .. string.format("%.14g", key) .. "]"
            else
                keyText = "[" .. string.format("%q", tostring(key)) .. "]"
            end
            parts[#parts + 1] = indent .. "    " .. keyText .. " = "
                .. serialize(value[key], indent .. "    ") .. ",\n"
        end
        return "{\n" .. table.concat(parts) .. indent .. "}"
    end
    error("语料里出现了不可序列化的值类型：" .. valueType)
end

function M.SerializeRecords(records)
    return serialize(records, "")
end

-- 导出：读存档 → 写语料文件。返回记录条数；缓冲缺失时报错（开关从未打开过）。
function M.Export(inputPath, outputPath)
    local db = M.LoadSavedVariables(inputPath)
    local records = db.rawLog
    if type(records) ~= "table" then
        error("存档里没有语料缓冲（rawLog）——「记录原始聊天语料」开关打开过吗？")
    end
    local out = assert(io.open(outputPath, "w"))
    out:write("-- 由 tests/export_corpus.lua 从 ChatWarden 存档导出的原始聊天语料。\n")
    out:write("-- 记录按捕获先后排序，字段说明见 API/RawLog.lua 顶部注释。\n")
    out:write("return " .. M.SerializeRecords(records) .. "\n")
    out:close()
    return #records
end

-- 命令行入口：被测试文件 loadfile 时 arg[1] 为空，直接跳过
if arg and arg[1] then
    local input = arg[1]
    local output = "tests/corpus.lua"
    if arg[2] == "-o" and arg[3] then
        output = arg[3]
    end
    local count = M.Export(input, output)
    print(string.format("已导出 %d 条语料到 %s", count, output))
end

return M
