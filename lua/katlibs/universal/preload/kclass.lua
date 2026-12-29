local SYSTEM_NAME = "KClass"

local unpack = unpack
local select = select
local setmetatable = setmetatable
local getmetatable = getmetatable
local newproxy = newproxy
local ProtectedCall = ProtectedCall

local luaShutdown = false
local classInternalsLookup = setmetatable({},{__mode = "k"})
local metatableLookup = setmetatable({},{__mode = "k"})

---@class _KClassParams
---@field InheritedClass any? A class that this new class will derive from.
---@field Destructor fun(priv: table)? A destructor for objects of this class to be called when they are cleaned by the GC. Base class destructors run after derived ones.
---@field AbstractConstructor KClassConstructor? Marks the class as abstract and defines the protected constructor.

---@class _KClassPriv A table that holds the private members of a class or object.
---@field GetFactory any A method that returns a new constructor for this class.

---@alias KClassPrivGetter (fun(any: any): any) A function that is used to access the private table of a class or object.
---@alias KClassConstructor (fun(...): table?) A constructor for a KClass.

local currObj
local pendingBaseArgs = setmetatable({},{__mode = "k"})

local function implementInheritance(classInternals)
	local class = classInternals.Class
	local classMetatable = classInternals.Metatable
	local classPrivDirectory = classInternals.PrivDirectory
	local inheritedClass = classInternals.InheritedClass

	if inheritedClass then
		local inheritedInternals = classInternalsLookup[inheritedClass]
		classMetatable.__index = inheritedClass

		local inheritedConstructor = inheritedInternals.AbstractConstructor or inheritedInternals.PublicConstructor
		if not inheritedConstructor then error("Cannot inherit from KClass - no public or abstract constructor found!") end

		local basePopulateObjectPriv = inheritedInternals.PopulateObjectPriv
		function classInternals.PopulateObjectPriv(object,constructor,...)
			local priv = constructor(...) or {}
			classPrivDirectory[object] = priv
			local args = pendingBaseArgs[object]
			pendingBaseArgs[object] = nil
			assert(args,"Failed to call KClass.CallBaseConstructor in inherited class!")
			basePopulateObjectPriv(object,inheritedConstructor,unpack(args,1,args.n))
			return priv
		end

		classInternals.ParentClasses = setmetatable({
			[class] = true,
		},{
			__mode = "k",
			__index = inheritedInternals.ParentClasses
		})
	else
		function classInternals.PopulateObjectPriv(object,constructor,...)
			local priv = constructor(...) or {}
			classPrivDirectory[object] = priv
			return priv
		end

		classInternals.ParentClasses = setmetatable({
			[class] = true,
		},{__mode = "k"})
	end
end

local destructors = setmetatable({},{__mode = "k"})
local finalizerData = setmetatable({},{__mode = "k"})

local function implementDestructors(classInternals)
	local inheritedClass = classInternals.InheritedClass
	local inherited = inheritedClass and classInternalsLookup[inheritedClass]
	local parentLevels = inherited and inherited.DestructorLevels

	if not classInternals.Destructor then
		classInternals.DestructorLevels = parentLevels
		classInternals.FinalizerPrototype = inherited and inherited.FinalizerPrototype
		return
	end

	local levels = {classInternals} --derived first
	if parentLevels then
		for i = 1,#parentLevels do levels[i + 1] = parentLevels[i] end
	end
	local count = #levels

	local prototype = newproxy(true)
	getmetatable(prototype).__gc = function(proxy)
		if luaShutdown then return end --can cause ENGINE CRASHES if we're not careful
		local data = finalizerData[proxy]
		if not data then return end --the prototype itself has no data

		if count == 1 then
			ProtectedCall(levels[1].Destructor,data)
		else
			for i = 1,count do ProtectedCall(levels[i].Destructor,data[i]) end
		end
	end

	classInternals.DestructorLevels = levels
	classInternals.FinalizerPrototype = prototype
end

local function createObjectFactory(classInternals,constructor)
	local populateObjectPriv = classInternals.PopulateObjectPriv
	local levels = classInternals.DestructorLevels
	local prototype = classInternals.FinalizerPrototype
	local count = levels and #levels or 0
	local objectMetatable = classInternals.ObjectMetatable
	objectMetatable.__index = classInternals.Class

	return function(...)
		local object = setmetatable({},objectMetatable)
		local prev = currObj
		currObj = object
		local ok,err = pcall(populateObjectPriv,object,constructor,...)
		currObj = prev
		if not ok then error(err,0) end

		if prototype then
			local proxy = newproxy(prototype) --shares the prototype's metatable
			if count == 1 then
				finalizerData[proxy] = levels[1].PrivDirectory[object]
			else
				local data = {}
				for i = 1,count do data[i] = levels[i].PrivDirectory[object] end
				finalizerData[proxy] = data
			end
			destructors[object] = proxy
		end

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

