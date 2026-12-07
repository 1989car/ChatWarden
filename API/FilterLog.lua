-- 过滤日志总线：判定结果的一对多分发。
--
-- 一条消息被拦时通常有两个监听者（过滤信息 tab 的写入、评分持久化），
-- 因此用数组而不是单个变量——后注册的不能覆盖先注册的。
-- 拆成独立模块后，通知顺序与容错策略（单个监听者出错不影响其它监听者）
-- 在这一处维护，ChatHook 只负责「产生决定」。
local _, ns = ...
ns = ns or {}

ns.FilterLog = ns.FilterLog or {}

local FilterLog = ns.FilterLog

local callbacks = {}

-- 注册判定回调。回调收到一份判定记录（结构见 ChatHook 的 makeDecision）。
function FilterLog.OnDecision(callback)
    callbacks[#callbacks + 1] = callback
end

-- 分发一份判定。单个回调抛错只打断它自己：打印后继续通知后面的监听者，
-- 否则评分没写盘会让过滤信息 tab 也跟着丢记录。
function FilterLog.Notify(decision)
    for i = 1, #callbacks do
        local ok, err = pcall(callbacks[i], decision)
        if not ok then
            print(string.format(ns.Locale.PLUGIN_ERROR, tostring(err)))
        end
    end
end

return FilterLog
