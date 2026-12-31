if KModule then KModule.DisposeAll() end

local GLOBAL_HOOK_BLACKLIST = {
    KClientPostInit = true,
}

local NETSTRING_KMODULE = "KModule"
if SERVER then util.AddNetworkString(NETSTRING_KMODULE) end

local NETSTRING_KMODULE_SETUP = "KModuleSetup"
local NET_ENUMS_SETUP = {
    --SV TO CL
    INITIALIZE_WITH_NETSTRING_UIDS = 1,
    NEW_NETSTRING_UID = 2,

    --CL TO SV
    AWAITING_NETSTRING_UIDS = 1,
    INITIALIZED = 2,
}

local netStartSetup,netReceiveSetup

local function getOrAddChildTable(parentTab,childTabKey,callbackIfAdd)
    local childTable = parentTab[childTabKey]
    if childTable ~= nil then return childTable end

    childTable = {}
    if callbackIfAdd then callbackIfAdd(childTable) end
    parentTab[childTabKey] = childTable
    return childTable
end

local function removeChildTableKey(parentTab,childTabKey,childKey,callbackIfChildTabEmpty)
    local childTable = parentTab[childTabKey]
    if not childTable then return end

    childTable[childKey] = nil
    if not table.IsEmpty(childTable) then return end
    parentTab[childTabKey] = nil
    if callbackIfChildTabEmpty then callbackIfChildTabEmpty() end
end

local function obscureGlobalFunctionsInEnv(moduleEnv,globalLibraryName,functionTable)
    moduleEnv[globalLibraryName] = setmetatable(functionTable,{__index = _G[globalLibraryName]})
end

local function addGlobalHook(hookFunctionsTable,hookType,onHookError)
    hook.Add(hookType,"KModule",function(...)
        for key,func in pairs(hookFunctionsTable) do
            local worked,value
            if isstring(key) then
                worked,value = xpcall(func,onHookError,...)
            elseif not IsValid(key) then
                hookFunctionsTable[key] = nil
                continue
            else
                worked,value = xpcall(func,onHookError,key,...)
            end

            if not worked then
                hookFunctionsTable[key] = nil
                continue
            end

            if value ~= nil then return value end
        end
    end)
end

local function removeGlobalHook(hookType)
    hook.Remove(hookType,"KModule")
end

local activeModules = {}
local moduleHooks = {}
local netstringItr = -1
local netReceivers = {}

