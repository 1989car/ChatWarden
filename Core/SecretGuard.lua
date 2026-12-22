-- 机密值守卫：把「受限状态下客户端载荷值可能是机密值」这一平台不变量
-- 收敛到一个模块。所有需要判断“这个值现在读不读得到”的调用方都从这里取函数，
-- 具体哨兵（\1 开头的 kstring）与引擎探针（canaccessvalue / canaccesstable）
-- 的绑定细节只在本文件出现一次。
--
-- 游戏内（Forever 16001）：受限状态下 ChatMsg 系载荷字段可能返回机密值，
-- 直接 tostring / 拼接会立刻报错；canaccessvalue(value) 探测后才能安全访问。
-- 离线测试环境没有这两个全局探针：一律按“可访问”处理，模拟正常状态。
local SecretGuard = {}

-- 值当前可访问吗？
-- nil / 非引擎探针环境 → 可访问；探针返回 true → 可访问，否则不可访问。
function SecretGuard.CanAccess(value)
    if value == nil then
        return true
    end
    local probe = canaccessvalue
    if type(probe) ~= "function" then
        return true
    end
    local ok, accessible = pcall(probe, value)
    return ok and accessible == true
end

-- 表值可访问吗？nil / 非表 / 无 canaccesstable 探针 → 可访问。
function SecretGuard.CanAccessTable(value)
    if type(value) ~= "table" then
        return true
    end
    local probe = canaccesstable
    if type(probe) ~= "function" then
        return true
    end
    local ok, accessible = pcall(probe, value)
    return ok and accessible == true
end

-- 可访问时返回原值，否则返回 nil。
function SecretGuard.Accessible(value)
    if value ~= nil and SecretGuard.CanAccess(value) then
        return value
    end
    return nil
end

-- 可访问字符串：只接受 string 类型，且探针通过且非空，否则返回 nil。
function SecretGuard.AccessibleString(value)
    if type(value) == "string" and value ~= "" and SecretGuard.CanAccess(value) then
        return value
    end
    return nil
end

-- 游戏内挂到插件私有表供 API 层取用（.toc 加载丢弃返回值，必须显式挂载）。
-- 离线测试 loadModule 无参调用，addonNS 为 nil，靠返回值接线。
local _, addonNS = ...
if addonNS then
    addonNS.SecretGuard = SecretGuard
end

return SecretGuard
