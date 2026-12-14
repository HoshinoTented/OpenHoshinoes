local export = {}

---@param arr any[]
---@param f fun(any): boolean
---@param keep_key boolean? 是否保留键, 只有一般在 arr 是 table 时用
function export.filter(arr, f, keep_key)
    local result = {}

    for k, v in pairs(arr) do
        if f(v) then
            if keep_key then
                result[k] = v
            else
                table.insert(result, v)
            end
        end
    end

    return result
end

---@param arr any
---@param init any
---@param f fun(acc: any, v: any): any
function export.fold(arr, init, f)
    local acc = init

    for _, v in pairs(acc) do
        acc = f(acc, v)
    end

    return acc
end

--- iterate two elements and produce one
--- i.e. { 1, 2, 3, 4, 5 } with scan((l, r) => l + r) produce { 3, 5, 7, 9 }
function export.scan(arr, f)
    local result = {}

    for i = 1, #arr - 1 do
        local l = arr[i]
        local r = arr[i + 1]
        table.insert(result, f(l, r))
    end

    return result
end

function export.pretty_table(arr)
    print("{")
    for k, v in pairs(arr) do
        print("  " .. k .. " = " .. v)
    end
    print("}")
end

return export