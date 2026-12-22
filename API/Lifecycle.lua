-- 启停协调：插件「启用/停用」这一动作的唯一入口。
--
-- 启停不变量是「过滤器 ⇔ 看门狗 ⇔ 小地图图标色」三者同开同关。此前这条链路
-- 散布在三处手写（ChatWarden.lua 引导、SettingsPanel.SetEnabled、小地图左键
-- 经 SetEnabled 绕回），任何一处改动都可能让不变量漂移；收敛到本模块后，
-- 各触发路径只负责「决定开关值」，实际生效统一走 SetRunning。
local _, ns = ...

ns.Lifecycle = ns.Lifecycle or {}

local Lifecycle = ns.Lifecycle

-- 应用「启用插件」开关：写存档 + 启停聊天过滤器与看门狗 + 同步小地图按钮颜色。
-- 幂等但不去重：引导期存档里已是 enabled=true，仍要真正 Enable 一次过滤器。
-- 返回写入库后的最终状态（布尔），调用方可直接用它打印提示。
function Lifecycle.SetRunning(newValue)
    local db = ns.Storage.GetDB()
    local enabled = newValue and true or false
    db.settings.enabled = enabled
    if enabled then
        ns.ChatHook.Enable()
        -- 看门狗与过滤器同开同关：插件停用时回调不来是正常状态
        if ns.PipelineWatchdog then
            ns.PipelineWatchdog.Start()
        end
    else
        ns.ChatHook.Disable()
        if ns.PipelineWatchdog then
            ns.PipelineWatchdog.Stop()
        end
    end
    -- 小地图按钮可能尚未初始化（离线测试 / 早于 Init 的调用）：留空守卫
    if ns.MinimapButton then
        ns.MinimapButton.Refresh()
    end
    return enabled
end

return Lifecycle