local getPriv
---SHARED<br/>
---A pcall wrapper for code that allows for modular code that can be stopped at any time.
---@class KModule
---@overload fun(moduleName: string, entryPoint: fun(...), env : table?): KModule
KModule,getPriv = KClass(function(moduleName,entryPoint,callerEnv)
    KError.ValidateArg("moduleName",KVarConditions.String(moduleName))
    KError.ValidateArg("entryPoint",KVarConditions.Function(entryPoint))
    if callerEnv then KError.ValidateArg("callerEnv",KVarConditions.Table(callerEnv)) end

    if activeModules[moduleName] then activeModules[moduleName]:Dispose() end

    local valid = true
    local this = KClass.GetSelf()
    activeModules[moduleName] = this
    local localHooks = {}
    local disposeCBs = {}
    local localNetUIDLookup = {}

    local reportError,dispose,addDisposeCB,isValid
    local removeLocalHook,addLocalHook,onHookError
    local sendAllNetStringsToClient,updateWithNewNetstring,getNetUID
    local addNetworkString,netStartLocal,netReceiveLocal

    do --general
        function reportError(trace)
            hook.Run("KModuleError",moduleName,debug.traceback(trace,5))
        end

        function dispose()
            if not valid then return end
            valid = false

            for hookType,tab in pairs(localHooks) do
                for localizedName in pairs(tab) do
                    local globalTab = moduleHooks[hookType]
                    if globalTab then
                        globalTab[localizedName] = nil
                    end
                    tab[localizedName] = nil
                end

                local globalTab = moduleHooks[hookType]
                if not globalTab or table.IsEmpty(globalTab) then
                    removeGlobalHook(hookType)
                    moduleHooks[hookType] = nil
                end
            end

            for key,func in pairs(disposeCBs) do
                if istable(key) and not IsValid(key) then continue end
                xpcall(func,reportError)
            end

            for _,netUID in pairs(localNetUIDLookup) do
                netReceivers[netUID] = nil
            end

            if activeModules[moduleName] == this then activeModules[moduleName] = nil end
        end

        function addDisposeCB(key,callback)
            if callback then KError.ValidateArg("callback",KVarConditions.Function(callback)) end
            disposeCBs[key] = callback
        end

        function isValid() return valid end
    end

    do --hooks
        function onHookError(trace)
            dispose()
            reportError(trace)
        end

        function addLocalHook(hookType,hookName,callback)
            if not valid then return end

            local localizedHookName = string.format("%s:%s",moduleName,hookName)
            local function callbackIfNewHook(hookFunctionsTable)
                addGlobalHook(hookFunctionsTable,hookType,onHookError)
            end

            if not GLOBAL_HOOK_BLACKLIST[hookType] then
                getOrAddChildTable(moduleHooks,hookType,callbackIfNewHook)[localizedHookName] = callback
            end
            getOrAddChildTable(localHooks,hookType)[localizedHookName] = callback
        end

        function removeLocalHook(hookType,hookName)
            if not valid then return end

            local localizedHookName = string.format("%s:%s",moduleName,hookName)
            local function callbackIfLastHook()
                removeGlobalHook(hookType)
            end

            removeChildTableKey(moduleHooks,hookType,localizedHookName,callbackIfLastHook)
            removeChildTableKey(localHooks,hookType,localizedHookName)
        end

        function runLocalHook(hookType,...)
            local hookTable = localHooks[hookType]
            if not hookTable then return end

            local argCount = select("#",...)
            local args = {...}
            local returns = {}
            local returnCount = 0

            for _,callback in pairs(hookTable) do
                if not valid then break end
                if not isfunction(callback) then continue end

                local worked,value = xpcall(callback,onHookError,unpack(args,1,argCount))
                if not worked then break end

                if value ~= nil then
                    returnCount = returnCount + 1
                    returns[returnCount] = value
                    if returnCount >= 6 then break end
                end
            end

            return unpack(returns,1,returnCount)
        end
    end

    do --net
        if SERVER then
            function sendAllNetStringsToClient(ply)
                netStartSetup(NET_ENUMS_SETUP.INITIALIZE_WITH_NETSTRING_UIDS)
                net.WriteString(moduleName)
                net.WriteUInt(table.Count(localNetUIDLookup),32)
                for netstring,netUID in pairs(localNetUIDLookup) do
                    net.WriteString(netstring)
                    net.WriteUInt(netUID,32)
                end
                net.Send(ply)
            end

            function addNetworkString(netstring)
                if localNetUIDLookup[netstring] then return end

                netstringItr = netstringItr + 1
                updateWithNewNetstring(netstring,netstringItr)

                netStartSetup(NET_ENUMS_SETUP.NEW_NETSTRING_UID)
                net.WriteString(moduleName)
                net.WriteString(netstring)
                net.WriteUInt(netstringItr,32)
                net.Broadcast()
            end
        elseif CLIENT then
            netStartSetup(NET_ENUMS_SETUP.AWAITING_NETSTRING_UIDS)
            net.WriteString(moduleName)
            net.SendToServer()
        end

        function updateWithNewNetstring(netstring,netUID)
            localNetUIDLookup[netstring] = netUID
        end

        function getNetUID(netstring)
            local netUID = localNetUIDLookup[netstring]
            if not netUID then error("Didn't pool network string using util.AddNetworkString serverside!") end
            return netUID
        end

        function netStartLocal(netstring)
            net.Start(NETSTRING_KMODULE)
            net.WriteUInt(getNetUID(netstring),32)
        end

        function netReceiveLocal(netstring,callback)
            netReceivers[getNetUID(netstring)] = callback
        end
    end

    local moduleEnv = setmetatable({},{__index = callerEnv})
    do --env setup
        if SERVER then
            obscureGlobalFunctionsInEnv(moduleEnv,"util",{
                AddNetworkString = addNetworkString,
            })
        end

        obscureGlobalFunctionsInEnv(moduleEnv,"hook",{
            Add = addLocalHook,
            Remove = removeLocalHook,
            Run = runLocalHook,
        })

        obscureGlobalFunctionsInEnv(moduleEnv,"net",{
            Start = netStartLocal,
            Receive = netReceiveLocal,
        })

        moduleEnv.CurrKModule = {
            AddDisposeCB = addDisposeCB,
            Dispose = dispose,
        }

        moduleEnv.CompileString = function(code,id,handleError)
            local result = CompileString(code,id,handleError)

            if isfunction(result) then
                ---@cast result function
                setfenv(result,moduleEnv)
            end

            return result
        end

        moduleEnv._G = moduleEnv
    end

    local function run()
        setfenv(entryPoint,moduleEnv)
        xpcall(entryPoint,onHookError)
    end
    if SERVER then run() end

    return {
        Name = moduleName,
        Dispose = dispose,
        IsValid = isValid,
        SendAllNetStringsToClient = sendAllNetStringsToClient,
        UpdateWithNewNetstring = updateWithNewNetstring,
        RunLocalHook = runLocalHook,
        Run = run,
        ClientInitialized = false,
    }
end)

