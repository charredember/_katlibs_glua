---@class KState
local BASE_STATE = {}
do
    ---SHARED<br/>
    ---Callback when entering this state in a statemachine.<br/>
    ---<u>Do not try to change states in this method!</u>
    function BASE_STATE:OnEnter() end

    ---SHARED<br/>
    ---Callback when exiting this state in a statemachine.<br/>
    ---<u>Do not try to change states in this method!</u>
    function BASE_STATE:OnExit() end

    ---SHARED<br/>
    ---Gets the object this statemachine is operating on, if any.
    function BASE_STATE:GetObject() end

    ---SHARED<br/>
    ---Sets the current state of the parent statemachine.<br/>
    ---Pass nil as the name argument to stop execution of the statemachine.
    ---@param name string|number
    function BASE_STATE:ChangeState(name) end
end

local function callStateCallbacks(callbacks,stateName)
    for _,callback in pairs(callbacks) do
        ProtectedCall(callback,stateName)
    end
end

local getPriv
---SHARED<br/>
---State machine implementation.
---@generic StateType
---@class KFiniteStateMachine<StateType>
---@overload fun(states: {[string|number]: StateType}, object: any): KFiniteStateMachine<StateType>
KFiniteStateMachine,getPriv = KClass(function(templates,object)
    return {
        Lock = false,
        Templates = templates,
        Callbacks = {},
        Object = object,
        CurrentState = nil,
    }
end)

local function newState(statemachine,template)
    local priv = getPriv(statemachine)

    local state = {}
    table.Merge(state,BASE_STATE,true)
    table.Merge(state,template,true)

    function state:ChangeState(name)
        statemachine:SetState(name)
    end

    function state:GetObject()
        return priv.Object
    end

    return state
end

---SHARED<br/>
---Sets the current state of the statemachine.<br/>
---Pass nil as the name argument to stop execution of the statemachine.
---@param name? string|number
function KFiniteStateMachine:SetState(name)
    local priv = getPriv(self)
    assert(not priv.Lock,"Cannot change states while the statemachine is already changing states!")

    priv.Lock = true
    local ok,err = pcall(function()
        local currState = priv.CurrentState
        priv.CurrentState = nil
        if currState then currState:OnExit() end

        if name == nil then return end

        local template = priv.Templates[name]
        assert(template,string.format("Unknown state [%s]!", tostring(name)))
        local state = newState(self,template)
        state:OnEnter()
        priv.CurrentState = state

        callStateCallbacks(priv.Callbacks,name)
    end)

    priv.Lock = false
    if not ok then error(err,0) end
end

---SHARED<br/>
---Gets the current state object of the statemachine.
---@generic StateType
---@param self KFiniteStateMachine<StateType>
---@return StateType
function KFiniteStateMachine:GetState()
    return getPriv(self).CurrentState
end

---SHARED<br/>
---Sets a callback to be called when the state of this statemachine changes.<br/>
---Pass nil to remove the callback.<br/>
---<u>Do not try to change states in a callback!</u>
---@param key string
---@param callback fun(name: string)?
function KFiniteStateMachine:SetCallback(key,callback)
    getPriv(self).Callbacks[key] = callback
end