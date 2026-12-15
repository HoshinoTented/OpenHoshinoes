-- 自动补充源质
-- 要求:
-- + 一个转运器, aspectContainerSide 侧放置带有安瓿的容器, fakePlayerSide 侧放置活化工作台 (并配置右键 + 红石控制)
-- + 一个红石 IO, rsOutputSide 侧放置活化工作台
-- + 一个 ME 控制器/接口, 连接到适配器
--
-- 使用 Ctrl + Alt + C 中断程序

local term = require("term")
local sides = require("sides")
local component = require("component")
-- 用来与 ae 交互的组件, 取决于适配器接上的是 me 接口 ("me_interface") 还是 me 控制器 ("me_controller")
me_component = "me_interface"

--#region 配置
-- 源质安瓿容器的方向(相对于转运器)
aspectContainerSide = sides.top
-- 活化工作台的方向(相对于转运器)
fakePlayerSide = sides.north
-- 红石组件的输出方向(相对于红石 UI)
rsOutputSide = sides.top
-- gt 蜂箱, 如果为 true 那么会在轮次有 plan 时保证其开启, 并且在所有要素符合要求后关闭
-- 之后再支持 address, 默认取 "gt_machine", 所以 adapter 不能接到两个 gt_machine 上
-- 注意沥水器也被视为 gt_machine
gtBeehouse = false

-- 具体数量取决于安瓿数量, 每个超过 1 的安瓿会额外维护 extra_cap 的源质数量
-- 不过仍然是具有最少数量源质的要素优先补充
-- TODO: 扩展到 2 个 cap, 一个是最低要求, 第二个是最高要求, 优先补充最低要求不满足的要素
-- 如果所有要素都满足最低要求, 那么再补充不满足最高要求的要素
cap = 1024
-- 超过 1 的安瓿会额外提供多少最低限度要求
extra_cap = 512

local ampoulusId = 4346
-- 检查轮次之间的间隔, 不能低于 11
loop_delay = 60

--#endregion

--#region 共享变量

-- 最后一个失败的 aspect
---@type Aspect?
local lastFailure = nil

-- 最后一个成功设置的 aspect, 只要 swap 并且 pulse 成功就算设置
---@type Aspect?
local lastAspect = nil

---要素类型为 lastAspect
---@type number[] 同一要素的网络内源质数量差异检查
local aspectHistory = {}
-- 会算 5 次变化, 也就是最多 6 个数据
local aspectHistoryWindow = 5

--#endregion

DEBUG = false

---@class Aspect
---@field aspect string 全小写, 可以用于 ae 查询
---@field size number 箱子中的安瓿数量
---@field slot number count from 1
---@field cap number
---@field amountInNet number AE 中的源质数量
Aspect = { aspect = "aer", size = 0, slot = 1, cap = 1024, amountInNet = 0, }

--#region Helper

---@param aspect Aspect
---@param amountInNet number
---@return Aspect
local function copy_aspect(aspect, amountInNet)
    return {
        aspect = aspect.aspect,
        size = aspect.size,
        slot = aspect.slot,
        cap = aspect.cap,
        amountInNet = amountInNet
    }
end

local function transposer()
    local t = component["transposer"]

    if t == nil then
        print("Transposer not found")
        return nil
    end

    return t
end

local function AE()
    local ae = component[me_component]

    if ae == nil then
        print("ME Controller/Interface not found")
        return nil
    end

    return ae
end

local function pulse()
    local rs = component["redstone"]

    if rs == nil then
        print("Redstone component not found")
        return false
    end

    rs.setOutput(rsOutputSide, 15)
    rs.setOutput(rsOutputSide, 0)
    return true
end

-- 获取所有可用的安瓿
---@return Aspect[]?
local function get_aspects()
    local t = transposer()

    if t == nil then
        return nil
    end

    local i = t.getAllStacks(aspectContainerSide)
    local result = {}
    local slot = 1

    for item_stack in i do
        local size = item_stack.size
        if size ~= nil and size ~= 0 then
            local aspect = item_stack.aspects
            if aspect ~= nil and aspect[1] ~= nil and item_stack.id == ampoulusId then
                local final_cap = cap + extra_cap * (size - 1)
                local obj = {
                    aspect = string.lower(aspect[1].name),
                    size = size,
                    slot = slot,
                    cap = final_cap,
                    amountInNet = 0,
                }

                -- 允许多个重复的安瓿
                table.insert(result, obj)
            else
                print("Invalid item in aspect container")
            end
        end

        slot = slot + 1
    end

    return result
end

---@param f fun(transposer: any, aspect_container: any, fake_player: any): any
local function with_transposer(f)
    local t = transposer()

    if t == nil then
        return nil
    end

    -- 不要用 getStackInSlot, 那个会抛异常
    local am, am_reason = t.getAllStacks(aspectContainerSide)
    local fp, fp_reason = t.getAllStacks(fakePlayerSide)

    if fp == nil then
        print("Fake player not found: " .. (fp_reason or "nil"))
        return nil
    end

    if am == nil then
        print("Aspect container not found: " .. (am_reason or "nil"))
        return nil
    end

    return f(t, am, fp)
