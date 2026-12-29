local DEFAULT_STYLE_INDEX = 1
local BOX_FRONT = BOX_FRONT
local BOX_BACK = BOX_BACK
local BOX_RIGHT = BOX_RIGHT
local BOX_LEFT = BOX_LEFT
local BOX_TOP = BOX_TOP
local BOX_BOTTOM = BOX_BOTTOM
local FRONT = Vector(1,0,0)
local BACK = Vector(-1,0,0)
local RIGHT = Vector(0,1,0)
local LEFT = Vector(0,-1,0)
local TOP = Vector(0,0,1)
local BOTTOM = Vector(0,0,-1)
local X = 1
local Y = 2
local Z = 3

---@class VMatrix
local vm_meta = FindMetaTable("VMatrix")
local vm_GetTranslation = vm_meta.GetTranslation
local vm_Unpack = vm_meta.Unpack
---@class Vector
local vec_meta = FindMetaTable("Vector")
local vec_SetUnpacked = vec_meta.SetUnpacked
local r_ComputeLighting = render.ComputeLighting
local r_SetModelLighting = render.SetModelLighting
local r_PushCustomClipPlane = render.PushCustomClipPlane
local r_PopCustomClipPlane = render.PopCustomClipPlane
local c_PushModelMatrix = cam.PushModelMatrix
local c_PopModelMatrix = cam.PopModelMatrix

