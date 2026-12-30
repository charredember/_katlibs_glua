local FIRST = 1

---@generic T
---@alias KWeakReference<T> fun(): T?

---SHARED<br/>
---A lightweight reference to an object that does not prevent GC cleanup on that object.
---@generic T
---@return KWeakReference<T>
KWeakReference = function(obj)
    local lookup = setmetatable({},{__mode = "v"})
    lookup[FIRST] = obj
    return function() return lookup[FIRST] end
end