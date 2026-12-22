-- 原始聊天语料记录（调试功能，默认关）：开关打开后，把每条消息的原始载荷
-- 与当时的判定结果写进环形缓冲 db.rawLog，随 SavedVariables 在登出 //reload 时落盘。
-- 离线导出脚本 tests/export_corpus.lua 把缓冲抽成独立语料文件，供测试重放。
--
-- 记录字段：
--   time       —— 捕获时刻（epoch 秒）
--   event      —— 聊天事件名（CHAT_MSG_SAY 等）
--   args       —— 载荷快照，[1]..[14] 与暴雪过滤器参数一一对应；
--                 不可读字段（见下方机密值策略）留空，因此可能带洞
--   verdict    —— 判定结果："block"（拦截）/ "rewrite"（精简改写）/ "pass"（放行）
--   reason     —— 拦截原因（verdict=block 时有）
--   text       —— 改写后的文本（verdict=rewrite 时有；args[1] 始终是原文）
--   restricted —— true 表示发送者身份在捕获时不可读（受限身份路径），args 只含可读字段
--
-- 机密值策略：缓冲会随存档序列化写盘，凡是不可读的载荷字段一律不入缓冲——
-- 过滤由调用方负责（见 ChatHook 的 capturePayloadArgs），本模块只存值。
local _, ns = ...
ns = ns or {}

ns.RawLog = ns.RawLog or {}

local RawLog = ns.RawLog

-- 缓冲容量。写入侧超限时从头部挤出旧条目；用 while 而不是 if，
-- 手改过的超大缓冲（或容量下调后的旧缓冲）也能在下次写入时修剪回容量。
RawLog.CAPACITY = 5000

-- 开始一条记录：把原始载荷存进缓冲并挤出超限旧条目，返回记录表。
-- 开关关闭时返回 nil（调用方跳过后续补记，整条路径零写入）。
-- restricted=true 表示发送者身份在捕获时不可读，载荷只含调用方确认可读的字段。
function RawLog.Begin(db, event, now, args, restricted)
    if type(db) ~= "table" or type(db.settings) ~= "table"
            or not db.settings.rawLogEnabled then
        return nil
    end
    if type(db.rawLog) ~= "table" then
        db.rawLog = {}
    end
    local buffer = db.rawLog
    while #buffer >= RawLog.CAPACITY do
        table.remove(buffer, 1)
    end
    local record = { time = now, event = event, args = args }
    if restricted then
        record.restricted = true
    end
    buffer[#buffer + 1] = record
    return record
end

-- 补记判定结果。discard=true 是拦截（reason 取判定表的原因文案）；
-- transformed 非 nil 是精简改写（transformed[1] 是改写文本）；都不是就是放行。
-- decision 可为 nil（黑名单拦截之外的放行，如白名单 / 豁免），只记 verdict。
function RawLog.Complete(record, discard, transformed, decision)
    if type(record) ~= "table" then
        return
    end
    if discard then
        record.verdict = "block"
        if type(decision) == "table" then
            record.reason = decision.reason
        end
        return
    end
    if transformed then
        record.verdict = "rewrite"
        record.text = transformed[1]
        return
    end
    record.verdict = "pass"
end

-- 当前缓冲条数。缓冲缺失（老存档且从未开启过）时为 0。
function RawLog.Count(db)
    if type(db) ~= "table" or type(db.rawLog) ~= "table" then
        return 0
    end
    return #db.rawLog
end

-- 清空缓冲。缓冲保持为表，调用方无需判空。
function RawLog.Clear(db)
    if type(db) == "table" then
        db.rawLog = {}
    end
end

return RawLog
