--==================================================
-- NIGHTFALL HUB: OPTIMIZACION v3.1 (menos lag) (script de prueba, interfaz Obsidian)
-- Tres modulos INDEPENDIENTES: Optimizacion general, Hitbox, Sixer
--==================================================

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")

local LocalPlayer = Players.LocalPlayer

-- si lo ejecutas dos veces, limpia la copia anterior
if getgenv and getgenv().NightfallOpt then
    pcall(getgenv().NightfallOpt.Destroy)
end

local OptSettings = {
    Effects = true,      -- particulas, trails, beams, fuego, humo
    Textures = true,     -- Decals y Textures en Transparency 1 (reversible)
    Materials = true,    -- SmoothPlastic (no toca Color)
    Shadows = true,      -- GlobalShadows y CastShadow
    LightingFx = true,   -- Bloom, Blur, SunRays, DepthOfField, Atmosphere
    Lights = false,      -- luces puntuales (oscurecen el mapa)
    Terrain = true,      -- decoracion y olas
    Quality = true,      -- calidad grafica al minimo

    HitboxColor = Color3.fromRGB(255, 40, 40),
    HitboxThickness = 0.06,

    -- tiempo maximo por frame para trabajos grandes (segundos). 0.0015 = 1.5 ms
    FrameBudget = 0.0015,
}

local Features = {
    General = false,  -- optimizacion general
    Hitbox = 0,       -- 0 = normal, 1 = version 1, 2 = version 2
    Sixer = false,    -- quitar efecto rojo de Sixer
}

local EffectClasses = {
    Trail = true, Beam = true, Fire = true, Smoke = true, Sparkles = true,
}

local PostClasses = {
    BloomEffect = true, BlurEffect = true,
    SunRaysEffect = true, DepthOfFieldEffect = true,
}

local LightClasses = {
    PointLight = true, SpotLight = true, SurfaceLight = true,
}

local KeepMaterials = {
    [Enum.Material.Neon] = true,
    [Enum.Material.Glass] = true,
    [Enum.Material.ForceField] = true,
    [Enum.Material.Water] = true,
}

--==================================================
-- MODULO BASE (cada funcion tiene su propio estado, asi no se pisan)
--==================================================

-- cambia una propiedad guardando el valor original (funcion fija: no crea
-- una funcion nueva por cada propiedad que se cambia)
local function trySet(M, inst, prop, value)
    if inst[prop] == value then
        return
    end

    local saved = M.Originals[inst]

    if not saved then
        saved = {}
        M.Originals[inst] = saved
    end

    if saved[prop] == nil then
        saved[prop] = inst[prop]
    end

    inst[prop] = value
end
--

