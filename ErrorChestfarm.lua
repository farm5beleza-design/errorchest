--[[
    ERROR CHEST AUTO FARM v2  |  Pet Simulator X  |  Delta Executor
    ---------------------------------------------------------------
    - Detecta o nome real do baú (botão "DETECTAR BAÚ PERTO DE MIM")
    - Teleporta, interage (ClickDetector / ProximityPrompt / clique virtual)
    - Percorre todos sem repetir os já concluídos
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
    CHEST_NAME    = "error chest",          -- nome do baú (minúsculo)
    EXACT         = false,                  -- true = nome exato / false = contém
    SCAN_INTERVAL = 3,
    INTERACT_TIME = 3,
    CLICK_DELAY   = 0.15,
    TP_OFFSET     = Vector3.new(0, 3, 0),
    MAX_DISTANCE  = 12,
    DETECT_RADIUS = 40,                     -- raio do detector (studs)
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
    Found     = 0,
    Done      = 0,
    Destroyed = false,
}
local Connections = {}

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

----------------------------------------------------------------
-- LOCALIZAÇÃO DOS BAÚS
----------------------------------------------------------------
local function matchesName(inst)
    if not (inst:IsA("Model") or inst:IsA("BasePart") or inst:IsA("Folder")) then
        return false
    end
    local n = string.lower(inst.Name)
    if CONFIG.EXACT then
        return n == CONFIG.CHEST_NAME
    end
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
    if State.Known[inst] or not matchesName(inst) or hasKnownAncestor(inst) then
        return
    end
    State.Known[inst] = true
    State.Found += 1
end

local function scan()
    local ok, err = pcall(function()
        local i = 0
        for _, inst in ipairs(workspace:GetDescendants()) do
            register(inst)
            i += 1
            if i % 3000 == 0 then task.wait() end -- evita travar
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

-- Define novo nome-alvo e reinicia contadores
local updateUI
local function setTarget(name, exact)
    name = string.lower((name or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    if name == "" then return end
    CONFIG.CHEST_NAME = name
    CONFIG.EXACT = exact and true or false
    State.Known = setmetatable({}, weak)
    State.Completed = setmetatable({}, weak)
    State.Found, State.Done = 0, 0
    task.spawn(function()
        scan()
        if updateUI then updateUI() end
    end)
    if updateUI then updateUI() end
end

----------------------------------------------------------------
-- DETECTOR: lista objetos perto do jogador
----------------------------------------------------------------
local function isPlayerObject(inst)
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character and inst:IsDescendantOf(plr.Character) then
            return true
        end
    end
    return false
end

local function detectNearby(radius)
    local root = getRoot()
    if not root then return {} end
    local best, i = {}, 0
    for _, inst in ipairs(workspace:GetDescendants()) do
        i += 1
        if i % 3000 == 0 then task.wait() end
        local isModel, isPart = inst:IsA("Model"), inst:IsA("BasePart")
        if (isModel or isPart) and not inst:IsA("Terrain") then
            -- peças dentro de Model são representadas pelo Model
            local insideModel = isPart and inst.Parent and inst.Parent:IsA("Model")
            local tooBig = isPart and inst.Size.Magnitude > 80
            if not insideModel and not tooBig then
                local pos = getPosition(inst)
                if pos then
                    local d = (pos - root.Position).Magnitude
                    if d <= radius and not isPlayerObject(inst) then
                        local cur = best[inst.Name]
                        if not cur or d < cur.dist then
                            best[inst.Name] = {
                                name = inst.Name, class = inst.ClassName,
                                dist = d, path = inst:GetFullName(),
                            }
                        end
                    end
                end
            end
        end
    end
    local list = {}
    for _, v in pairs(best) do list[#list + 1] = v end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    local out = {}
    for n = 1, math.min(12, #list) do
        out[n] = list[n]
        print(string.format("[ErrorChestFarm] %s (%s) %.0fm -> %s",
            list[n].name, list[n].class, list[n].dist, list[n].path))
    end
    return out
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
-- INTERAÇÃO / AUTO CLICK
----------------------------------------------------------------
local function virtualClick(pos)
    if not VirtualInputManager then return end
    pcall(function()
        local cam = workspace.CurrentCamera
        local screen, onScreen = cam:WorldToViewportPoint(pos)
        if not onScreen then return end
        local inset = GuiService:GetGuiInset()
        local x, y = screen.X, screen.Y + inset.Y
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
    local pos = getPosition(chest)
    if pos then virtualClick(pos) end
end

----------------------------------------------------------------
-- ROTINA DE FARM
----------------------------------------------------------------
local function processChest(chest, alive)
    if not teleportTo(chest) then
        markDone(chest) -- baú inacessível: não ficar preso nele
        return
    end
    task.wait(0.3)

    local startTime = os.clock()
    while alive() and isValid(chest)
        and (os.clock() - startTime) < CONFIG.INTERACT_TIME do
        local root, pos = getRoot(), getPosition(chest)
        if root and pos and (root.Position - pos).Magnitude > CONFIG.MAX_DISTANCE then
            teleportTo(chest)
        end
        interact(chest)
        task.wait(CONFIG.CLICK_DELAY)
    end

    if alive() then markDone(chest) end
end

local function farmLoop(myToken)
    local function alive()
        return State.Running and State.Token == myToken and not State.Destroyed
    end
    local lastScan = 0
    while alive() do
        local ok, err = pcall(function()
            if os.clock() - lastScan >= CONFIG.SCAN_INTERVAL then
                scan()
                lastScan = os.clock()
            end
            if not getRoot() then task.wait(1) return end
            local chest = getNearest(getPending())
            if chest then
                processChest(chest, alive)
            else
                task.wait(1)
            end
        end)
        if not ok then
            warn("[ErrorChestFarm] Erro no loop:", err)
            task.wait(1)
        end
        if updateUI then updateUI() end
        task.wait(0.1)
    end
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

local HEADER_H, FULL_H, WIDTH = 36, 270, 260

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
    Size = UDim2.new(1, -50, 1, 0), Position = UDim2.fromOffset(12, 0),
    BackgroundTransparency = 1, Text = "⚡ Error Chest Farm",
    Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = COLORS.Text,
    TextXAlignment = Enum.TextXAlignment.Left, Parent = header,
})
local minBtn = create("TextButton", {
    Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -34, 0.5, -12),
    BackgroundColor3 = COLORS.Accent, Text = "–", Font = Enum.Font.GothamBold,
    TextSize = 18, TextColor3 = COLORS.Text, Parent = header,
}, { corner(6) })

-- Conteúdo com rolagem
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
local targetLabel = infoLabel(2, 34)
local foundLabel  = infoLabel(3)
local doneLabel   = infoLabel(4)
local startBtn    = button("START AUTO FARM", COLORS.Green, 5)
local stopBtn     = button("STOP AUTO FARM", COLORS.Red, 6)
local tpBtn       = button("TELEPORT TO ERROR CHEST", COLORS.Blue, 7)

create("TextLabel", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1,
    Text = "Nome do baú no jogo (digite ou use o detector):",
    Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = COLORS.Sub,
    TextWrapped = true, LayoutOrder = 8, Parent = content,
})
local nameBox = create("TextBox", {
    Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = COLORS.Header,
    Text = "", PlaceholderText = "ex: Error Chest",
    PlaceholderColor3 = COLORS.Sub, ClearTextOnFocus = false,
    Font = Enum.Font.Gotham, TextSize = 13, TextColor3 = COLORS.Text,
    LayoutOrder = 9, Parent = content,
}, { corner(6) })
local detectBtn = button("🔍 DETECTAR BAÚ PERTO DE MIM", COLORS.Orange, 10)
local resultsFrame = create("Frame", {
    Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
    BackgroundTransparency = 1, LayoutOrder = 11, Parent = content,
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
        targetLabel.Text = string.format("Alvo: \"%s\" (%s)\nPendentes: %d",
            CONFIG.CHEST_NAME, CONFIG.EXACT and "exato" or "contém", #getPending())
        foundLabel.Text = "Error Chests encontrados: " .. State.Found
        doneLabel.Text  = "Error Chests concluídos: " .. State.Done
        startBtn.BackgroundTransparency = State.Running and 0.6 or 0
        stopBtn.BackgroundTransparency  = State.Running and 0 or 0.6
    end)
end

-- Botões
startBtn.Activated:Connect(startFarm)
stopBtn.Activated:Connect(stopFarm)
tpBtn.Activated:Connect(function() pcall(teleportToNearest) end)

nameBox.FocusLost:Connect(function()
    if nameBox.Text ~= "" then
        setTarget(nameBox.Text, false)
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
            addResultLabel("Toque no nome do baú:")
            for i, item in ipairs(list) do
                local b = button(string.format("%s  (%s, %.0fm)", item.name, item.class, item.dist),
                    COLORS.Header, i + 1, resultsFrame, 28)
                b.Font = Enum.Font.Gotham
                b.TextSize = 11
                b.Activated:Connect(function()
                    setTarget(item.name, true) -- nome exato
                    nameBox.Text = item.name
                    clearResults()
                    addResultLabel("✅ Alvo definido: " .. item.name .. ". Agora toque em START.")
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
table.insert(Connections, workspace.DescendantAdded:Connect(function(inst)
    pcall(function() register(inst) end)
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
print("[ErrorChestFarm] v2 carregado.")
