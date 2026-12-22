-- 测试入口：加载 Core 层并执行断言
-- 用法: "D:/Dev/lua-5.1.5_Win64_bin/lua5.1.exe" tests/run.lua
package.path = "./?.lua;" .. package.path

local H = require("tests.harness")

local TEST_FILES = {
    "tests.test_storage",
    "tests.test_keywordfilter",
    "tests.test_scoreengine",
    "tests.test_scoreengine_equivalence",
    "tests.test_behavior",
    "tests.test_policy",
    "tests.test_blacklist",
    "tests.test_playerregistry",
    "tests.test_listeditor",
    "tests.test_secretguard",
    "tests.test_chathook",
    "tests.test_watchdog",
    "tests.test_rawlog",
    "tests.test_chatpayload",
    "tests.test_filterlog",
    "tests.test_scorestore",
    "tests.test_halflife",
    "tests.test_filteredinfo",
    "tests.test_settingspanel",
    "tests.test_minimapbutton",
    "tests.test_lifecycle",
}

for _, name in ipairs(TEST_FILES) do
    local ok, err = pcall(require, name)
    if not ok then
        print(string.format("加载测试文件失败: %s\n%s", name, tostring(err)))
        os.exit(1)
    end
end

os.exit(H.report())