end

--#endregion Helper

--#region UI

--- 在 do_plan 时调用, 记录网络中源质数量
---@param plan Aspect
---@param reset boolean 是否重置 diffHistory
local function record_diff(plan, reset)
    if reset then
        if DEBUG then
            print("Aspect history cleared")
        end

        aspectHistory = {}
    end

    table.insert(aspectHistory, plan.amountInNet)
end

---计算 history 中正变化的数值并求平均
---@param history integer[]
---@param window integer 最多取最后 window 个变化 (也就是 window + 1 个 history 数据)
---@return integer "返回平均变化"
local function avg_speed(history, window)
    if #history <= 1 then
        return 0
    end

    local last = history[1]
    -- 一个正整数列表, 表示每次的增量
    local diffs = {}

    for i = 2, #history do
        local v = history[i]

        if last <= v then
            table.insert(diffs, v - last)
        end

        -- 如果 last <= v, 那么这是个正变化
        -- 否则, last = v, 因为后续的 v 是基于这个 v 进行变化的

        last = v
    end

    local sum = 0
    local num = 0

    for i = 0, window - 1 do
        local idx = #diffs - i

        if idx < 1 then
            break
        end

        local value = diffs[idx]

        sum = sum + value
        num = num + 1
    end

    if num == 0 then
        return 0
    else
        return sum / num
    end
end

