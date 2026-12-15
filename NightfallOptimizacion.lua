--==================================================
-- NIGHTFALL HUB: OPTIMIZACION v2 (script de prueba, interfaz Obsidian)
-- Anti-lag + Hitbox v1/v2 + efecto rojo de Sixer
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

    -- tiempo maximo por frame (segundos). 0.004 = 4 ms
    FrameBudget = 0.004,
}

-- que esta activo (cada cosa funciona por separado)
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

local Running = false
local Token = 0
local RebuildId = 0
local Originals = setmetatable({}, {__mode = "k"})
local Watchers = {}
local Connections = {}
local HitboxBoxes = {}
local HiddenGui = setmetatable({}, {__mode = "k"})
local SavedGlobal = {}
local Stats = {Effects = 0, Textures = 0, Parts = 0, Hitbox = 0}

local Queue = {}
local QueueHead = 1
local QueueTail = 0

local NotifyFn = function() end

--==================================================
-- UTILIDADES
--==================================================

local function setProp(inst, prop, value)
    pcall(function()
        local saved = Originals[inst]

        if not saved then
            saved = {}
            Originals[inst] = saved
        end

        if saved[prop] == nil then
            saved[prop] = inst[prop]
        end

        inst[prop] = value
    end)
end
--

-- personajes: no se les tocan texturas ni materiales
local function inCharacter(inst)
    local folder = Workspace:FindFirstChild("Players")

    if folder and inst:IsDescendantOf(folder) then
        return true
    end

    local model = inst:FindFirstAncestorOfClass("Model")

    if model and (Players:GetPlayerFromCharacter(model)
        or model:FindFirstChildOfClass("Humanoid")) then
        return true
    end

    return false
end
--

-- conecta un cambio de propiedad (una sola vez por objeto y propiedad)
local function watch(inst, prop, callback)
    local list = Watchers[inst]

    if not list then
        list = {}
        Watchers[inst] = list

        inst.Destroying:Connect(function()
            local current = Watchers[inst]

            if current then
                for _, connection in pairs(current) do
                    connection:Disconnect()
                end

                Watchers[inst] = nil
            end
        end)
    end

    if not list[prop] then
        list[prop] = inst:GetPropertyChangedSignal(prop):Connect(callback)
    end
end
--

local function lockEnabled(inst)
    watch(inst, "Enabled", function()
        if Running and inst.Enabled then
            inst.Enabled = false
        end
    end)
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

--==================================================
-- EFECTOS
--==================================================

local function disableEffect(inst, class)
    if class == "ParticleEmitter" then
        setProp(inst, "Enabled", false)
        setProp(inst, "Rate", 0)
        -- Lifetime 0: tambien mata las particulas lanzadas con :Emit()
        setProp(inst, "Lifetime", NumberRange.new(0, 0))
    else
        setProp(inst, "Enabled", false)
    end

    lockEnabled(inst)
    Stats.Effects += 1
end
--

--==================================================
-- HITBOX (version 1 y version 2)
--==================================================

local function isHitbox(inst)
    return inst.Name ~= "HumanoidRootPart"
        and string.find(string.lower(inst.Name), "hitbox", 1, true) ~= nil
end
--

local function hideDecals(inst)
    for _, d in ipairs(inst:GetDescendants()) do
        if d.ClassName == "Decal" or d.ClassName == "Texture" then
            setProp(d, "Transparency", 1)
        end
    end
end
--

