--[[
    ERROR CHEST AUTO FARM v7  |  Pet Simulator X  |  Delta Executor
    ---------------------------------------------------------------
    - Detector identifica o baú por NOME + TAMANHO + MESH (não confunde
      com outros itens que tenham o mesmo nome, ex: "Coins")
    - Clique virtual no CENTRO da tela (câmera aponta para o baú)
    - Tempo por baú ajustável na UI (botões - e +)
    - UI arrastável, minimizável e com rolagem (PC e mobile)
]]

----------------------------------------------------------------
-- SERVIÇOS
----------------------------------------------------------------
local Players          = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local TweenService     = game:GetService("TweenService")
local GuiService       = game:GetService("GuiService")
local CoreGui          = game:GetService("CoreGui")
local RS               = game:GetService("ReplicatedStorage")
local HttpService      = game:GetService("HttpService")

local VirtualInputManager
pcall(function() VirtualInputManager = game:GetService("VirtualInputManager") end)

local LocalPlayer = Players.LocalPlayer

----------------------------------------------------------------
-- EVITA EXECUÇÃO DUPLICADA
----------------------------------------------------------------
local ENV = (getgenv and getgenv()) or _G
if ENV.__ErrorChestFarm then
    pcall(function() ENV.__ErrorChestFarm.Destroy() end)
end

----------------------------------------------------------------
-- CONFIGURAÇÕES
----------------------------------------------------------------
local CONFIG = {
    CHEST_NAME    = "error chest",   -- nome do baú (minúsculo)
    EXACT         = false,           -- true = nome exato / false = contém
    SIGS          = {},              -- alvos salvos {name,class,size,mesh,tex}
    STRICT_MESH   = false,           -- true = exige mesh/textura iguais
    SIZE_TOL      = 0.1,             -- tolerância de tamanho (10%)
    SCAN_INTERVAL = 3,
    INTERACT_TIME = 6,               -- segundos por baú (ajustável na UI)
    POST_TP_WAIT  = 1,               -- espera após teleportar
    CLICK_DELAY   = 0.2,
    TP_OFFSET     = Vector3.new(0, 3, 0),
    MAX_DISTANCE  = 12,
    DETECT_RADIUS = 40,
    -- Troca de mundo: ReplicatedStorage.RemoteEvent:FireServer("<mundo>")
    WORLD_HOP       = false,
    WORLDS          = { "Spawn", "Fantasy", "Tech", "Axolotl Ocean", "Pixel", "Cat", "Doodle" },
    IDLE_BEFORE_HOP = 6,   -- s sem baús pendentes antes de trocar
    WORLD_WAIT      = 8,   -- s de espera após trocar de mundo
    HOP_USE_POS     = false, -- teleporte por posição (desativado: levava ao void)
}

----------------------------------------------------------------
-- ESTADO
----------------------------------------------------------------
local weak = { __mode = "k" }
local State = {
    Running   = false,
    Token     = 0,
    Known     = setmetatable({}, weak),
    Completed = setmetatable({}, weak),
    Rejected  = setmetatable({}, weak), -- [inst] = hora da última rejeição
    Found     = 0,
    Done      = 0,
    Destroyed = false,
    WorldIndex = 0,
    LastWorld  = "-",
    WorldPos   = {},      -- [mundo] = Vector3 (posição aprendida)
    Learning   = false,
}
local Connections = {}
local updateUI -- definido na seção de UI

----------------------------------------------------------------
-- UTILITÁRIOS
----------------------------------------------------------------
local function getRoot()
    local char = LocalPlayer.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function isValid(obj)
    return obj and obj.Parent ~= nil and obj:IsDescendantOf(workspace)
end

local function getPosition(obj)
    if not isValid(obj) then return nil end
    local ok, pos = pcall(function()
        if obj:IsA("Model") then
            return obj:GetPivot().Position
        elseif obj:IsA("BasePart") then
            return obj.Position
        else
            local part = obj:FindFirstChildWhichIsA("BasePart", true)
            return part and part.Position
        end
    end)
    return ok and pos or nil
end

local function getSize(obj)
    local ok, s = pcall(function()
        if obj:IsA("Model") then return obj:GetExtentsSize() end
        if obj:IsA("BasePart") then return obj.Size end
    end)
    return ok and s or nil
end

