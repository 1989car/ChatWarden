-- 极简断言工具：只依赖 Lua 5.1 标准库
local H = {}

H.failures = {}
H.passed = 0

-- 加载一个 Core 模块文件。
-- Core 文件的写法是「局部表 + return 该表」，因此这里用 loadfile 直接执行，
-- 拿到它 return 的模块表。loadfile / setfenv 只在本地解释器里可用，
-- 这些文件不会进入游戏。
local function loadModule(path)
    local chunk = assert(loadfile(path))
    return chunk()
end

H.loadModule = loadModule

-- 以指定插件私有表加载 API 层文件：file 里的 `local ADDON_NAME, ns = ...` 会拿到 ns
function H.loadModuleWithNS(path, ns)
    local chunk = assert(loadfile(path))
    return chunk("ChatWarden", ns)
end

function H.assertEqual(actual, expected, message)
    if actual == expected then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望: %s\n    实际: %s",
            message or "断言失败",
            tostring(expected),
            tostring(actual)
        )
    end
end

function H.assertTrue(value, message)
    H.assertEqual(value and true or false, true, message)
end

function H.assertFalse(value, message)
    H.assertEqual(value and true or false, false, message)
end

function H.assertNil(value, message)
    H.assertEqual(value, nil, message)
end

function H.assertNotNil(value, message)
    H.assertEqual(value ~= nil, true, message)
end

function H.assertNear(actual, expected, tolerance, message)
    if type(actual) == "number" and math.abs(actual - expected) <= tolerance then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望: %s (+/- %s)\n    实际: %s",
            message or "数值断言失败",
            tostring(expected), tostring(tolerance), tostring(actual)
        )
    end
end

function H.assertContains(haystack, needle, message)
    if type(haystack) == "string" and haystack:find(needle, 1, true) then
        H.passed = H.passed + 1
    else
        H.failures[#H.failures + 1] = string.format(
            "%s\n    期望包含: %s\n    实际: %s",
            message or "字符串包含断言失败", tostring(needle), tostring(haystack)
        )
    end
end

function H.report()
    if #H.failures == 0 then
        print(string.format("PASS: %d 项断言全部通过", H.passed))
        return 0
    end
    print(string.format("FAIL: %d 项失败, %d 项通过", #H.failures, H.passed))
    for i = 1, #H.failures do
        print(string.format("  [%d] %s", i, H.failures[i]))
    end
    return 1
end

return H