local function handleHitbox(inst)
    -- las hitbox invisibles no se tocan (solo las que el juego muestra)
    if inst.Transparency >= 1 and not HitboxBoxes[inst] then
        return
    end

    if Features.Hitbox == 1 then
        -- version 1: se ve de baja calidad (plana, sin brillo, sin sombra, malla simple)
        if inst.Material ~= Enum.Material.SmoothPlastic then
            setProp(inst, "Material", Enum.Material.SmoothPlastic)
        end

        if inst.Reflectance > 0 then
            setProp(inst, "Reflectance", 0)
        end

        if inst.CastShadow then
            setProp(inst, "CastShadow", false)
        end

        if inst:IsA("MeshPart") then
            setProp(inst, "RenderFidelity", Enum.RenderFidelity.Performance)
        end

        hideDecals(inst)
    else
        -- version 2: cuerpo transparente, solo se ven las lineas rojas
        setProp(inst, "Transparency", 1)
        hideDecals(inst)

        if not HitboxBoxes[inst] then
            local box = Instance.new("SelectionBox")
            box.Name = "NFHitboxLines"
            box.Adornee = inst
            box.Color3 = OptSettings.HitboxColor
            box.LineThickness = OptSettings.HitboxThickness
            box.SurfaceTransparency = 1
            box.Transparency = 0
            box.Parent = inst

            HitboxBoxes[inst] = box
        end

        -- si el juego intenta mostrarla otra vez, se vuelve a ocultar
        watch(inst, "Transparency", function()
            if Running and Features.Hitbox == 2 and inst.Transparency < 1 then
                inst.Transparency = 1
            end
        end)
    end

    Stats.Hitbox += 1
end
--

local function clearHitboxBoxes()
    for inst, box in pairs(HitboxBoxes) do
        pcall(function() box:Destroy() end)
        HitboxBoxes[inst] = nil
    end
end
--

--==================================================
-- SIXER (efecto rojo en pantalla)
--==================================================

local function checkRedGui(inst)
    local isFrame = inst.ClassName == "Frame"
    local color = isFrame and inst.BackgroundColor3 or inst.ImageColor3
    local tprop = isFrame and "BackgroundTransparency" or "ImageTransparency"

    if isRed(color) and bigGui(inst) then
        HiddenGui[inst] = tprop
        setProp(inst, tprop, 1)
    end
end
--