-- Retorna MeshId e TextureId do objeto (ou do primeiro mesh dentro dele)
local function getMeshInfo(obj)
    local mesh, tex
    local function check(o)
        if o:IsA("MeshPart") then
            mesh = mesh or o.MeshId
            tex = tex or o.TextureID
        elseif o:IsA("SpecialMesh") then
            mesh = mesh or o.MeshId
            tex = tex or o.TextureId
        end
    end
    pcall(function()
        check(obj)
        if not mesh then
            for _, d in ipairs(obj:GetDescendants()) do
                check(d)
                if mesh then break end
            end
        end
    end)
    if mesh == "" then mesh = nil end
    if tex == "" then tex = nil end
    return mesh, tex
end

local function buildSig(obj)
    local mesh, tex = getMeshInfo(obj)
    return {
        name = obj.Name, class = obj.ClassName,
        size = getSize(obj), mesh = mesh, tex = tex,
    }
end

----------------------------------------------------------------
-- LOCALIZAÇÃO DOS BAÚS
----------------------------------------------------------------
local function matchesSig(inst, sig)
    if inst.ClassName ~= sig.class then return false end
    if sig.size then
        local size = getSize(inst)
        if not size then return false end
        local ratio = (size - sig.size).Magnitude / math.max(sig.size.Magnitude, 0.01)
        if ratio > CONFIG.SIZE_TOL then return false end
    end
    if CONFIG.STRICT_MESH and (sig.mesh or sig.tex) then
        local mesh, tex = getMeshInfo(inst)
        if sig.mesh and mesh ~= sig.mesh then return false end
        if sig.tex and tex ~= sig.tex then return false end
    end
    return true
end

local function matchesTarget(inst)
    if not (inst:IsA("Model") or inst:IsA("BasePart") or inst:IsA("Folder")) then
        return false
    end
    local n = string.lower(inst.Name)
    -- com alvos salvos: nome + tamanho (+ mesh se ligado)
    if #CONFIG.SIGS > 0 then
        for _, sig in ipairs(CONFIG.SIGS) do
            if string.lower(sig.name) == n and matchesSig(inst, sig) then
                return true
            end
        end
        return false
    end
    -- sem alvos salvos: usa o nome digitado
    if CONFIG.EXACT then return n == CONFIG.CHEST_NAME end
    return string.find(n, CONFIG.CHEST_NAME, 1, true) ~= nil
end

local function hasKnownAncestor(inst)
    local p = inst.Parent
    while p and p ~= workspace do
        if State.Known[p] then return true end
        p = p.Parent
    end
    return false
end

local function register(inst)
    if State.Known[inst] then return end
    -- evita reavaliar a cada scan (reavalia após 15s, caso o baú ainda carregue)
    local rej = State.Rejected[inst]
    if rej and os.clock() - rej < 15 then return end

    if matchesTarget(inst) and not hasKnownAncestor(inst) then
        State.Known[inst] = true
        State.Found += 1
    else
        State.Rejected[inst] = os.clock()
    end
end

local function scan()
    local ok, err = pcall(function()
        local i = 0
        for _, inst in ipairs(workspace:GetDescendants()) do
            register(inst)
            i += 1
            if i % 3000 == 0 then task.wait() end
        end
    end)
    if not ok then warn("[ErrorChestFarm] Erro no scan:", err) end
end

