local SYSTEM_NAME = "KClass"

local setmetatable = setmetatable
local getmetatable = getmetatable
local newproxy = newproxy
local ProtectedCall = ProtectedCall

local luaShutdown = false
local classInternalsLookup = setmetatable({},{__mode = "k"})

---@class _KClassParams
---@field Destructor fun(priv: table)? A destructor for objects of this class to be called when they are cleaned by the GC.

---@alias KClassPrivGetter (fun(any: any): any) A function that is used to access the private table of a class or object.
---@alias KClassConstructor (fun(...): table?) A constructor for a KClass.

local currObj

local destructors = setmetatable({},{__mode = "k"})
local finalizerData = setmetatable({},{__mode = "k"})

local function implementDestructors(classInternals)
	local destructor = classInternals.Destructor
	if not destructor then return end

	local prototype = newproxy(true)
	getmetatable(prototype).__gc = function(proxy)
		if luaShutdown then return end --can cause ENGINE CRASHES if we're not careful
		local data = finalizerData[proxy]
		if not data then return end

		ProtectedCall(destructor,data)
	end

	classInternals.FinalizerPrototype = prototype
end

local function createObjectFactory(classInternals,constructor)
	local privDirectory = classInternals.PrivDirectory
	local prototype = classInternals.FinalizerPrototype
	local objectMetatable = classInternals.ObjectMetatable
	objectMetatable.__index = classInternals.Class

	if prototype then
		return function(...)
			local object = setmetatable({},objectMetatable)
			local prev = currObj
			currObj = object
			local ok,priv = pcall(constructor,...)
			currObj = prev
			if not ok then error(priv,0) end

			priv = priv or {}
			privDirectory[object] = priv

			local proxy = newproxy(prototype)
			finalizerData[proxy] = priv
			destructors[object] = proxy
			return object
		end
	end

	return function(...)
		local object = setmetatable({},objectMetatable)
		local prev = currObj
		currObj = object
		local ok,priv = pcall(constructor,...)
		currObj = prev
		if not ok then error(priv,0) end

		privDirectory[object] = priv or {}
		return object
	end
end

local function implementPublicConstructor(classInternals)
	local classMetatable = classInternals.Metatable
	local publicConstructor = classInternals.PublicConstructor

	if not publicConstructor then return end

	local publicFactory = createObjectFactory(classInternals,publicConstructor)
	classMetatable.__call = function(_,...)
		return publicFactory(...)
	end
end

---SHARED<br/>
---OOP implementation<br/>
---@class KClass
---@overload fun(publicConstructor?: KClassConstructor, params?: _KClassParams) : (class: table, getPriv: KClassPrivGetter)
KClass = setmetatable({},{
	__call = function(_,publicConstructor,params)
		params = params or {}
		KError.ValidateNullableArg("publicConstructor",KVarConditions.Function(publicConstructor))
		KError.ValidateNullableArg("params.Destructor",KVarConditions.Function(params.Destructor))

		local objectMetatable = {}
		local classMetatable = {}
		local class = setmetatable({},classMetatable)
		local classPrivDirectory = setmetatable({},{__mode = "k"})
		local classInternals = {
			Class = class,
			Metatable = classMetatable,
			PrivDirectory = classPrivDirectory,
			PublicConstructor = publicConstructor,
			Destructor = params.Destructor,
			ObjectMetatable = objectMetatable,
			FinalizerPrototype = nil,
		}
		classInternalsLookup[class] = classInternals

		implementDestructors(classInternals)
		implementPublicConstructor(classInternals)

		---@class _KClassPriv
		local classPriv = {
			GetFactory = function(constructor) return createObjectFactory(classInternals,constructor) end,
			Instantiate = createObjectFactory(classInternals,function(priv) return priv end),
			GetObjectMeta = function() return objectMetatable end,
		}
		classPrivDirectory[class] = classPriv

		local function getPriv(obj)
			return classPrivDirectory[obj]
		end

		return class,getPriv
	end
})

---SHARED, STATIC<br/>
---Get the current public object being instantiated.<br/>
---<b><u>Can only be called inside constructors!<u/><b/>
function KClass.GetSelf()
	return currObj
end

---SHARED, STATIC<br/>
---Check if object is a KClass object instance.
---@param object any
---@param comparisonClass? any If supplied, checks if the object is an instance of this exact class.
function KClass.Is(object,comparisonClass)
	if not istable(object) then return false end

	local mt = getmetatable(object)
	local objectClass = mt and mt.__index
	if not objectClass then return false end

	if not classInternalsLookup[objectClass] then return false end

	if not comparisonClass then return true end
	return objectClass == comparisonClass
end

hook.Add("ShutDown",SYSTEM_NAME,function()
	luaShutdown = true
end)