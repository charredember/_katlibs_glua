---@class _KFiniteStateMachineInternal
local internal = {}
include("kfinitestatemachine/state.lua")(internal)
local setupState = internal.SetupState

local function callStateCallbacks(stateCallbacks,stateName)
    for _,callback in pairs(stateCallbacks) do
        ProtectedCall(callback,stateName)
    end
end

local getPriv
---SHARED<br/>
---State machine implementation.
---@class KFiniteStateMachine
---@overload fun(states: KState[]): KFiniteStateMachine
KFiniteStateMachine,getPriv = KClass(function(states)
    local stateTable = {}

    for _,class in pairs(states) do
        assert(KClass.Is(class,KState),"State class does not derive from KState!")
        local name = class:GetName()
        assert(isstring(name),"State does not implement abstract GetName() method!")
        ---@cast name string
        assert(stateTable[name] == nil,string.format("Duplicate state name [%s]!",name))
        stateTable[name] = class
    end

    return {
        Lock = false,
        StateTable = stateTable,
        StateCallbacks = {},
        StateGlobals = {},
        CurrentState = nil,
    }
end)

---SHARED<br/>
---Sets the current state of the statemachine.<br/>
---Pass nil as the name argument to stop execution of the statemachine.
---@param ... any Arguments to pass into the new state's constructor
---@param name? string
function KFiniteStateMachine:SetState(name,...)
    local priv = getPriv(self)
    assert(not priv.Lock,"Cannot change states while the statemachine is already changing states!")

    priv.Lock = true
    local ok,err = pcall(function(...)
        local currState = priv.CurrentState
        priv.CurrentState = nil
        if currState then currState:OnExit() end

        if name == nil then return end

        local class = priv.StateTable[name]
        assert(class,string.format("Unknown state name [%s]!", tostring(name)))
        local newState = class(...)
        setupState(newState,self,priv.StateGlobals)
        newState:OnEnter()
        priv.CurrentState = newState

        callStateCallbacks(priv.StateCallbacks,name)
    end,...)

    priv.Lock = false
    if not ok then error(err,0) end
end

---SHARED<br/>
---Gets the current state object of the statemachine.
function KFiniteStateMachine:GetState()
    return getPriv(self).CurrentState
end

---SHARED<br/>
---Sets the globals all newly created states in this statemachine will inherit in their protected table.<br/>
---<u>(Not available until after the state's constructor!!)</u>
---@param globals table
function KFiniteStateMachine:SetGlobals(globals)
    local copy = {}
    table.Merge(copy,globals,true)
    getPriv(self).StateGlobals = copy
end

---SHARED<br/>
---Sets a named callback to be called when the state of this statemachine changes.<br/>
---Pass nil to remove the callback.<br/>
---<u>Do not try to change states in a callback!<u/>
---@param key string
---@param callback fun(name: string)?
function KFiniteStateMachine:SetStateCallback(key,callback)
    getPriv(self).StateCallbacks[key] = callback
end