function KModule:GetName() return getPriv(self).Name end
function KModule:Dispose() getPriv(self).Dispose() end
function KModule:IsValid() return getPriv(self).IsValid() end

function KModule.GetActiveModules()
    local result = {}
    for k,v in pairs(activeModules) do
        result[k] = v
    end

    return result
end

function KModule.DisposeAll()
    for _,v in pairs(activeModules) do
        v:Dispose()
    end
end

hook.Add("KatLibsLoaded","KModule",function()
    netStartSetup,netReceiveSetup = KEnumNetMsg(NETSTRING_KMODULE_SETUP,NET_ENUMS_SETUP)

    if SERVER then
        netReceiveSetup(NET_ENUMS_SETUP.AWAITING_NETSTRING_UIDS,function(ply)
            local moduleName = net.ReadString()
            local module = activeModules[moduleName]
            if not IsValid(module) then return end

            getPriv(module).SendAllNetStringsToClient(ply)
        end)

        netReceiveSetup(NET_ENUMS_SETUP.INITIALIZED,function(ply)
            local moduleName = net.ReadString()
            local module = activeModules[moduleName]
            if not IsValid(module) then return end

            local priv = getPriv(module)
            priv.ClientInitialized = true
            priv.RunLocalHook("KClientPostInit",ply)
        end)
    elseif CLIENT then
        netReceiveSetup(NET_ENUMS_SETUP.INITIALIZE_WITH_NETSTRING_UIDS,function(ply)
            local moduleName = net.ReadString()
            local module = activeModules[moduleName]
            if not IsValid(module) then return end

            local priv = getPriv(module)
            local count = net.ReadUInt(32)

            for _ = 1,count do
                local netstring = net.ReadString()
                local netUID = net.ReadUInt(32)
                priv.UpdateWithNewNetstring(netstring,netUID)
            end
            priv.Run()

            netStartSetup(NET_ENUMS_SETUP.INITIALIZED)
            net.WriteString(moduleName)
            net.SendToServer()
        end)

        netReceiveSetup(NET_ENUMS_SETUP.NEW_NETSTRING_UID,function(ply)
            local moduleName = net.ReadString()
            local module = activeModules[moduleName]
            if not IsValid(module) then return end

            local netstring = net.ReadString()
            local netUID = net.ReadUInt(32)
            getPriv(module).UpdateWithNewNetstring(netstring,netUID)
        end)
    end
end)

net.Receive(NETSTRING_KMODULE,function(len,ply)
    local netUID = net.ReadUInt(32)
    local netCallback = netReceivers[netUID]
    if not netCallback then return end
    netCallback(len,ply)
end)

---SHARED,STATIC<br/>
---Methods to interact with the current KModule context, if in one.
CurrKModule = {}

---SHARED,STATIC<br/>
---Adds a callback to be called when the current module is disposed.
---@param key any
---@param callback function
function CurrKModule.AddDisposeCB(key,callback)
    Error("Not currently in a module context!")
end

---SHARED,STATIC<br/>
---Disposes the current KModule
function CurrKModule.Dispose()
    Error("Not currently in a module context!")
end