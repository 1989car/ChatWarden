-- 覆盖 Core/SecretGuard.lua：探针缺失回退、值/表守卫、
-- 可访问过滤与可访问字符串的边界行为。
local H = require("tests.harness")

local SECRET = "\1secret\1"

-- 把全局探针换成测试桩，返回还原函数。
local function stubProbe(name, impl)
    local old = rawget(_G, name)
    if impl == nil then
        _G[name] = nil
    else
        _G[name] = impl
    end
    return function()
        _G[name] = old
    end
end

local function loadSecretGuard()
    return H.loadModule("Core/SecretGuard.lua")
end

local function testCanAccessWithoutProbe()
    local restore = stubProbe("canaccessvalue", nil)
    local SecretGuard = loadSecretGuard()
    H.assertTrue(SecretGuard.CanAccess(nil), "nil 值应视为可访问")
    H.assertTrue(SecretGuard.CanAccess("文本"), "无探针环境应视为可访问")
    restore()
end

local function testCanAccessWithProbe()
    local SecretGuard = loadSecretGuard()
    local restore = stubProbe("canaccessvalue", function(value)
        return value ~= SECRET
    end)
    H.assertTrue(SecretGuard.CanAccess("普通值"), "探针放行的值应可访问")
    H.assertFalse(SecretGuard.CanAccess(SECRET), "探针拒绝的机密值不可访问")
    restore()
end

local function testCanAccessProbeThrowing()
    local SecretGuard = loadSecretGuard()
    local restore = stubProbe("canaccessvalue", function()
        error("cannot access secret")
    end)
    H.assertFalse(SecretGuard.CanAccess(SECRET), "探针抛错应按不可访问处理，不得把异常漏给调用方")
    restore()
end

local function testCanAccessTable()
    local SecretGuard = loadSecretGuard()
    local restore = stubProbe("canaccesstable", function(value)
        return value.readable == true
    end)
    H.assertTrue(SecretGuard.CanAccessTable(nil), "nil 应视为可访问")
    H.assertTrue(SecretGuard.CanAccessTable("字符串"), "非表值应视为可访问")
    H.assertTrue(SecretGuard.CanAccessTable({ readable = true }), "探针放行的表应可访问")
    H.assertFalse(SecretGuard.CanAccessTable({ readable = false }), "探针拒绝的表不可访问")
    local restoreNoProbe = stubProbe("canaccesstable", nil)
    H.assertTrue(SecretGuard.CanAccessTable({}), "无探针环境应视为可访问")
    restoreNoProbe()
    restore()
end

local function testAccessible()
    local SecretGuard = loadSecretGuard()
    local restore = stubProbe("canaccessvalue", function(value)
        return value ~= SECRET
    end)
    H.assertEqual(SecretGuard.Accessible("频道名"), "频道名", "可访问值应原样返回")
    H.assertNil(SecretGuard.Accessible(SECRET), "机密值应过滤为 nil")
    H.assertNil(SecretGuard.Accessible(nil), "nil 应保持 nil")
    restore()
end

local function testAccessibleString()
    local SecretGuard = loadSecretGuard()
    local restore = stubProbe("canaccessvalue", function(value)
        return value ~= SECRET
    end)
    H.assertEqual(SecretGuard.AccessibleString("频道"), "频道", "可访问字符串应原样返回")
    H.assertNil(SecretGuard.AccessibleString(""), "空字符串应返回 nil")
    H.assertNil(SecretGuard.AccessibleString(37), "非字符串应返回 nil")
    H.assertNil(SecretGuard.AccessibleString(SECRET), "机密字符串应返回 nil")
    restore()
end

local function testModuleSurface()
    local SecretGuard = loadSecretGuard()
    for _, name in ipairs({ "CanAccess", "CanAccessTable", "Accessible", "AccessibleString" }) do
        H.assertEqual(type(SecretGuard[name]), "function", "应导出 " .. name)
    end
end

local tests = {
    testCanAccessWithoutProbe = testCanAccessWithoutProbe,
    testCanAccessWithProbe = testCanAccessWithProbe,
    testCanAccessProbeThrowing = testCanAccessProbeThrowing,
    testCanAccessTable = testCanAccessTable,
    testAccessible = testAccessible,
    testAccessibleString = testAccessibleString,
    testModuleSurface = testModuleSurface,
}

for _, fn in pairs(tests) do
    fn()
end
print("PASS: test_secretguard")
return tests