local function getObjectProtectedGetter(class,classProtectedDirectory)
	return function(obj)
		local internals = metatableLookup[getmetatable(obj)] or classInternalsLookup[obj]
		if not internals or not internals.ParentClasses[class] then return end

		local protected = classProtectedDirectory[obj]
		if not protected then
			protected = {}
			classProtectedDirectory[obj] = protected
		end
		return protected
	end
end

---SHARED<br/>
---OOP implementation<br/>
---@class KClass
---@overload fun(publicConstructor?: KClassConstructor, params?: _KClassParams) : (class: table, getPriv: KClassPrivGetter)
KClass = setmetatable({},{
	__call = function(_,publicConstructor,params)
		params = params or {}
		local abstractConstructor = params.AbstractConstructor
		local inheritedClass = params.InheritedClass
		local inheritedInternals = inheritedClass and classInternalsLookup[inheritedClass]
		KError.ValidateNullableArg("publicConstructor",KVarConditions.Function(publicConstructor))
		KError.ValidateNullableArg("params.Destructor",KVarConditions.Function(params.Destructor))
		KError.ValidateNullableArg("params.AbstractConstructor",KVarConditions.Function(params.AbstractConstructor))
		assert(abstractConstructor == nil or publicConstructor == nil,"Cannot have both a public and abstract constructor!")
		assert(inheritedClass == nil or inheritedInternals ~= nil,"params.InheritedClass is not a KClass!")

		local objectMetatable = {}
		local classMetatable = {}
		local class = setmetatable({},classMetatable)
		local classPrivDirectory = setmetatable({},{__mode = "k"})
		local classProtectedDirectory = inheritedInternals and inheritedInternals.ProtectedDirectory or setmetatable({},{__mode = "k"})
		local classInternals = {
			Class = class,
			Metatable = classMetatable,
			PrivDirectory = classPrivDirectory,
			ProtectedDirectory = classProtectedDirectory,
			PublicConstructor = publicConstructor,
			AbstractConstructor = params.AbstractConstructor,
			InheritedClass = params.InheritedClass,
			Destructor = params.Destructor,
			ObjectMetatable = objectMetatable,
			ParentClasses = nil,
			PopulateObjectPriv = nil,
			DestructorLevels = nil,
			FinalizerPrototype = nil,
		}
		classInternalsLookup[class] = classInternals
		metatableLookup[objectMetatable] = classInternals

		implementInheritance(classInternals)
		implementDestructors(classInternals) --must run before any factory is created
		implementPublicConstructor(classInternals)

		classPrivDirectory[class] = {
			GetFactory = function(constructor) return createObjectFactory(classInternals,constructor) end,
			Instantiate = createObjectFactory(classInternals,function(priv) return priv end),
			GetObjectMeta = function() return objectMetatable end,
			GetProtected = getObjectProtectedGetter(class,classProtectedDirectory),
		}

		local function getPriv(obj)
			return classPrivDirectory[obj]
		end

		return class,getPriv
	end
})

---SHARED, STATIC<br/>
---Queues the arguments for the baseclass constructor, which runs after the current constructor returns.<br/>
---<b><u>Can only be called inside constructors!<u/><b/>
function KClass.CallBaseConstructor(...)
	assert(currObj,"CallBaseConstructor must be called inside a constructor!")
	pendingBaseArgs[currObj] = {n = select("#",...),...}
end

---SHARED, STATIC<br/>
---Get the current public object being instantiated.<br/>
---<b><u>Can only be called inside constructors!<u/><b/>
function KClass.GetSelf()
	return currObj
end

---SHARED, STATIC<br/>
---Check if object is a KClass object instance.
---@param object any
---@param comparisonClass? any If supplied, checks if the object is or is derived from this class.
function KClass.Is(object,comparisonClass)
	if not istable(object) then return false end

	local mt = getmetatable(object)
	local objectClass = mt and mt.__index
	if not objectClass then return false end

	local classInternals = classInternalsLookup[objectClass]
	if not classInternals then return false end

	if not comparisonClass then return true end
	if not classInternals.ParentClasses[comparisonClass] then return false end
	return true
end

---SHARED, STATIC<br/>
---Get the stack traversal amount needed to reference the lua chunk where a KClass constructor is called.
function KClass.ConstructorStackSize() return 5 end

hook.Add("ShutDown",SYSTEM_NAME,function()
	luaShutdown = true
end)