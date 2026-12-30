return function(internal)
    ---@class _KFiniteStateMachineInternal
    internal = internal

    ---SHARED, ABSTRACT<br/>
    ---State class for use with KFiniteStateMachine.
    ---@class KState
    KState,getPriv = KClass(nil,{AbstractConstructor = function() end})

    local getProtected = getPriv(KState).GetProtected

    ---SHARED, ABSTRACT<br/>
    ---Defines the string used to switch to this state in a statemachine.
    ---@return string?
    function KState:GetName() end

    ---SHARED, VIRTUAL<br/>
    ---Callback when entering this state in a statemachine.<br/>
    ---<u>Do not try to change states in this method!<u/>
    function KState:OnEnter() end

    ---SHARED, VIRTUAL<br/>
    ---Callback when leaving this state in a statemachine.
    ---<u>Do not try to change states in this method!<u/>
    function KState:OnExit() end

    ---SHARED<br/>
    ---Sets the current state of the parent statemachine.<br/>
    ---Pass nil as the name argument to stop execution of the statemachine.
    ---@param ... any Arguments to pass into the new state's constructor
    ---@param name? string
    function KState:ChangeState(name,...)
        local parent = getPriv(self).ParentReference()
        if parent then parent:SetState(name,...) end
    end

    ---@param state KState
    ---@param statemachine KFiniteStateMachine
    ---@param globals table
    function internal.SetupState(state,statemachine,globals)
        local priv = getPriv(state)
        priv.ParentReference = KWeakReference(statemachine)

        local protected = getProtected(state)
        table.Merge(protected,globals,true)
    end
end