return function(internal)
    ---@class _KSceneInternal
    internal = internal

    local mm_Draw = internal.MultiIMesh.Draw
    local mm_IsValid = internal.MultiIMesh.IsValid

    ---@param modelMatrix VMatrix
    local function getWorldLightingFunc(modelMatrix)
        return function()
            local pos = vm_GetTranslation(modelMatrix)
            local fr = r_ComputeLighting(pos,FRONT)
            local bk = r_ComputeLighting(pos,BACK)
            local rt = r_ComputeLighting(pos,RIGHT)
            local lt = r_ComputeLighting(pos,LEFT)
            local tp = r_ComputeLighting(pos,TOP)
            local bm = r_ComputeLighting(pos,BOTTOM)

            return
                fr[X],fr[Y],fr[Z],
                bk[X],bk[Y],bk[Z],
                rt[X],rt[Y],rt[Z],
                lt[X],lt[Y],lt[Z],
                tp[X],tp[Y],tp[Z],
                bm[X],bm[Y],bm[Z]
        end
    end

    local function setLighting(frX,frY,frZ,bkX,bkY,bkZ,rtX,rtY,rtZ,ltX,ltY,ltZ,tpX,tpY,tpZ,bmX,bmY,bmZ)
        r_SetModelLighting(BOX_FRONT,frX,frY,frZ)
        r_SetModelLighting(BOX_BACK,bkX,bkY,bkZ)
        r_SetModelLighting(BOX_RIGHT,rtX,rtY,rtZ)
        r_SetModelLighting(BOX_LEFT,ltX,ltY,ltZ)
        r_SetModelLighting(BOX_TOP,tpX,tpY,tpZ)
        r_SetModelLighting(BOX_BOTTOM,bmX,bmY,bmZ)
    end

    local temp = Vector(0, 0, 0)
    local function setupClips(clips,modelMatrix)
        local m11,m12,m13,m14,
              m21,m22,m23,m24,
              m31,m32,m33,m34 = vm_Unpack(modelMatrix)

        local tx, ty, tz = m14, m24, m34

        for _,clip in pairs(clips) do
            local n = clip.Normal

            if clip.Local then
                local x,y,z = n.x, n.y, n.z

                local wx = m11 * x + m12 * y + m13 * z
                local wy = m21 * x + m22 * y + m23 * z
                local wz = m31 * x + m32 * y + m33 * z

                vec_SetUnpacked(temp,wx,wy,wz)
                r_PushCustomClipPlane(temp,clip.Distance + wx * tx + wy * ty + wz * tz)
            else
                r_PushCustomClipPlane(n,clip.Distance)
            end
        end
    end

    local function cleanupClips(clips)
        for _,_ in pairs(clips) do
            r_PopCustomClipPlane()
        end
    end

    local function setupHandle(priv)
        local uid = priv.UID
        local modelMatrix = priv.ModelMatrix
        local bones = priv.Bones
        local drawFunctions = priv.DrawFunctions

        for i,drawGroup in pairs(priv.DrawGroups) do
            local multiMesh = drawGroup.MultiMesh

            drawFunctions[i] = function()
                if not mm_IsValid(multiMesh) then
                    internal.RemoveFromRenderStack(uid)
                    return
                end

                if priv.NoDraw then return end
                c_PushModelMatrix(modelMatrix)
                setLighting(priv:Lighting())
                local clips = priv.Clips
                if clips then setupClips(clips,modelMatrix) end
                mm_Draw(multiMesh,bones)
                if clips then cleanupClips(clips) end
                c_PopModelMatrix()
            end
        end
    end

    local function publishHandleToDrawStack(priv,styleID)
        if not priv.Valid then return end

        local uid = priv.UID
        local drawFunctions = priv.DrawFunctions

        for i,drawGroup in pairs(priv.DrawGroups) do
            local renderGroup = drawGroup.RenderGroup
            local styleOptions = drawGroup.RenderStyles
            local renderStyle = styleID and styleOptions[styleID] or styleOptions[DEFAULT_STYLE_INDEX]
            internal.AddToRenderStack(uid,renderStyle,renderGroup,drawFunctions[i])
        end
    end

    ---@param priv _KSceneHandlePriv
    local function destroy(priv)
        if not priv.Valid then return end
        internal.RemoveFromRenderStack(priv.UID)
        priv.Valid = false
    end

    local getPriv
    ---CLIENT<br/>
    ---A handle to an active drawcall of a KScene.
    ---@class KSceneHandle
    KSceneHandle,getPriv = KClass(nil,{
        Destructor = destroy
    })

    local instantiate = getPriv(KSceneHandle).Instantiate

    local uidItr = 0
    ---@param drawGroups _KSceneDrawGroup[]
    ---@param styleID? number
    ---@return KSceneHandle
    function internal.NewHandle(drawGroups,styleID)
        local uid = uidItr + 1
        uidItr = uid

        local modelMatrix = Matrix()
        ---@class _KSceneHandlePriv
        local priv = {
            Valid = true,
            UID = uid,
            ModelMatrix = modelMatrix,
            Bones = {},
            DrawGroups = drawGroups,
            DrawFunctions = {},
            NoDraw = false,
            Lighting = getWorldLightingFunc(modelMatrix),
            Clips = nil,
        }

        setupHandle(priv)
        publishHandleToDrawStack(priv,styleID)

        return instantiate(priv)
    end

    ---CLIENT<br/>
    ---Gets the UID of the scene handle.
    ---@return integer
    function KSceneHandle:GetUID()
        return getPriv(self).UID
    end

    ---CLIENT<br/>
    ---Gets the model matrix of the scene handle.<br/>
    ---Changes to this model matrix are reflected in the rendering of the handle's scene.
    ---@return VMatrix
    function KSceneHandle:GetModelMatrix()
        return getPriv(self).ModelMatrix
    end

    ---CLIENT<br/>
    ---Gets the specified bone matrix of the scene handle.<br/>
    ---Changes to this bone matrix are reflected in the rendering of the handle's scene.
    ---@return VMatrix?
    function KSceneHandle:GetBoneMatrix(boneIndex)
        local bones = getPriv(self).Bones

        local matrix = bones[boneIndex]
        if matrix then return matrix end

        matrix = Matrix()
        bones[boneIndex] = matrix
        return matrix
    end

    ---CLIENT<br/>
    ---Sets the nodraw state of this handle's scene.<br/>
    function KSceneHandle:SetNoDraw(noDraw)
        getPriv(self).NoDraw = noDraw and true or false
    end

    ---CLIENT<br/>
    ---Gets the nodraw state of this handle's scene.<br/>
    ---@return boolean
    function KSceneHandle:GetNoDraw()
        return getPriv(self).NoDraw
    end

    ---CLIENT<br/>
    ---Sets or removes a clipping plane on the scene handle.<br/>
    ---Passing nil removes the clip with the given key.
    ---@param key string|number
    ---@param pos? Vector
    ---@param normal? Vector
    ---@param isLocal? boolean
    function KSceneHandle:SetClip(key,pos,normal,isLocal)
        local priv = getPriv(self)

        local clips = priv.Clips
        if not pos or not normal then
            if not clips then return end
            clips[key] = nil
            if not next(clips) then priv.Clips = nil end
            return
        end

        if clips == nil then
            clips = {}
            priv.Clips = clips
        end

        normal = Vector(normal)
        normal:Normalize()
        clips[key] = {
            Normal = normal,
            Distance = normal:Dot(pos),
            Local = isLocal == true,
        }
    end

    ---CLIENT<br/>
    ---Changes the style of this handle's scene.<br/>
    ---@param styleID integer
    function KSceneHandle:SetStyle(styleID)
        local priv = getPriv(self)
        internal.RemoveFromRenderStack(priv.UID)
        publishHandleToDrawStack(priv,styleID)
    end

    ---CLIENT<br/>
    ---Destroys this scene handle.<br/>
    function KSceneHandle:Destroy()
        destroy(getPriv(self))
    end
end