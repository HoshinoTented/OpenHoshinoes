local component = require("component")
local export = {}

function export.loadComponent(name)
    local l = {}

    for key, value in pairs(component.list()) do
        if value == name then
            table.insert(l, key)
        end
    end

    return l
end

return export