local function sixerInstance(inst, class)
    if class == "ColorCorrectionEffect" then
        local white = Color3.new(1, 1, 1)

        if isRed(inst.TintColor) then
            setProp(inst, "TintColor", white)
        end

        -- el juego cambia el tinte (tween) al lanzar el rayo: se corrige al vuelo
        watch(inst, "TintColor", function()
            if Running and Features.Sixer and isRed(inst.TintColor) then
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

            watch(inst, colorProp, function()
                if Running and Features.Sixer then
                    checkRedGui(inst)
                end
            end)

            watch(inst, tprop, function()
                if Running and Features.Sixer
                    and HiddenGui[inst] and inst[tprop] < 1 then
                    inst[tprop] = 1
                end
            end)
        end
    end
end
--

--==================================================
-- APLICAR A UN OBJETO
--==================================================

local function applyInstance(inst)
    if not inst.Parent then
        return
    end

    local class = inst.ClassName
    local general = Features.General

    if Features.Hitbox ~= 0 and inst:IsA("BasePart") and isHitbox(inst) then
        handleHitbox(inst)
        return
    end

    if Features.Sixer then
        sixerInstance(inst, class)
    end

    if class == "ParticleEmitter" or EffectClasses[class] then
        if general and OptSettings.Effects then
            disableEffect(inst, class)
        elseif Features.Sixer and ancestorNamed(inst, "sixer") then
            disableEffect(inst, class)
        end
    elseif class == "Decal" or class == "Texture" then
        if general and OptSettings.Textures and inst.Transparency < 1
            and not inCharacter(inst) then
            setProp(inst, "Transparency", 1)
            Stats.Textures += 1
        end
    elseif PostClasses[class] then
        if general and OptSettings.LightingFx then
            setProp(inst, "Enabled", false)
        end
    elseif class == "Atmosphere" then
        if general and OptSettings.LightingFx then
            setProp(inst, "Density", 0)
            setProp(inst, "Haze", 0)
        end
    elseif LightClasses[class] then
        if general and OptSettings.Lights then
            setProp(inst, "Enabled", false)
        elseif Features.Sixer and ancestorNamed(inst, "sixer") then
            disableEffect(inst, class)
        end
    elseif general and inst:IsA("BasePart") and class ~= "Terrain" then
        if (OptSettings.Materials or OptSettings.Shadows)
            and inst.Transparency < 1
            and not inCharacter(inst) then
            if OptSettings.Materials then
                if inst.Material ~= Enum.Material.SmoothPlastic
                    and not KeepMaterials[inst.Material] then
                    setProp(inst, "Material", Enum.Material.SmoothPlastic)
                end

                if inst.Reflectance > 0 then
                    setProp(inst, "Reflectance", 0)
                end
            end

            if OptSettings.Shadows and inst.CastShadow then
                setProp(inst, "CastShadow", false)
            end

            Stats.Parts += 1
        end
    end
end
--

--==================================================
-- COLA DE TRABAJO (reparte la carga en varios frames)
--==================================================

local function enqueue(inst)
    QueueTail += 1
    Queue[QueueTail] = inst
end
--

local function startWorker(token)
    task.spawn(function()
        while Running and Token == token do
            if QueueHead > QueueTail then
                Queue = {}
                QueueHead = 1
                QueueTail = 0
                task.wait(0.25)
            else
                local deadline = os.clock() + OptSettings.FrameBudget

                while QueueHead <= QueueTail and os.clock() < deadline do
                    local inst = Queue[QueueHead]
                    Queue[QueueHead] = nil
                    QueueHead += 1

                    if inst then
                        pcall(applyInstance, inst)
                    end
                end

                RunService.Heartbeat:Wait()
            end
        end
    end)
end
--

--==================================================
-- AJUSTES GLOBALES
--==================================================

local function saveSet(bucket, object, prop, value)
    pcall(function()
        bucket[prop] = object[prop]
        object[prop] = value
    end)
end
--

local function applyGlobals()
    SavedGlobal = {Lighting = {}, Terrain = {}}

    if OptSettings.Shadows then
        saveSet(SavedGlobal.Lighting, Lighting, "GlobalShadows", false)
    end

    if OptSettings.Terrain then
        local terrain = Workspace:FindFirstChildOfClass("Terrain")

        if terrain then
            saveSet(SavedGlobal.Terrain, terrain, "Decoration", false)
            saveSet(SavedGlobal.Terrain, terrain, "WaterWaveSize", 0)
            saveSet(SavedGlobal.Terrain, terrain, "WaterWaveSpeed", 0)
            saveSet(SavedGlobal.Terrain, terrain, "WaterReflectance", 0)
        end
    end

    if OptSettings.Quality then
        pcall(function()
            SavedGlobal.Quality = settings().Rendering.QualityLevel
            settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
        end)
    end
end
--

local function restoreGlobals()
    for prop, value in pairs(SavedGlobal.Lighting or {}) do
        pcall(function() Lighting[prop] = value end)
    end

    local terrain = Workspace:FindFirstChildOfClass("Terrain")

    if terrain then
        for prop, value in pairs(SavedGlobal.Terrain or {}) do
            pcall(function() terrain[prop] = value end)
        end
    end

    if SavedGlobal.Quality then
        pcall(function()
            settings().Rendering.QualityLevel = SavedGlobal.Quality
        end)
    end

    SavedGlobal = {}
end
--

--==================================================
-- ARRANQUE / PARADA / RECONSTRUIR
--==================================================

local function anyActive()
    return Features.General or Features.Hitbox ~= 0 or Features.Sixer
end
--

local function disconnectAll()
    for _, connection in ipairs(Connections) do
        connection:Disconnect()
    end

    Connections = {}

    for inst, list in pairs(Watchers) do
        for _, connection in pairs(list) do
            connection:Disconnect()
        end

        Watchers[inst] = nil
    end
end
--

local function startAll()
    Running = true
    Token += 1

    Stats = {Effects = 0, Textures = 0, Parts = 0, Hitbox = 0}
    Queue = {}
    QueueHead = 1
    QueueTail = 0

    if Features.General then
        applyGlobals()
    end

    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")

    Connections[#Connections + 1] = Workspace.DescendantAdded:Connect(enqueue)
    Connections[#Connections + 1] = Lighting.DescendantAdded:Connect(enqueue)

    for _, inst in ipairs(Lighting:GetDescendants()) do
        enqueue(inst)
    end

    for _, inst in ipairs(Workspace:GetDescendants()) do
        enqueue(inst)
    end

    if Features.Sixer and playerGui then
        Connections[#Connections + 1] = playerGui.DescendantAdded:Connect(enqueue)

        for _, inst in ipairs(playerGui:GetDescendants()) do
            enqueue(inst)
        end
    end

    startWorker(Token)
end
--

-- para todo, restaura lo original (en trozos, sin tirones) y arranca
-- de nuevo solo lo que sigue activo
local function rebuild()
    RebuildId += 1
    local id = RebuildId

    Running = false
    Token += 1

    disconnectAll()
    restoreGlobals()
    clearHitboxBoxes()
    table.clear(HiddenGui)

    local list = {}

    for inst in pairs(Originals) do
        list[#list + 1] = inst
    end

    task.spawn(function()
        local deadline = os.clock() + OptSettings.FrameBudget

        for _, inst in ipairs(list) do
            if RebuildId ~= id then
                return
            end

            local saved = Originals[inst]

            if saved then
                for prop, value in pairs(saved) do
                    pcall(function() inst[prop] = value end)
                end

                Originals[inst] = nil
            end

            if os.clock() > deadline then
                RunService.Heartbeat:Wait()
                deadline = os.clock() + OptSettings.FrameBudget
            end
        end

        if RebuildId == id and anyActive() then
            startAll()
        end
    end)
end
--

-- espera un momento por si se tocan varios botones seguidos
local PendingId = 0

local function requestRebuild()
    PendingId += 1
    local id = PendingId

    task.delay(0.2, function()
        if id == PendingId then
            rebuild()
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

    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    local roots = {Workspace, Lighting, playerGui}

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
local MainBox = Tab:AddLeftGroupbox("Optimizacion", "zap")
local HitboxBox = Tab:AddRightGroupbox("Hitbox", "box")
local KillerBox = Tab:AddRightGroupbox("Killers", "skull")
local InfoBox = Tab:AddRightGroupbox("Estado", "activity")

MainBox:AddToggle("OptMaster", {
    Text = "Activar optimizacion",
    Tooltip = "Aplica las opciones de abajo. Al apagarlo restaura todo.",
    Default = false,

    Callback = function(Value)
        Features.General = Value
        requestRebuild()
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
                requestRebuild()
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

-- hitbox: v1 y v2 son excluyentes
local suppress = false

local function setHitboxMode(mode)
    Features.Hitbox = mode
    requestRebuild()
end

HitboxBox:AddToggle("OptHitboxV1", {
    Text = "Optimizar hitbox v1",
    Tooltip = "La hitbox se ve de baja calidad: plana, sin brillo ni sombra.",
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
    Tooltip = "La hitbox queda transparente y solo se ven las lineas rojas.",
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

            for _, box in pairs(HitboxBoxes) do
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

        for _, box in pairs(HitboxBoxes) do
            box.LineThickness = Value
        end
    end,
})

KillerBox:AddToggle("OptSixer", {
    Text = "Quitar efecto rojo de Sixer",
    Tooltip = "Quita el tinte rojo de pantalla y los efectos del rayo de Sixer.",
    Default = false,

    Callback = function(Value)
        Features.Sixer = Value
        requestRebuild()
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
                "FPS: %d\nEfectos: %d | Texturas: %d\nPartes: %d | Hitbox: %d\nCola: %d",
                fps,
                Stats.Effects,
                Stats.Textures,
                Stats.Parts,
                Stats.Hitbox,
                math.max(QueueTail - QueueHead + 1, 0)
            ))
        end)
    end
end)

local function destroy()
    Features.General = false
    Features.Hitbox = 0
    Features.Sixer = false
    setDebug(false)
    rebuild()
    FpsConnection:Disconnect()
    pcall(function() Library:Unload() end)
end

if getgenv then
    getgenv().NightfallOpt = {
        Features = Features,
        Settings = OptSettings,
        Rebuild = requestRebuild,
        Destroy = destroy,
    }
end