local function getPending()
    local list = {}
    for chest in pairs(State.Known) do
        if isValid(chest) and not State.Completed[chest] then
            list[#list + 1] = chest
        end
    end
    return list
end

local function getNearest(list)
    local root = getRoot()
    if not root then return nil end
    local best, bestDist
    for _, chest in ipairs(list) do
        local pos = getPosition(chest)
        if pos then
            local d = (pos - root.Position).Magnitude
            if not bestDist or d < bestDist then
                best, bestDist = chest, d
            end
        end
    end
    return best
end

local function markDone(chest)
    if not State.Completed[chest] then
        State.Completed[chest] = true
        State.Done += 1
    end
end

-- Persistência (arquivo no workspace do executor)
local SAVE_FILE = "ErrorChestFarm_data.json"

local function saveData()
    if not writefile then return end
    pcall(function()
        local sigs = {}
        for _, sg in ipairs(CONFIG.SIGS) do
            sigs[#sigs + 1] = {
                name = sg.name, class = sg.class, mesh = sg.mesh, tex = sg.tex,
                size = sg.size and { sg.size.X, sg.size.Y, sg.size.Z } or nil,
            }
        end
        local worlds = {}
        for w, p in pairs(State.WorldPos) do worlds[w] = { p.X, p.Y, p.Z } end
        writefile(SAVE_FILE, HttpService:JSONEncode({ sigs = sigs, worlds = worlds }))
    end)
end

local function loadData()
    if not (isfile and readfile and isfile(SAVE_FILE)) then return end
    pcall(function()
        local data = HttpService:JSONDecode(readfile(SAVE_FILE))
        for _, sg in ipairs(data.sigs or {}) do
            CONFIG.SIGS[#CONFIG.SIGS + 1] = {
                name = sg.name, class = sg.class, mesh = sg.mesh, tex = sg.tex,
                size = sg.size and Vector3.new(sg.size[1], sg.size[2], sg.size[3]) or nil,
            }
        end
        for w, p in pairs(data.worlds or {}) do
            State.WorldPos[w] = Vector3.new(p[1], p[2], p[3])
        end
    end)
end

local function countWorlds()
    local n = 0
    for _ in pairs(State.WorldPos) do n += 1 end
    return n
end

local function resetCaches()
    State.Known = setmetatable({}, weak)
    State.Completed = setmetatable({}, weak)
    State.Rejected = setmetatable({}, weak)
    State.Found, State.Done = 0, 0
    task.spawn(function()
        scan()
        if updateUI then updateUI() end
    end)
end

-- Adiciona um alvo escolhido no detector (retorna true se for novo)
local function addSig(sig)
    for _, sg in ipairs(CONFIG.SIGS) do
        if string.lower(sg.name) == string.lower(sig.name) and sg.class == sig.class
            and sg.size and sig.size
            and (sg.size - sig.size).Magnitude <= math.max(sg.size.Magnitude, 0.01) * 0.05 then
            return false
        end
    end
    CONFIG.SIGS[#CONFIG.SIGS + 1] = sig
    saveData()
    State.Rejected = setmetatable({}, weak)
    task.spawn(function()
        scan()
        if updateUI then updateUI() end
    end)
    if updateUI then updateUI() end
    return true
end

-- Nome digitado (substitui os alvos salvos)
local function setTarget(name)
    name = string.lower((tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")))
    if name == "" then return end
    CONFIG.CHEST_NAME = name
    CONFIG.EXACT = false
    CONFIG.SIGS = {}
    saveData()
    resetCaches()
    if updateUI then updateUI() end
end

local function clearSigs()
    CONFIG.SIGS = {}
    saveData()
    resetCaches()
    if updateUI then updateUI() end
end

loadData()

----------------------------------------------------------------
-- DETECTOR (agrupa por nome + mesh + tamanho)
----------------------------------------------------------------
local function isPlayerObject(inst)
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character and inst:IsDescendantOf(plr.Character) then
            return true
        end
    end
    return false
end

local function sizeText(size)
    if not size then return "?" end
    return string.format("%.0f×%.0f×%.0f", size.X, size.Y, size.Z)
end

local function detectNearby(radius)
    local root = getRoot()
    if not root then return {} end
    local groups, i = {}, 0

    for _, inst in ipairs(workspace:GetDescendants()) do
        i += 1
        if i % 3000 == 0 then task.wait() end
        local isModel, isPart = inst:IsA("Model"), inst:IsA("BasePart")
        if (isModel or isPart) and not inst:IsA("Terrain") then
            local insideModel = isPart and inst.Parent and inst.Parent:IsA("Model")
            local tooBig = isPart and inst.Size.Magnitude > 80
            if not insideModel and not tooBig then
                local pos = getPosition(inst)
                if pos then
                    local d = (pos - root.Position).Magnitude
                    if d <= radius and not isPlayerObject(inst) then
                        local sig = buildSig(inst)
                        local key = table.concat({
                            sig.name, sig.class, tostring(sig.mesh), tostring(sig.tex),
                            sig.size and string.format("%.0f,%.0f,%.0f",
                                sig.size.X, sig.size.Y, sig.size.Z) or "",
                        }, "|")
                        local g = groups[key]
                        if not g then
                            groups[key] = { sig = sig, dist = d, count = 1,
                                path = inst:GetFullName() }
                        else
                            g.count += 1
                            if d < g.dist then g.dist, g.path = d, inst:GetFullName() end
                        end
                    end
                end
            end
        end
    end

    local list = {}
    for _, g in pairs(groups) do list[#list + 1] = g end
    table.sort(list, function(a, b) return a.dist < b.dist end)

    local out = {}
    for n = 1, math.min(15, #list) do
        local g = list[n]
        out[n] = g
        print(string.format("[ErrorChestFarm] %s (%s) tam=%s mesh=%s tex=%s %.0fm x%d -> %s",
            g.sig.name, g.sig.class, sizeText(g.sig.size), tostring(g.sig.mesh),
            tostring(g.sig.tex), g.dist, g.count, g.path))
    end
    return out
end

----------------------------------------------------------------
-- CÂMERA (aponta para o baú durante a interação)
----------------------------------------------------------------
local camLocked, prevCamType = false, nil

local function lockCamera(pos)
    pcall(function()
        local cam = workspace.CurrentCamera
        if not camLocked then
            prevCamType = cam.CameraType
            camLocked = true
        end
        cam.CameraType = Enum.CameraType.Scriptable
        cam.CFrame = CFrame.lookAt(pos + Vector3.new(0, 10, 12), pos)
    end)
end

local function unlockCamera()
    if not camLocked then return end
    camLocked = false
    pcall(function()
        workspace.CurrentCamera.CameraType = prevCamType or Enum.CameraType.Custom
    end)
end

----------------------------------------------------------------
-- TELEPORTE
----------------------------------------------------------------
local function teleportTo(chest)
    local root, pos = getRoot(), getPosition(chest)
    if not (root and pos) then return false end
    return pcall(function()
        root.AssemblyLinearVelocity = Vector3.zero
        root.CFrame = CFrame.new(pos + CONFIG.TP_OFFSET)
    end)
end

----------------------------------------------------------------
-- TROCA DE MUNDO
----------------------------------------------------------------
local function hopWorld()
    local worlds = CONFIG.WORLDS
    if #worlds == 0 then return false end
    local remote = RS:FindFirstChild("RemoteEvent")
    if not (remote and remote:IsA("RemoteEvent")) then
        warn("[ErrorChestFarm] RemoteEvent de mundos não encontrado")
        return false
    end
    State.WorldIndex = (State.WorldIndex % #worlds) + 1
    local name = worlds[State.WorldIndex]
    local ok = pcall(function() remote:FireServer(name) end)
    -- o aviso ao servidor não move o personagem: vai até a posição aprendida
    local pos = State.WorldPos[name]
    if ok and pos and CONFIG.HOP_USE_POS then
        task.wait(1.5)
        local root = getRoot()
        if root then
            pcall(function() root.CFrame = CFrame.new(pos + Vector3.new(0, 3, 0)) end)
        end
    end
    if ok then State.LastWorld = name end
    return ok, name
end

-- Aprendizado: quando VOCÊ troca de mundo pelo menu, guarda onde o
-- personagem apareceu (usado depois para ir até lá sozinho)
local learnInstalled = false
local function installLearner()
    if learnInstalled then return true end
    if not (hookmetamethod and getnamecallmethod) then return false end
    local ok = pcall(function()
        local old
        local wrap = newcclosure or function(f) return f end
        old = hookmetamethod(game, "__namecall", wrap(function(self, ...)
            if State.Destroyed or not State.Learning then
                return old(self, ...)
            end
            local m = getnamecallmethod()
            if m == "FireServer" and not (checkcaller and checkcaller())
                and self.Name == "RemoteEvent" then
                local a1 = (...)
                if type(a1) == "string" then
                    task.spawn(function()
                        pcall(function()
                            local wname
                            for _, w in ipairs(CONFIG.WORLDS) do
                                if string.lower(w) == string.lower(a1) then wname = w end
                            end
                            if not wname then return end
                            local root = getRoot()
                            if not root then return end
                            local before = root.Position
                            local t0 = os.clock()
                            while os.clock() - t0 < 10 do
                                task.wait(0.4)
                                local r = getRoot()
                                if r and (r.Position - before).Magnitude > 100 then
                                    task.wait(1.5) -- espera estabilizar
                                    r = getRoot()
                                    if r then
                                        State.WorldPos[wname] = r.Position
                                        State.LastWorld = wname
                                        saveData()
                                        if updateUI then updateUI() end
                                    end
                                    return
                                end
                            end
                        end)
                    end)
                end
            end
            return old(self, ...)
        end))
    end)
    learnInstalled = ok
    return ok
end

----------------------------------------------------------------
-- INTERAÇÃO / AUTO CLICK (centro da tela)
----------------------------------------------------------------
local function centerClick()
    if not VirtualInputManager then return end
    pcall(function()
        local vs = workspace.CurrentCamera.ViewportSize
        local inset = GuiService:GetGuiInset()
        local x, y = vs.X / 2, vs.Y / 2 + inset.Y
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 0)
        task.wait(0.03)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
end

local function interact(chest)
    local objects = chest:GetDescendants()
    objects[#objects + 1] = chest
    for _, obj in ipairs(objects) do
        if obj:IsA("ClickDetector") and fireclickdetector then
            pcall(fireclickdetector, obj)
        elseif obj:IsA("ProximityPrompt") and fireproximityprompt then
            pcall(function() obj.HoldDuration = 0 end)
            pcall(fireproximityprompt, obj)
        end
    end
    centerClick()
end

----------------------------------------------------------------
-- ROTINA DE FARM
----------------------------------------------------------------
local function processChest(chest, alive)
    if not teleportTo(chest) then
        markDone(chest)
        return
    end
    task.wait(CONFIG.POST_TP_WAIT)

    local startTime = os.clock()
    while alive() and isValid(chest)
        and (os.clock() - startTime) < CONFIG.INTERACT_TIME do
        local root, pos = getRoot(), getPosition(chest)
        if root and pos then
            if (root.Position - pos).Magnitude > CONFIG.MAX_DISTANCE then
                teleportTo(chest)
            end
            lockCamera(pos)
        end
        interact(chest)
        task.wait(CONFIG.CLICK_DELAY)
    end

    unlockCamera()
    if alive() then markDone(chest) end
end

local function farmLoop(myToken)
    local function alive()
        return State.Running and State.Token == myToken and not State.Destroyed
    end
    local lastScan, idleSince = 0, nil
    while alive() do
        local ok, err = pcall(function()
            if os.clock() - lastScan >= CONFIG.SCAN_INTERVAL then
                scan()
                lastScan = os.clock()
            end
            if not getRoot() then task.wait(1) return end
            local chest = getNearest(getPending())
            if chest then
                idleSince = nil
                processChest(chest, alive)
            else
                -- sem baús pendentes: troca de mundo (se ligado)
                if CONFIG.WORLD_HOP then
                    idleSince = idleSince or os.clock()
                    if os.clock() - idleSince >= CONFIG.IDLE_BEFORE_HOP then
                        idleSince = nil
                        hopWorld()
                        if updateUI then updateUI() end
                        task.wait(CONFIG.WORLD_WAIT)
                        lastScan = 0 -- força nova varredura
                    end
                end
                task.wait(1)
            end
        end)
        if not ok then
            warn("[ErrorChestFarm] Erro no loop:", err)
            unlockCamera()
            task.wait(1)
        end
        if updateUI then updateUI() end
        task.wait(0.1)
    end
    unlockCamera()
end

local function startFarm()
    if State.Running then return end
    State.Running = true
    State.Token += 1
    task.spawn(farmLoop, State.Token)
    if updateUI then updateUI() end
end

local function stopFarm()
    State.Running = false
    State.Token += 1
    unlockCamera()
    if updateUI then updateUI() end
end

local function teleportToNearest()
    scan()
    local chest = getNearest(getPending())
    if not chest then
        local all = {}
        for c in pairs(State.Known) do
            if isValid(c) then all[#all + 1] = c end
        end
        chest = getNearest(all)
    end
    if chest then teleportTo(chest) end
    if updateUI then updateUI() end
end

----------------------------------------------------------------
-- INTERFACE
----------------------------------------------------------------
local COLORS = {
    Bg     = Color3.fromRGB(22, 22, 30),
    Header = Color3.fromRGB(32, 32, 46),
    Accent = Color3.fromRGB(120, 90, 255),
    Green  = Color3.fromRGB(46, 190, 110),
    Red    = Color3.fromRGB(220, 70, 80),
    Blue   = Color3.fromRGB(60, 130, 230),
    Orange = Color3.fromRGB(230, 140, 50),
    Text   = Color3.fromRGB(235, 235, 245),
    Sub    = Color3.fromRGB(150, 150, 170),
}

local function create(class, props, children)
    local obj = Instance.new(class)
    for k, v in pairs(props) do obj[k] = v end
    for _, c in ipairs(children or {}) do c.Parent = obj end
    return obj
end
local function corner(r) return create("UICorner", { CornerRadius = UDim.new(0, r) }) end

local gui = create("ScreenGui", {
    Name = "ErrorChestFarmGUI", ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 999,
})
do
    local ok = pcall(function()
        if gethui then gui.Parent = gethui() else gui.Parent = CoreGui end
    end)
    if not ok or not gui.Parent then
        gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end
end

local HEADER_H, FULL_H, WIDTH = 36, 280, 260

local main = create("Frame", {
    Name = "Main", Size = UDim2.fromOffset(WIDTH, FULL_H),
    Position = UDim2.new(0.5, -WIDTH / 2, 0.15, 0),
    BackgroundColor3 = COLORS.Bg, BorderSizePixel = 0,
    ClipsDescendants = true, Parent = gui,
}, {
    corner(10),
    create("UIStroke", { Color = COLORS.Accent, Thickness = 1.5, Transparency = 0.3 }),
})

local header = create("Frame", {
    Size = UDim2.new(1, 0, 0, HEADER_H), BackgroundColor3 = COLORS.Header,
    BorderSizePixel = 0, Parent = main,
})
create("TextLabel", {
    Size = UDim2.new(1, -86, 1, 0), Position = UDim2.fromOffset(12, 0),
    BackgroundTransparency = 1, Text = "⚡ Error Chest Farm",
    Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = COLORS.Text,
    TextXAlignment = Enum.TextXAlignment.Left, Parent = header,
})
local minBtn = create("TextButton", {
    Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -34, 0.5, -12),
    BackgroundColor3 = COLORS.Accent, Text = "–", Font = Enum.Font.GothamBold,
    TextSize = 18, TextColor3 = COLORS.Text, Parent = header,
}, { corner(6) })
local closeBtn = create("TextButton", {
    Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -68, 0.5, -12),
    BackgroundColor3 = COLORS.Red, Text = "X", Font = Enum.Font.GothamBold,
    TextSize = 14, TextColor3 = Color3.new(1, 1, 1), Parent = header,
}, { corner(6) })

local content = create("ScrollingFrame", {
    Name = "Content",
    Size = UDim2.new(1, -12, 1, -(HEADER_H + 10)),
    Position = UDim2.fromOffset(6, HEADER_H + 6),
    BackgroundTransparency = 1, BorderSizePixel = 0,
    ScrollBarThickness = 4, ScrollBarImageColor3 = COLORS.Accent,
    CanvasSize = UDim2.new(0, 0, 0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
    ScrollingDirection = Enum.ScrollingDirection.Y,
    Parent = main,
}, {
    create("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
    create("UIPadding", { PaddingRight = UDim.new(0, 8), PaddingLeft = UDim.new(0, 4) }),
})

local function infoLabel(order, size)
    return create("TextLabel", {
        Size = UDim2.new(1, 0, 0, size or 22), BackgroundColor3 = COLORS.Header,
        Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = COLORS.Text,
        TextWrapped = true, LayoutOrder = order, Parent = content,
    }, { corner(6) })
end

local function button(text, color, order, parent, height)
    return create("TextButton", {
        Size = UDim2.new(1, 0, 0, height or 34), BackgroundColor3 = color,
        Text = text, Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = Color3.new(1, 1, 1), TextWrapped = true,
        LayoutOrder = order, Parent = parent or content,
    }, { corner(8) })
end

local statusLabel = infoLabel(1)
local targetLabel = infoLabel(2, 44)
local foundLabel  = infoLabel(3)
local doneLabel   = infoLabel(4)
local startBtn    = button("START AUTO FARM", COLORS.Green, 5)
local stopBtn     = button("STOP AUTO FARM", COLORS.Red, 6)
local tpBtn       = button("TELEPORT TO ERROR CHEST", COLORS.Blue, 7)

-- Ajuste do tempo por baú
local timeRow = create("Frame", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1,
    LayoutOrder = 8, Parent = content,
})
local timeMinus = create("TextButton", {
    Size = UDim2.new(0, 36, 1, 0), BackgroundColor3 = COLORS.Header,
    Text = "-", Font = Enum.Font.GothamBold, TextSize = 18,
    TextColor3 = COLORS.Text, Parent = timeRow,
}, { corner(6) })
local timeLabel = create("TextLabel", {
    Size = UDim2.new(1, -80, 1, 0), Position = UDim2.fromOffset(40, 0),
    BackgroundTransparency = 1, Font = Enum.Font.GothamMedium, TextSize = 12,
    TextColor3 = COLORS.Text, Parent = timeRow,
})
local timePlus = create("TextButton", {
    Size = UDim2.new(0, 36, 1, 0), Position = UDim2.new(1, -36, 0, 0),
    BackgroundColor3 = COLORS.Header, Text = "+", Font = Enum.Font.GothamBold,
    TextSize = 18, TextColor3 = COLORS.Text, Parent = timeRow,
}, { corner(6) })

-- Troca de mundo
local hopBtn = button("TROCAR DE MUNDO: OFF", COLORS.Header, 9)
local worldsBox = create("TextBox", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = COLORS.Header,
    Text = table.concat(CONFIG.WORLDS, ","),
    PlaceholderText = "Mundos separados por vírgula",
    PlaceholderColor3 = COLORS.Sub, ClearTextOnFocus = false,
    Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = COLORS.Text,
    LayoutOrder = 10, Parent = content,
}, { corner(6) })
local hopNowBtn = button("IR AO PRÓXIMO MUNDO (teste)", COLORS.Blue, 11)
local learnBtn = button("APRENDER MUNDOS: OFF", COLORS.Header, 12)
local meshBtn = button("FILTRO MESH/TEXTURA: OFF", COLORS.Header, 13)
local clearSigsBtn = button("LIMPAR ALVOS SALVOS", COLORS.Red, 14)
-- troca automática de mundo desativada por enquanto
for _, o in ipairs({ hopBtn, worldsBox, hopNowBtn, learnBtn }) do o.Visible = false end

create("TextLabel", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1,
    Text = "Nome do baú (digite) ou use o detector:",
    Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = COLORS.Sub,
    TextWrapped = true, LayoutOrder = 15, Parent = content,
})
local nameBox = create("TextBox", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = COLORS.Header,
    Text = "", PlaceholderText = "ex: Error Chest",
    PlaceholderColor3 = COLORS.Sub, ClearTextOnFocus = false,
    Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = COLORS.Text,
    LayoutOrder = 16, Parent = content,
}, { corner(6) })
local detectBtn = button("🔍 DETECTAR BAÚ PERTO DE MIM", COLORS.Orange, 17)
local resultsFrame = create("Frame", {
    Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
    BackgroundTransparency = 1, LayoutOrder = 18, Parent = content,
}, {
    create("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }),
})

local function clearResults()
    for _, c in ipairs(resultsFrame:GetChildren()) do
        if c:IsA("GuiObject") then c:Destroy() end
    end
end

local function addResultLabel(text)
    create("TextLabel", {
        Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, Text = text,
        Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = COLORS.Sub,
        TextWrapped = true, Parent = resultsFrame,
    })
end

updateUI = function()
    if State.Destroyed then return end
    pcall(function()
        statusLabel.Text = State.Running and "Status: 🟢 ON" or "Status: 🔴 OFF"
        statusLabel.TextColor3 = State.Running and COLORS.Green or COLORS.Red
        local alvo
        if #CONFIG.SIGS > 0 then
            alvo = #CONFIG.SIGS .. " salvo(s) (nome + tamanho)"
        else
            alvo = "\"" .. CONFIG.CHEST_NAME .. "\" (só pelo nome)"
        end
        targetLabel.Text = string.format("Alvo: %s\nPendentes: %d",
            alvo, #getPending())
        hopBtn.Text = "TROCAR DE MUNDO: " .. (CONFIG.WORLD_HOP and "ON" or "OFF")
        hopBtn.BackgroundColor3 = CONFIG.WORLD_HOP and COLORS.Green or COLORS.Header
        learnBtn.Text = "APRENDER MUNDOS: " .. (State.Learning and "ON" or "OFF")
        learnBtn.BackgroundColor3 = State.Learning and COLORS.Green or COLORS.Header
        meshBtn.Text = "FILTRO MESH/TEXTURA: " .. (CONFIG.STRICT_MESH and "ON" or "OFF")
        meshBtn.BackgroundColor3 = CONFIG.STRICT_MESH and COLORS.Green or COLORS.Header
        foundLabel.Text = "Error Chests encontrados: " .. State.Found
        doneLabel.Text  = "Error Chests concluídos: " .. State.Done
        timeLabel.Text  = "Tempo por baú: " .. CONFIG.INTERACT_TIME .. "s"
        startBtn.BackgroundTransparency = State.Running and 0.6 or 0
        stopBtn.BackgroundTransparency  = State.Running and 0 or 0.6
    end)
end

-- Botões
startBtn.Activated:Connect(startFarm)
stopBtn.Activated:Connect(stopFarm)
tpBtn.Activated:Connect(function() pcall(teleportToNearest) end)

hopBtn.Activated:Connect(function()
    CONFIG.WORLD_HOP = not CONFIG.WORLD_HOP
    updateUI()
end)
worldsBox.FocusLost:Connect(function()
    local list = {}
    for w in string.gmatch(worldsBox.Text, "[^,]+") do
        w = w:gsub("^%s+", ""):gsub("%s+$", "")
        if w ~= "" then list[#list + 1] = w end
    end
    if #list > 0 then
        CONFIG.WORLDS = list
        State.WorldIndex = 0
    end
end)
hopNowBtn.Activated:Connect(function()
    task.spawn(function()
        hopWorld()
        updateUI()
    end)
end)
learnBtn.Activated:Connect(function()
    State.Learning = not State.Learning
    if State.Learning and not installLearner() then
        State.Learning = false
        warn("[ErrorChestFarm] hook não suportado: aprendizado indisponível")
    end
    updateUI()
end)
meshBtn.Activated:Connect(function()
    CONFIG.STRICT_MESH = not CONFIG.STRICT_MESH
    resetCaches()
    updateUI()
end)
clearSigsBtn.Activated:Connect(clearSigs)
closeBtn.Activated:Connect(function()
    if ENV.__ErrorChestFarm then ENV.__ErrorChestFarm.Destroy() end
end)

timeMinus.Activated:Connect(function()
    CONFIG.INTERACT_TIME = math.max(2, CONFIG.INTERACT_TIME - 1)
    updateUI()
end)
timePlus.Activated:Connect(function()
    CONFIG.INTERACT_TIME = math.min(30, CONFIG.INTERACT_TIME + 1)
    updateUI()
end)

nameBox.FocusLost:Connect(function()
    if nameBox.Text ~= "" then
        setTarget(nameBox.Text)
    end
end)

local detecting = false
detectBtn.Activated:Connect(function()
    if detecting then return end
    detecting = true
    clearResults()
    addResultLabel("Procurando objetos perto de você...")
    task.spawn(function()
        local ok, list = pcall(detectNearby, CONFIG.DETECT_RADIUS)
        clearResults()
        if not ok or #list == 0 then
            addResultLabel("Nada encontrado. Chegue mais perto do baú e tente de novo.")
        else
            addResultLabel("Toque no item que é o baú (veja o tamanho):")
            for i, g in ipairs(list) do
                local label = string.format("%s · %s · %.0fm%s", g.sig.name,
                    sizeText(g.sig.size), g.dist, g.count > 1 and (" ×" .. g.count) or "")
                local b = button(label, COLORS.Header, i + 1, resultsFrame, 30)
                b.Font = Enum.Font.Gotham
                b.TextSize = 11
                b.Activated:Connect(function()
                    local isNew = addSig(g.sig)
                    nameBox.Text = g.sig.name
                    clearResults()
                    addResultLabel((isNew and "✅ Alvo salvo: " or "ℹ️ Já salvo: ") ..
                        g.sig.name .. " " .. sizeText(g.sig.size) ..
                        " (total " .. #CONFIG.SIGS .. "). Toque em START.")
                end)
            end
        end
        detecting = false
    end)
end)

-- Minimizar / maximizar
local minimized = false
minBtn.Activated:Connect(function()
    minimized = not minimized
    minBtn.Text = minimized and "+" or "–"
    content.Visible = not minimized
    TweenService:Create(main, TweenInfo.new(0.2, Enum.EasingStyle.Quad), {
        Size = UDim2.fromOffset(WIDTH, minimized and HEADER_H or FULL_H),
    }):Play()
end)

-- Arrastar
do
    local dragging, dragInput, dragStart, startPos
    table.insert(Connections, header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging, dragStart, startPos = true, input.Position, main.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end))
    table.insert(Connections, header.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end))
    table.insert(Connections, UserInputService.InputChanged:Connect(function(input)
        if dragging and input == dragInput then
            local d = input.Position - dragStart
            main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
end

----------------------------------------------------------------
-- DETECÇÃO CONTÍNUA + LIMPEZA
----------------------------------------------------------------
-- Novos objetos: espera um instante para os filhos (meshes) carregarem
table.insert(Connections, workspace.DescendantAdded:Connect(function(inst)
    task.delay(0.5, function()
        if not State.Destroyed then
            pcall(register, inst)
        end
    end)
end))

task.spawn(function()
    while not State.Destroyed do
        scan()
        updateUI()
        task.wait(CONFIG.SCAN_INTERVAL)
    end
end)

ENV.__ErrorChestFarm = {
    Destroy = function()
        State.Destroyed = true
        stopFarm()
        for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
        pcall(function() gui:Destroy() end)
    end,
}

updateUI()
print("[ErrorChestFarm] v7 carregado.")