-- 渲染信息界面
---@param current Aspect
local function render_info(current)
    if not DEBUG then
        -- get_plan 会打印 debug
        term.clear()
    end

    if lastAspect == nil then
        print("上一个要素: none")
    else
        print("上一个要素: " .. lastAspect.aspect)
        print("在网络中有 x" .. lastAspect.amountInNet)
    end

    print("当前要素: " .. current.aspect)
    print("在网络中有 x" .. current.amountInNet)

    print("当前源质已经检查了 " .. #aspectHistory .. " 次")
    print("平均增长速度: " .. avg_speed(aspectHistory, aspectHistoryWindow) .. " 每 " .. loop_delay .. " 秒")

    print()

    print("日志:")
end

--#endregion UI

--#region GT Beehousing

-- 确保 gt 机器处于 `enable` 状态
---@param enable boolean 是否开启机器
local function beehousing_switch(enable)
    if not gtBeehouse then
        return false
    end

    local beehouse = component["gt_machine"]

    if beehouse == nil then
        return false
    end

    if beehouse.isWorkAllowed() ~= enable then
        print("GT Beehousing enabled: " .. tostring(enable))

        beehouse.setWorkAllowed(enable)
    end

    return true
end

--#endregion GT Beehousing

--#region Core

---获取下一步计划
---@returns Aspect
local function get_plan()
    local aspects = get_aspects();
    local ae = AE();

    if aspects == nil or ae == nil then
        return nil
    end

    -- 一个从 get_aspects 里返回的数组的对象
    ---@type Aspect?
    local lowAspect = nil

    -- 为了避免在两个低要素之间互相切换, 设置如果当前工作没有满足 caps 就不换要素
    -- 先找 lastAspect 的要素
    if lastAspect ~= nil then
        if DEBUG then
            print("Checking current aspect (" .. lastAspect.aspect .. ") in net...")
        end

        local currentAspectInNet = ae.getEssentiaInNetwork(lastAspect.aspect)
        if currentAspectInNet ~= nil then
            local currentAmount = currentAspectInNet.size

            if DEBUG then
                print("Aspect " .. lastAspect.aspect .. " in net amount: " .. currentAmount)
            end

            if currentAmount >= lastAspect.cap then
                if DEBUG then
                    print("Restore aspect " .. lastAspect.aspect .. " complete")
                end
                -- continue job
            else
                if DEBUG then
                    print("Continue restore aspect " .. lastAspect.aspect)
                end

                return copy_aspect(lastAspect, currentAmount)
            end
        else
            print("Aspect " .. lastAspect.aspect .. " not in net")
            return copy_aspect(lastAspect, 0)
        end
    end

    for i = 1, #aspects do
        local aspect = aspects[i]
        -- aspect.size != 0
        -- 在 AE 里找源质

        if lastFailure ~= nil and lastFailure.aspect == aspect.aspect then
            -- 跳过上次失败的源质
            print("Skip aspect failed last time: " .. aspect.aspect)
        else
            local filter = aspect.aspect;
            local essentiaInNet = ae.getEssentiaInNetwork(filter)

            ---@type number
            local amountInNet

            if essentiaInNet == nil then
                amountInNet = 0
            else
                amountInNet = essentiaInNet.size
            end

            -- 如果网络内的源质不满足最低要求, 并且它目前是更需要补充的源质
            local isLow = amountInNet < aspect.cap and (lowAspect == nil or amountInNet < lowAspect.amountInNet)

            if isLow then
                lowAspect = copy_aspect(aspect, amountInNet);
            end
        end
    end

    if lowAspect == nil then
        print("No aspect needs to restore")
        return nil
    end

    return lowAspect;
end
---清空活化工作台库存
---@param plan Aspect? 将活化工作台库存转移到 `plan.slot`, 如果为 nil 或者该 slot 不兼容则转移到一个空 slot
---@return boolean "是否成功"
local function clear_fake_player_aux(plan, t, am, fp)
    fp.reset()
    local first = fp()

    if first == nil then
        print("No inventory in fake player")
        return false
    end

    local stackSize = first.size

    if stackSize == nil then
        -- no item in inventory
        return true
    end

    if DEBUG then
        print("Fake player inventory: " .. first.label .. "x" .. stackSize)
    end

    -- move to plan.slot
    ---@type number?
    local targetSlot = nil
    if plan ~= nil then
        targetSlot = plan.slot
    end

    if targetSlot ~= nil then
        local result = t.transferItem(fakePlayerSide, aspectContainerSide, stackSize, 1, targetSlot)
        if DEBUG then
            print("clear_fake_player_aux: item moved amount " .. result)
        end

        if result ~= stackSize then
            -- 有两种可能:
            -- 1: 物品不匹配, result 是 0
            -- 2: 物品匹配, 但是双方总和超过一组, result != stackSize, 仍然需要移动剩下的
            print("Fail to move item from fake player to slot " .. targetSlot)
            -- 走后备方案
            targetSlot = nil
        end
    end

    if targetSlot == nil then
        -- find the next available slot
        targetSlot = 1
        local found = false
        am.reset()

        for item in am do
            local size = item.size or 0
            if size == 0 then
                found = true
                break
            end

            targetSlot = targetSlot + 1
        end

        if found then
            local result = t.transferItem(fakePlayerSide, aspectContainerSide, 64, 1, targetSlot)
            if DEBUG then
                print("clear_fake_player_aux: fallback item moved amount " .. result)
            end
            return true
        else
            print("Failed to clear fake player inventory: no space in aspect container")
            return false
        end
    end

    return true
end

local function clear_fake_player(plan)
    return with_transposer(function (t, am, fp)
        return clear_fake_player_aux(plan, t, am, fp)
    end)
end

---@param plan Aspect
---@return boolean "是否成功, 如果不成功主循环会再尝试一次"
local function do_plan_aux(plan, t, am, fp)
    local aspect = plan;
    local slot = aspect.slot;

    local success = t.swap(aspectContainerSide, fakePlayerSide, slot, 1)

    if not success then
        print("Failed to swap item")
        return false
    end

    print("Item swapped: " .. slot)

    -- need time for fake player to act
    os.sleep(5)

    -- 触发脉冲
    success = pulse()

    if not success then
        print("Failed to trigger pulse")
        return false
    end

    print("Pulse triggered")

    lastAspect = plan

    -- ditto
    os.sleep(5)

    -- 清空活化工作台库存
    success = clear_fake_player(plan)

    print("Fake player inventory cleared: " .. tostring(success))

    if not success then
        return false
    end

    return true
end

local function do_plan(plan)
    return with_transposer(function (t, am, fp)
        return do_plan_aux(plan, t, am, fp)
    end)
end

local function validate()
    local r = with_transposer(function (t, am, fp) return {} end)
    if r == nil then
        return false
    end

    r = AE()
    if r == nil then
        return false
    end

    if gtBeehouse then
        local beehouse = component["gt_machine"]
        local name = beehouse.getName()
        if name ~= "basicmachine.industrialapiary" then
            print("Connected gt machine is not industrial apiary, may check?")
            return false
        end
    end

    return true
end

--#endregion Core

local function run()
    if not validate() then
        return
    end


    local failInRow = 0
    while true do
        if not DEBUG then
            term.clear()
        end

        local plan = get_plan()
        -- plan != nil -> if success, 如果无 plan 则 true
        local success = false
        local skip_sleep = false

        if plan ~= nil then
            local changed = lastAspect == nil or lastAspect.aspect ~= plan.aspect

            render_info(plan)
            -- 考虑放到 info 上面?
            record_diff(plan, changed)

            beehousing_switch(true)

            if not changed then
                if DEBUG then
                    print("Duplicated plan, skip")
                end

                -- get_plan 即使返回相同要素的 aspect 也不保证 table 相等
                lastAspect = plan;
                success = true
                skip_sleep = false
            else
                print("Aspect: " .. plan.aspect .. " at slot " .. plan.slot)
                success = do_plan(plan) or false;
                skip_sleep = not success
            end
        else
            print("No plan, do nothing")

            beehousing_switch(false)

            success = true
            skip_sleep = false
        end

        if not success then
            lastFailure = plan

            if failInRow < 3 then
                print("Retrying...")
                failInRow = failInRow + 1
            else
                print("Fail 3 times in a row, no retry")
                skip_sleep = false
            end
        else
            failInRow = 0
        end

        if not skip_sleep then
            os.sleep(loop_delay - 10)
        end
    end
end

return {
    get_aspects = get_aspects,
    get_plan = get_plan,
    do_plan = do_plan,
    with_transposer = with_transposer,
    clear_fake_player = clear_fake_player,
    pulse = pulse,
    main = run
}