local function newModule()
    local M = {
        Running = false,
        Token = 0,
        RestoreId = 0,
        Originals = setmetatable({}, {__mode = "k"}),
        Watchers = {},
        Connections = {},
    }

    -- cambia una propiedad guardando el valor original (solo si de verdad cambia)
    function M.set(inst, prop, value)
        pcall(trySet, M, inst, prop, value)
    end

    -- escucha el cambio de una propiedad (una sola vez por objeto y propiedad)
    function M.watch(inst, prop, callback)
        local list = M.Watchers[inst]

        if not list then
            list = {}
            M.Watchers[inst] = list

            inst.Destroying:Connect(function()
                local current = M.Watchers[inst]

                if current then
                    for _, connection in pairs(current) do
                        connection:Disconnect()
                    end

                    M.Watchers[inst] = nil
                end
            end)
        end

        if not list[prop] then
            list[prop] = inst:GetPropertyChangedSignal(prop):Connect(callback)
        end
    end

    function M.disconnect()
        for _, connection in ipairs(M.Connections) do
            connection:Disconnect()
        end

        M.Connections = {}

        for inst, list in pairs(M.Watchers) do
            for _, connection in pairs(list) do
                connection:Disconnect()
            end

            M.Watchers[inst] = nil
        end
    end

    -- restaura un solo objeto
    function M.restoreInst(inst)
        local saved = M.Originals[inst]

        if saved then
            for prop, value in pairs(saved) do
                pcall(function() inst[prop] = value end)
            end

            M.Originals[inst] = nil
        end
    end

    -- cancela una restauracion en curso (al volver a arrancar)
    function M.cancelRestore()
        M.RestoreId += 1
    end

    -- restaura todo en trozos (sin tirones) y luego llama onDone
    function M.restore(onDone)
        M.RestoreId += 1
        local id = M.RestoreId
        local list = {}

        for inst in pairs(M.Originals) do
            list[#list + 1] = inst
        end

        task.spawn(function()
            local deadline = os.clock() + OptSettings.FrameBudget

            for _, inst in ipairs(list) do
                if M.RestoreId ~= id then
                    return
                end

                M.restoreInst(inst)

                if os.clock() > deadline then
                    RunService.Heartbeat:Wait()
                    deadline = os.clock() + OptSettings.FrameBudget
                end
            end

            if M.RestoreId == id and onDone then
                onDone()
            end
        end)
    end

    return M
end
--

local G = newModule()  -- optimizacion general
local H = newModule()  -- hitbox
local S = newModule()  -- Sixer

G.Stats = {Effects = 0, Textures = 0, Parts = 0}
H.Count = 0
S.Count = 0

local NotifyFn = function() end

--==================================================
-- UTILIDADES COMUNES
--==================================================

-- personajes: no se les tocan texturas ni materiales
-- (el resultado por modelo se guarda para no repetir la busqueda en cada parte)
local CharCache = setmetatable({}, {__mode = "k"})
local NotCharCache = setmetatable({}, {__mode = "k"})  -- modelo -> hasta cuando vale el "no"

local function inCharacter(inst)
    local folder = Workspace:FindFirstChild("Players")

    if folder and inst:IsDescendantOf(folder) then
        return true
    end

    local model = inst:FindFirstAncestorOfClass("Model")

    if not model then
        return false
    end

    if CharCache[model] then
        return true
    end

    -- un modelo del mapa no se vuelve a revisar durante 5 s
    local expires = NotCharCache[model]

    if expires and os.clock() < expires then
        return false
    end

    if Players:GetPlayerFromCharacter(model)
        or model:FindFirstChildOfClass("Humanoid") then
        CharCache[model] = true

        return true
    end

    NotCharCache[model] = os.clock() + 5

    return false
end
--

local function ancestorNamed(inst, word)
    local parent = inst.Parent

    while parent and parent ~= Workspace and parent ~= game do
        if string.find(string.lower(parent.Name), word, 1, true) then
            return true
        end

        parent = parent.Parent
    end

    return false
end
--

local function isRed(color)
    return color.R - math.max(color.G, color.B) >= 0.2
end
--

local function bigGui(inst)
    local size = inst.Size

    if size.X.Scale >= 0.9 and size.Y.Scale >= 0.9 then
        return true
    end

    local camera = Workspace.CurrentCamera

    if camera then
        local viewport = camera.ViewportSize
        local absolute = inst.AbsoluteSize

        if absolute.X >= viewport.X * 0.85
            and absolute.Y >= viewport.Y * 0.85 then
            return true
        end
    end

    return false
end
--

local function lockEnabled(module, inst)
    module.watch(inst, "Enabled", function()
        if module.Running and inst.Enabled then
            inst.Enabled = false
        end
    end)
end
--

local function disableEffect(module, inst, class)
    if class == "ParticleEmitter" then
        module.set(inst, "Enabled", false)
        module.set(inst, "Rate", 0)
        -- Lifetime 0: tambien mata las particulas lanzadas con :Emit()
        module.set(inst, "Lifetime", NumberRange.new(0, 0))
    else
        module.set(inst, "Enabled", false)
    end

    lockEnabled(module, inst)
end
--

-- recorre una lista grande en trozos, sin congelar el juego
local function scanChunked(module, token, roots, callback)
    task.spawn(function()
        local stack = {}
        local top = 0

        for _, root in ipairs(roots) do
            local children = root:GetChildren()

            for i = #children, 1, -1 do
                top += 1
                stack[top] = children[i]
            end
        end

        local count = 0
        local deadline = os.clock() + OptSettings.FrameBudget

        while top > 0 do
            if not module.Running or module.Token ~= token then
                return
            end

            local inst = stack[top]
            stack[top] = nil
            top -= 1

            if inst.Parent then
                pcall(callback, inst)

                local children = inst:GetChildren()

                for i = #children, 1, -1 do
                    top += 1
                    stack[top] = children[i]
                end
            end

            count += 1

            if count % 32 == 0 and os.clock() > deadline then
                RunService.Heartbeat:Wait()
                deadline = os.clock() + OptSettings.FrameBudget
            end
        end
    end)
end
--

--==================================================
-- HITBOX (modulo independiente, se aplica AL INSTANTE)
--==================================================

H.Tracked = {}   -- parte -> modo aplicado
H.Boxes = {}
H.Decals = {}

local HitboxNames = {}  -- nombre -> true/false

local function nameIsHitbox(name)
    local cached = HitboxNames[name]

    if cached == nil then
        cached = string.find(string.lower(name), "hitbox", 1, true) ~= nil
        HitboxNames[name] = cached
    end

    return cached
end
--

local function isHitbox(inst)
    if inst.Name == "HumanoidRootPart" then
        return false
    end

    if nameIsHitbox(inst.Name) then
        return true
    end

    -- partes dentro de un modelo/carpeta llamado hitbox (hasta 3 niveles)
    local parent = inst.Parent

    for _ = 1, 3 do
        if not parent or parent == Workspace then
            break
        end

        if nameIsHitbox(parent.Name) then
            return true
        end

        parent = parent.Parent
    end

    return false
end
--

local function revertHitbox(part)
    local box = H.Boxes[part]

    if box then
        pcall(function() box:Destroy() end)
        H.Boxes[part] = nil
    end

    for _, decal in ipairs(H.Decals[part] or {}) do
        H.restoreInst(decal)
    end

    H.Decals[part] = nil
    H.restoreInst(part)
    H.Tracked[part] = nil
end
--

local function handleHitbox(part)
    local mode = Features.Hitbox

    if mode == 0 or H.Tracked[part] == mode then
        return
    end

    local isNew = H.Tracked[part] == nil

    if not isNew then
        revertHitbox(part)
    else
        part.Destroying:Connect(function()
            H.Tracked[part] = nil
            H.Boxes[part] = nil
            H.Decals[part] = nil
        end)
    end

    H.Tracked[part] = mode

    local decals = {}

    for _, d in ipairs(part:GetDescendants()) do
        if (d.ClassName == "Decal" or d.ClassName == "Texture")
            and d.Transparency < 1 then
            decals[#decals + 1] = d
            H.set(d, "Transparency", 1)
        end
    end

    H.Decals[part] = decals

    if mode == 1 then
        -- version 1: se ve de baja calidad
        H.set(part, "Material", Enum.Material.SmoothPlastic)
        H.set(part, "Reflectance", 0)
        H.set(part, "CastShadow", false)

        if part:IsA("MeshPart") then
            H.set(part, "RenderFidelity", Enum.RenderFidelity.Performance)
        end
    else
        -- version 2: el cuerpo se oculta solo en tu pantalla (Transparency del
        -- juego queda intacta) y se dibujan las lineas rojas
        H.set(part, "LocalTransparencyModifier", 1)

        local box = Instance.new("SelectionBox")
        box.Name = "NFHitboxLines"
        box.Adornee = part
        box.Color3 = OptSettings.HitboxColor
        box.LineThickness = OptSettings.HitboxThickness
        box.SurfaceTransparency = 1
        box.Transparency = 0
        box.Visible = part.Transparency < 1
        box.Parent = part

        H.Boxes[part] = box

        -- las lineas solo se ven mientras el juego muestra la hitbox
        H.watch(part, "Transparency", function()
            local current = H.Boxes[part]

            if current then
                current.Visible = part.Transparency < 1
            end
        end)
    end

    if isNew then
        H.Count += 1
    end
end
--

local function hitboxOnAdded(inst)
    if inst:IsA("BasePart") and isHitbox(inst) then
        handleHitbox(inst)
    end
end
--

local function startHitbox()
    H.Running = true
    H.Token += 1
    H.cancelRestore()

    -- conexion directa, sin cola: se ejecuta en el momento en que aparece la parte
    H.Connections[#H.Connections + 1] =
        Workspace.DescendantAdded:Connect(hitboxOnAdded)

    scanChunked(H, H.Token, {Workspace}, hitboxOnAdded)
end
--

local function stopHitbox()
    H.Running = false
    H.Token += 1
    H.disconnect()

    local list = {}

    for part in pairs(H.Tracked) do
        list[#list + 1] = part
    end

    for _, part in ipairs(list) do
        revertHitbox(part)
    end

    H.Count = 0
    H.restore()
end
--

local function setHitboxMode(mode)
    Features.Hitbox = mode

    if mode == 0 then
        stopHitbox()
    elseif not H.Running then
        startHitbox()
    else
        -- solo cambia de version las hitbox que ya conoce (sin tocar el mapa)
        local list = {}

        for part in pairs(H.Tracked) do
            list[#list + 1] = part
        end

        for _, part in ipairs(list) do
            handleHitbox(part)
        end
    end
end
--

--==================================================
-- SIXER (modulo independiente)
--==================================================

S.Hidden = setmetatable({}, {__mode = "k"})

local SixerClasses = {
    ParticleEmitter = true, Trail = true, Beam = true, Fire = true,
    Smoke = true, Sparkles = true, PointLight = true, SpotLight = true,
    SurfaceLight = true, ColorCorrectionEffect = true,
    Frame = true, ImageLabel = true,
}

local function checkRedGui(inst)
    local isFrame = inst.ClassName == "Frame"
    local color = isFrame and inst.BackgroundColor3 or inst.ImageColor3
    local tprop = isFrame and "BackgroundTransparency" or "ImageTransparency"

    if isRed(color) and bigGui(inst) then
        S.Hidden[inst] = tprop
        S.set(inst, tprop, 1)
        S.Count += 1
    end
end
--

local function sixerOnAdded(inst)
    local class = inst.ClassName

    if not SixerClasses[class] then
        return
    end

    if class == "ColorCorrectionEffect" then
        local white = Color3.new(1, 1, 1)

        if isRed(inst.TintColor) then
            S.set(inst, "TintColor", white)
        end

        -- el juego cambia el tinte (tween) al lanzar el rayo: se corrige al vuelo
        S.watch(inst, "TintColor", function()
            if S.Running and isRed(inst.TintColor) then
                inst.TintColor = white
            end
        end)
    elseif class == "Frame" or class == "ImageLabel" then
        local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")

        if playerGui and inst:IsDescendantOf(playerGui) and bigGui(inst) then
            local isFrame = class == "Frame"
            local colorProp = isFrame and "BackgroundColor3" or "ImageColor3"
            local tprop = isFrame and "BackgroundTransparency" or "ImageTransparency"

            checkRedGui(inst)

            S.watch(inst, colorProp, function()
                if S.Running then
                    checkRedGui(inst)
                end
            end)

            S.watch(inst, tprop, function()
                if S.Running and S.Hidden[inst] and inst[tprop] < 1 then
                    inst[tprop] = 1
                end
            end)
        end
    elseif ancestorNamed(inst, "sixer") then
        disableEffect(S, inst, class)
        S.Count += 1
    end
end
--

local function startSixer()
    S.Running = true
    S.Token += 1
    S.Count = 0
    S.cancelRestore()

    local roots = {Workspace, Lighting}
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")

    S.Connections[#S.Connections + 1] = Workspace.DescendantAdded:Connect(sixerOnAdded)
    S.Connections[#S.Connections + 1] = Lighting.DescendantAdded:Connect(sixerOnAdded)

    if playerGui then
        S.Connections[#S.Connections + 1] = playerGui.DescendantAdded:Connect(sixerOnAdded)
        roots[#roots + 1] = playerGui
    end

    scanChunked(S, S.Token, roots, sixerOnAdded)
end
--

local function stopSixer()
    S.Running = false
    S.Token += 1
    S.disconnect()
    table.clear(S.Hidden)
    S.Count = 0
    S.restore()
end
--

--==================================================
-- OPTIMIZACION GENERAL (modulo independiente)
--==================================================

G.Queue = {}
G.QueueHead = 1
G.QueueTail = 0
G.Saved = {}
G.Gen = 0                                  -- sube cada vez que se reconstruye
G.Done = setmetatable({}, {__mode = "k"})  -- objeto -> generacion ya optimizada

local function applyGeneral(inst)
    if not inst.Parent or G.Done[inst] == G.Gen then
        return
    end

    G.Done[inst] = G.Gen

    local class = inst.ClassName

    if class == "ParticleEmitter" or EffectClasses[class] then
        if OptSettings.Effects then
            disableEffect(G, inst, class)
            G.Stats.Effects += 1
        end
    elseif class == "Decal" or class == "Texture" then
        if OptSettings.Textures and inst.Transparency < 1
            and not inCharacter(inst) then
            G.set(inst, "Transparency", 1)
            G.Stats.Textures += 1
        end
    elseif PostClasses[class] then
        if OptSettings.LightingFx then
            G.set(inst, "Enabled", false)
        end
    elseif class == "Atmosphere" then
        if OptSettings.LightingFx then
            G.set(inst, "Density", 0)
            G.set(inst, "Haze", 0)
        end
    elseif LightClasses[class] then
        if OptSettings.Lights then
            G.set(inst, "Enabled", false)
        end
    elseif inst:IsA("BasePart") and class ~= "Terrain" then
        if (OptSettings.Materials or OptSettings.Shadows)
            and inst.Transparency < 1
            and not inCharacter(inst) then
            -- las hitbox las maneja su propio modulo
            if Features.Hitbox ~= 0 and isHitbox(inst) then
                return
            end

            if OptSettings.Materials then
                if inst.Material ~= Enum.Material.SmoothPlastic
                    and not KeepMaterials[inst.Material] then
                    G.set(inst, "Material", Enum.Material.SmoothPlastic)
                end

                if inst.Reflectance > 0 then
                    G.set(inst, "Reflectance", 0)
                end
            end

            if OptSettings.Shadows and inst.CastShadow then
                G.set(inst, "CastShadow", false)
            end

            G.Stats.Parts += 1
        end
    end
end
--

local function enqueue(inst)
    local class = inst.ClassName

    if not (class == "ParticleEmitter" or EffectClasses[class]
        or PostClasses[class] or LightClasses[class]
        or class == "Decal" or class == "Texture" or class == "Atmosphere") then
        -- cualquier otra cosa solo importa si es una parte, y las partes
        -- de los personajes no se tocan
        if not inst:IsA("BasePart") then
            return
        end

        local folder = Workspace:FindFirstChild("Players")

        if folder and inst:IsDescendantOf(folder) then
            return
        end
    end

    G.QueueTail += 1
    G.Queue[G.QueueTail] = inst
end
--

local function startWorker(token)
    task.spawn(function()
        while G.Running and G.Token == token do
            if G.QueueHead > G.QueueTail then
                G.Queue = {}
                G.QueueHead = 1
                G.QueueTail = 0
                task.wait(0.25)
            else
                local deadline = os.clock() + OptSettings.FrameBudget

                while G.QueueHead <= G.QueueTail and os.clock() < deadline do
                    local inst = G.Queue[G.QueueHead]
                    G.Queue[G.QueueHead] = nil
                    G.QueueHead += 1

                    if inst then
                        pcall(applyGeneral, inst)
                    end
                end

                RunService.Heartbeat:Wait()
            end
        end
    end)
end
--

local function saveSet(bucket, object, prop, value)
    pcall(function()
        bucket[prop] = object[prop]
        object[prop] = value
    end)
end
--

local function applyGlobals()
    local keepQuality = G.Saved and G.Saved.Quality

    G.Saved = {Lighting = {}, Terrain = {}, Quality = keepQuality}

    if OptSettings.Shadows then
        saveSet(G.Saved.Lighting, Lighting, "GlobalShadows", false)
    end

    if OptSettings.Terrain then
        local terrain = Workspace:FindFirstChildOfClass("Terrain")

        if terrain then
            saveSet(G.Saved.Terrain, terrain, "Decoration", false)
            saveSet(G.Saved.Terrain, terrain, "WaterWaveSize", 0)
            saveSet(G.Saved.Terrain, terrain, "WaterWaveSpeed", 0)
            saveSet(G.Saved.Terrain, terrain, "WaterReflectance", 0)
        end
    end

    if OptSettings.Quality then
        pcall(function()
            local rendering = settings().Rendering

            if G.Saved.Quality == nil then
                G.Saved.Quality = rendering.QualityLevel
            end

            -- cambiar la calidad reconstruye el render: solo si hace falta
            if rendering.QualityLevel ~= Enum.QualityLevel.Level01 then
                rendering.QualityLevel = Enum.QualityLevel.Level01
            end
        end)
    end
end
--

-- keepQuality: al reconstruir con la calidad minima activa no se vuelve a
-- la calidad original (eso causaba dos cambios de render seguidos)
local function restoreGlobals(keepQuality)
    for prop, value in pairs(G.Saved.Lighting or {}) do
        pcall(function() Lighting[prop] = value end)
    end

    local terrain = Workspace:FindFirstChildOfClass("Terrain")

    if terrain then
        for prop, value in pairs(G.Saved.Terrain or {}) do
            pcall(function() terrain[prop] = value end)
        end
    end

    if keepQuality then
        G.Saved = {Quality = G.Saved.Quality}

        return
    end

    if G.Saved.Quality then
        pcall(function()
            settings().Rendering.QualityLevel = G.Saved.Quality
        end)
    end

    G.Saved = {}
end
--

local function startGeneral()
    G.Running = true
    G.Token += 1
    G.Gen += 1
    G.Stats = {Effects = 0, Textures = 0, Parts = 0}
    G.Queue = {}
    G.QueueHead = 1
    G.QueueTail = 0

    applyGlobals()

    G.Connections[#G.Connections + 1] = Workspace.DescendantAdded:Connect(enqueue)
    G.Connections[#G.Connections + 1] = Lighting.DescendantAdded:Connect(enqueue)

    -- recorrido inicial por presupuesto (antes: una lista de todo el mapa)
    scanChunked(G, G.Token, {Lighting, Workspace}, applyGeneral)

    startWorker(G.Token)
end
--

-- reconstruye SOLO la optimizacion general (hitbox y Sixer no se enteran)
local function rebuildGeneral()
    G.Running = false
    G.Token += 1

    G.disconnect()
    restoreGlobals(Features.General and OptSettings.Quality)

    G.restore(function()
        if Features.General then
            startGeneral()
        end
    end)
end
--

local PendingId = 0

local function requestRebuildGeneral()
    PendingId += 1
    local id = PendingId

    task.delay(0.6, function()
        if id == PendingId then
            rebuildGeneral()
        end
    end)
end
--

--==================================================
-- OPTIMIZACION V2 (modulo independiente): todo en gris
-- piso = gris oscuro | paredes y objetos = gris azulado
--==================================================

local V2 = newModule()
V2.Tracked = setmetatable({}, {__mode = "k"})  -- parte -> "Floor" / "Wall"
V2.Held = {}          -- referencias fuertes (SurfaceAppearance fuera del mapa)
V2.Count = 0
V2.RecolorId = 0
V2.TerrainSaved = {}
V2.Queue = {}
V2.QueueHead = 1
V2.QueueTail = 0

local V2Colors = {
    Floor = Color3.fromRGB(52, 55, 61),
    Wall = Color3.fromRGB(98, 112, 130),
}

-- piso = parte plana (su lado mas delgado apunta arriba/abajo) y de tamano real
local function v2Kind(part)
    local size = part.Size
    local cf = part.CFrame
    local axis

    if size.X <= size.Y and size.X <= size.Z then
        axis = cf.RightVector
    elseif size.Y <= size.Z then
        axis = cf.UpVector
    else
        axis = cf.LookVector
    end

    local biggest = math.max(size.X, size.Y, size.Z)

    if math.abs(axis.Y) > 0.7 and biggest >= 6 then
        return "Floor"
    end

    return "Wall"
end
--

local function applyV2(inst)
    if not inst.Parent then
        return
    end

    local class = inst.ClassName

    if class == "Decal" or class == "Texture" then
        if inst.Transparency < 1 and not inCharacter(inst) then
            V2.set(inst, "Transparency", 1)
        end
    elseif class == "SurfaceAppearance" then
        -- si no se quita, el color de la parte no se vería
        if not inCharacter(inst) then
            V2.Held[inst] = true
            V2.set(inst, "Parent", nil)
        end
    elseif inst:IsA("BasePart") and class ~= "Terrain" then
        -- invisibles, hitbox (se quedan rojas) y personajes no se tocan
        if V2.Tracked[inst] or inst.Transparency >= 1
            or isHitbox(inst) or inCharacter(inst) then
            return
        end

        local kind = v2Kind(inst)

        V2.Tracked[inst] = kind
        V2.set(inst, "Color", V2Colors[kind])

        if not KeepMaterials[inst.Material] then
            V2.set(inst, "Material", Enum.Material.SmoothPlastic)
        end

        if inst.Reflectance > 0 then
            V2.set(inst, "Reflectance", 0)
        end

        if class == "MeshPart" and inst.TextureID ~= "" then
            V2.set(inst, "TextureID", "")
        end

        V2.Count += 1
    end
end
--

local function colorTerrain(color)
    local terrain = Workspace:FindFirstChildOfClass("Terrain")

    if not terrain then
        return
    end

    for _, material in ipairs(Enum.Material:GetEnumItems()) do
        pcall(function()
            if V2.TerrainSaved[material] == nil then
                V2.TerrainSaved[material] = terrain:GetMaterialColor(material)
            end

            terrain:SetMaterialColor(material, color)
        end)
    end
end
--

local function restoreTerrain()
    local terrain = Workspace:FindFirstChildOfClass("Terrain")

    if terrain then
        for material, color in pairs(V2.TerrainSaved) do
            pcall(function() terrain:SetMaterialColor(material, color) end)
        end
    end

    V2.TerrainSaved = {}
end
--

-- cola con presupuesto por frame; el recorrido inicial tambien va por
-- presupuesto (antes se armaba una lista de todo el mapa de golpe)
local V2Interesting = {Decal = true, Texture = true, SurfaceAppearance = true}

local function runQueue(module, handler, roots)
    module.Queue = {}
    module.QueueHead = 1
    module.QueueTail = 0

    local function enqueue(inst)
        if not (V2Interesting[inst.ClassName] or inst:IsA("BasePart")) then
            return
        end

        module.QueueTail += 1
        module.Queue[module.QueueTail] = inst
    end

    for _, root in ipairs(roots) do
        module.Connections[#module.Connections + 1] =
            root.DescendantAdded:Connect(enqueue)
    end

    scanChunked(module, module.Token, roots, handler)

    local token = module.Token

    task.spawn(function()
        while module.Running and module.Token == token do
            if module.QueueHead > module.QueueTail then
                module.Queue = {}
                module.QueueHead = 1
                module.QueueTail = 0
                task.wait(0.25)
            else
                local deadline = os.clock() + OptSettings.FrameBudget

                while module.QueueHead <= module.QueueTail
                    and os.clock() < deadline do
                    local inst = module.Queue[module.QueueHead]
                    module.Queue[module.QueueHead] = nil
                    module.QueueHead += 1

                    if inst then
                        pcall(handler, inst)
                    end
                end

                RunService.Heartbeat:Wait()
            end
        end
    end)
end
--

local function startV2()
    V2.Running = true
    V2.Token += 1
    V2.Count = 0
    V2.cancelRestore()

    colorTerrain(V2Colors.Floor)
    runQueue(V2, applyV2, {Workspace})
end
--

local function stopV2()
    V2.Running = false
    V2.Token += 1
    V2.RecolorId += 1
    V2.disconnect()
    restoreTerrain()
    table.clear(V2.Tracked)
    V2.Count = 0

    V2.restore(function()
        V2.Held = {}
    end)
end
--

-- cambia el color en vivo (selector de color), en trozos
local function doRecolorV2()
    if not V2.Running then
        return
    end

    colorTerrain(V2Colors.Floor)

    V2.RecolorId += 1
    local id = V2.RecolorId
    local list = {}

    for part in pairs(V2.Tracked) do
        list[#list + 1] = part
    end

    task.spawn(function()
        local deadline = os.clock() + OptSettings.FrameBudget

        for _, part in ipairs(list) do
            if V2.RecolorId ~= id or not V2.Running then
                return
            end

            local kind = V2.Tracked[part]

            if kind and part.Parent then
                pcall(function() part.Color = V2Colors[kind] end)
            end

            if os.clock() > deadline then
                RunService.Heartbeat:Wait()
                deadline = os.clock() + OptSettings.FrameBudget
            end
        end
    end)
end
--

local RecolorTicket = 0

-- el selector de color avisa muchas veces por segundo mientras lo arrastras:
-- se espera a que lo sueltes antes de recolorear todo el mapa
local function recolorV2()
    RecolorTicket += 1
    local ticket = RecolorTicket

    task.delay(0.35, function()
        if ticket == RecolorTicket and V2.Running then
            doRecolorV2()
        end
    end)
end
--

--==================================================
-- DEBUG (para descubrir los nombres reales del efecto de Sixer)
--==================================================

local DebugConns = {}
local DebugCount = 0

local DebugInterest = {
    ParticleEmitter = true, Trail = true, Beam = true, Fire = true,
    Smoke = true, Sparkles = true, PointLight = true, SpotLight = true,
    SurfaceLight = true, BloomEffect = true, BlurEffect = true,
    SunRaysEffect = true, DepthOfFieldEffect = true,
    ColorCorrectionEffect = true, Atmosphere = true, Highlight = true,
    SelectionBox = true,
}

local function debugLog(text)
    if DebugCount >= 150 then
        return
    end

    DebugCount += 1
    print("[NF-DEBUG] " .. text)
end
--

local function debugInspect(inst)
    pcall(function()
        local class = inst.ClassName

        if inst.Name == "NFHitboxLines" then
            return
        end

        if DebugInterest[class] then
            debugLog(class .. " | " .. inst:GetFullName())

            if class == "ColorCorrectionEffect" then
                local last = 0

                inst:GetPropertyChangedSignal("TintColor"):Connect(function()
                    if os.clock() - last > 0.5 then
                        last = os.clock()
                        debugLog("TintColor cambio: " .. inst:GetFullName()
                            .. " = " .. tostring(inst.TintColor))
                    end
                end)
            end
        elseif (class == "Frame" or class == "ImageLabel")
            and inst:IsA("GuiObject") and bigGui(inst) then
            debugLog("GUI grande " .. class .. " | " .. inst:GetFullName())
        end
    end)
end
--

local function setDebug(value)
    for _, connection in ipairs(DebugConns) do
        connection:Disconnect()
    end

    DebugConns = {}

    if not value then
        return
    end

    DebugCount = 0

    local roots = {Workspace, Lighting}
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")

    if playerGui then
        roots[#roots + 1] = playerGui
    end

    for _, root in ipairs(roots) do
        DebugConns[#DebugConns + 1] = root.DescendantAdded:Connect(debugInspect)

        -- los efectos que ya existen (ej: un ColorCorrection que el juego reutiliza)
        for _, inst in ipairs(root:GetDescendants()) do
            if inst.ClassName == "ColorCorrectionEffect" then
                debugInspect(inst)
            end
        end
    end

    print("[NF-DEBUG] Activo. Lanza el rayo de Sixer y copia lo que salga aqui (F9).")
end
--

--==================================================
-- INTERFAZ OBSIDIAN
-- (en el hub: borra esta carga de Library/Window y pega solo los
-- groupboxes dentro de tu Window; usa tu NotifyFn)
--==================================================

local repo = "https://raw.githubusercontent.com/deividcomsono/Obsidian/refs/heads/main/"

local loaded, Library = pcall(function()
    return loadstring(game:HttpGet(repo .. "Library.lua"))()
end)

if not loaded or not Library then
    warn("NIGHTFALL HUB: No se pudo cargar Obsidian.")
    return
end

NotifyFn = function(text)
    Library:Notify({
        Title = "NIGHTFALL HUB",
        Description = tostring(text),
        Time = 3,
    })
end

local Window = Library:CreateWindow({
    Title = "NIGHTFALL HUB",
    Footer = "Optimizacion (prueba) | Forsaken",
    ToggleKeybind = Enum.KeyCode.RightControl,
    Center = true,
    AutoShow = true,
    NotifySide = "Right",
})

local Tab = Window:AddTab("Optimizacion", "gauge")
-- groupbox plegable: se deja cerrado al iniciar (mismo metodo que usas en Survivors)
local function createFoldBox(name, icon)
    local box = Tab:AddLeftGroupbox(name, icon)

    return box, function()
        for _, method in ipairs({"SetCollapsed", "Collapse", "Fold", "Close"}) do
            if type(box[method]) == "function" then
                local ok = pcall(function()
                    if method == "SetCollapsed" then
                        box[method](box, true)
                    else
                        box[method](box)
                    end
                end)

                if ok then
                    return
                end
            end
        end
    end
end
--

local MainBox, finishMain = createFoldBox("Optimizacion", "zap")
local V2Box, finishV2 = createFoldBox("Optimizacion v2", "palette")
local HitboxBox = Tab:AddRightGroupbox("Hitbox", "box")
local KillerBox = Tab:AddRightGroupbox("Killers", "skull")
local InfoBox = Tab:AddRightGroupbox("Estado", "activity")

MainBox:AddToggle("OptMaster", {
    Text = "Activar optimizacion",
    Tooltip = "Aplica las opciones de abajo. Al apagarlo restaura todo.",
    Default = false,

    Callback = function(Value)
        Features.General = Value
        requestRebuildGeneral()
        NotifyFn(Value and "Optimizacion activada" or "Optimizacion desactivada")
    end,
})

local function category(idx, text, tooltip, key, default)
    MainBox:AddToggle(idx, {
        Text = text,
        Tooltip = tooltip,
        Default = default,

        Callback = function(Value)
            OptSettings[key] = Value

            if Features.General then
                requestRebuildGeneral()
            end
        end,
    })
end

category("OptEffects", "Quitar efectos (particulas, humo, fuego)",
    "Efectos de killers como 1x1x1x1, Dusekkar y John Doe.", "Effects", true)
category("OptTextures", "Ocultar texturas y decals",
    "Los pone transparentes (no los destruye). Los colores no cambian.", "Textures", true)
category("OptMaterials", "Materiales simples",
    "SmoothPlastic: conserva el color original de cada parte.", "Materials", true)
category("OptShadows", "Quitar sombras", "Muy buena mejora de FPS.", "Shadows", true)
category("OptLightingFx", "Quitar Bloom / Blur / SunRays", nil, "LightingFx", true)
category("OptLights", "Apagar luces del mapa",
    "Ahorra FPS pero oscurece el mapa.", "Lights", false)
category("OptTerrain", "Terreno y agua simples", nil, "Terrain", true)
category("OptQuality", "Calidad grafica minima", nil, "Quality", true)

finishMain()

-- optimizacion v2: todo en gris (independiente de la general)
V2Box:AddToggle("OptV2", {
    Text = "Activar optimizacion v2",
    Tooltip = "Piso gris oscuro, paredes y objetos gris azulado. Quita texturas y materiales. Funciona sola.",
    Default = false,

    Callback = function(Value)
        if Value then
            startV2()
        else
            stopV2()
        end

        NotifyFn(Value and "Optimizacion v2 activada" or "Optimizacion v2 desactivada")
    end,
})

pcall(function()
    V2Box:AddLabel("Color del piso"):AddColorPicker("OptV2Floor", {
        Default = V2Colors.Floor,
        Title = "Color del piso",

        Callback = function(Value)
            V2Colors.Floor = Value
            recolorV2()
        end,
    })
end)

pcall(function()
    V2Box:AddLabel("Color de paredes y objetos"):AddColorPicker("OptV2Wall", {
        Default = V2Colors.Wall,
        Title = "Color de paredes y objetos",

        Callback = function(Value)
            V2Colors.Wall = Value
            recolorV2()
        end,
    })
end)

V2Box:AddLabel("No cambia jugadores ni hitbox.", true)

finishV2()

-- hitbox: v1 y v2 son excluyentes entre si, pero NO dependen de la optimizacion general
local suppress = false

HitboxBox:AddToggle("OptHitboxV1", {
    Text = "Optimizar hitbox v1",
    Tooltip = "La hitbox se ve de baja calidad: plana, sin brillo ni sombra. Funciona sola.",
    Default = false,

    Callback = function(Value)
        if suppress then
            return
        end

        if Value then
            suppress = true
            pcall(function() Library.Toggles.OptHitboxV2:SetValue(false) end)
            suppress = false
            setHitboxMode(1)
        elseif Features.Hitbox == 1 then
            setHitboxMode(0)
        end
    end,
})

local V2Toggle = HitboxBox:AddToggle("OptHitboxV2", {
    Text = "Optimizar hitbox v2",
    Tooltip = "La hitbox queda transparente y solo se ven las lineas. Funciona sola.",
    Default = false,

    Callback = function(Value)
        if suppress then
            return
        end

        if Value then
            suppress = true
            pcall(function() Library.Toggles.OptHitboxV1:SetValue(false) end)
            suppress = false
            setHitboxMode(2)
        elseif Features.Hitbox == 2 then
            setHitboxMode(0)
        end
    end,
})

pcall(function()
    V2Toggle:AddColorPicker("OptHitboxColor", {
        Default = OptSettings.HitboxColor,
        Title = "Color de las lineas",

        Callback = function(Value)
            OptSettings.HitboxColor = Value

            for _, box in pairs(H.Boxes) do
                box.Color3 = Value
            end
        end,
    })
end)

HitboxBox:AddSlider("OptHitboxThickness", {
    Text = "Grosor de las lineas (v2)",
    Default = OptSettings.HitboxThickness,
    Min = 0.02,
    Max = 0.3,
    Rounding = 2,

    Callback = function(Value)
        OptSettings.HitboxThickness = Value

        for _, box in pairs(H.Boxes) do
            box.LineThickness = Value
        end
    end,
})

KillerBox:AddToggle("OptSixer", {
    Text = "Quitar efecto rojo de Sixer",
    Tooltip = "Quita el tinte rojo de pantalla y los efectos del rayo de Sixer. Funciona solo.",
    Default = false,

    Callback = function(Value)
        Features.Sixer = Value

        if Value then
            startSixer()
        else
            stopSixer()
        end
    end,
})

KillerBox:AddToggle("OptDebug", {
    Text = "Debug: registrar efectos",
    Tooltip = "Imprime en la consola (F9) los efectos que aparecen. Activalo, lanza el rayo de Sixer y mandame lo que salga.",
    Default = false,

    Callback = function(Value)
        setDebug(Value)
    end,
})

local StatusLabel = InfoBox:AddLabel("FPS: --", true)

InfoBox:AddSlider("OptBudget", {
    Text = "Presupuesto por frame (ms)",
    Tooltip = "Menos = menos lag pero tarda mas en optimizar un mapa nuevo.",
    Default = OptSettings.FrameBudget * 1000,
    Min = 0.5,
    Max = 4,
    Rounding = 1,

    Callback = function(Value)
        OptSettings.FrameBudget = Value / 1000
    end,
})

local frames = 0
local elapsed = 0

local FpsConnection = RunService.Heartbeat:Connect(function(dt)
    frames += 1
    elapsed += dt

    if elapsed >= 0.5 then
        local fps = math.floor(frames / elapsed + 0.5)

        frames = 0
        elapsed = 0

        pcall(function()
            StatusLabel:SetText(string.format(
                "FPS: %d\nEfectos: %d | Texturas: %d | Partes: %d\nHitbox: %d | Sixer: %d | V2: %d\nCola: %d",
                fps,
                G.Stats.Effects,
                G.Stats.Textures,
                G.Stats.Parts,
                H.Count,
                S.Count,
                V2.Count,
                math.max(G.QueueTail - G.QueueHead + 1, 0)
                    + math.max(V2.QueueTail - V2.QueueHead + 1, 0)
            ))
        end)
    end
end)

local function destroy()
    Features.General = false
    Features.Hitbox = 0
    Features.Sixer = false

    setDebug(false)
    stopHitbox()
    stopSixer()
    stopV2()
    rebuildGeneral()
    FpsConnection:Disconnect()
    pcall(function() Library:Unload() end)
end

if getgenv then
    getgenv().NightfallOpt = {
        Features = Features,
        Settings = OptSettings,
        Destroy = destroy,
    }
end
