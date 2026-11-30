--[[
    ERROR CHEST AUTO FARM  |  Pet Simulator X  |  Delta Executor
    ---------------------------------------------------------------
    - Localiza todos os "Error Chest" no mapa (e detecta novos)
    - Teleporta, interage (ClickDetector / ProximityPrompt / clique virtual)
    - Percorre todos sem repetir os já concluídos
    - UI moderna, arrastável, minimizável (PC e mobile)
]]

----------------------------------------------------------------
-- SERVIÇOS
----------------------------------------------------------------
local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local GuiService        = game:GetService("GuiService")
local CoreGui           = game:GetService("CoreGui")

local VirtualInputManager
pcall(function() VirtualInputManager = game:GetService("VirtualInputManager") end)

local LocalPlayer = Players.LocalPlayer
local Camera      = workspace.CurrentCamera

----------------------------------------------------------------
-- EVITA EXECUÇÃO DUPLICADA (destrói a instância anterior)
----------------------------------------------------------------
local ENV = (getgenv and getgenv()) or _G
if ENV.__ErrorChestFarm then
    pcall(function() ENV.__ErrorChestFarm.Destroy() end)
end

----------------------------------------------------------------
-- CONFIGURAÇÕES
----------------------------------------------------------------
local CONFIG = {
    CHEST_NAME     = "error chest",          -- nome (minúsculo, busca parcial)
    SCAN_INTERVAL  = 3,                      -- segundos entre varreduras
    INTERACT_TIME  = 3,                      -- tempo máximo interagindo por baú
    CLICK_DELAY    = 0.15,                   -- intervalo entre cliques
    TP_OFFSET      = Vector3.new(0, 3, 0),   -- offset do teleporte
    MAX_DISTANCE   = 12,                     -- reteleporta se ficar mais longe
    MAX_VISITS     = 2,                      -- visitas máximas por baú
}

----------------------------------------------------------------
-- ESTADO
----------------------------------------------------------------
local weak = { __mode = "k" }
local State = {
    Running   = false,
    Token     = 0,                       -- invalida rotinas antigas
    Known     = setmetatable({}, weak),  -- [baú] = true
    Completed = setmetatable({}, weak),  -- [baú] = true
    Visits    = setmetatable({}, weak),  -- [baú] = nº de visitas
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

local function isValid(chest)
    return chest and chest.Parent ~= nil and chest:IsDescendantOf(workspace)
end

-- Retorna a posição de um baú (Model, BasePart ou outro container)
local function getPosition(chest)
    if not isValid(chest) then return nil end
    local ok, pos = pcall(function()
        if chest:IsA("Model") then
            return chest:GetPivot().Position
        elseif chest:IsA("BasePart") then
            return chest.Position
        else
            local part = chest:FindFirstChildWhichIsA("BasePart", true)
            return part and part.Position
        end
    end)
    return ok and pos or nil
end

----------------------------------------------------------------
-- LOCALIZAÇÃO DOS ERROR CHESTS
----------------------------------------------------------------
local function matchesName(inst)
    if not (inst:IsA("Model") or inst:IsA("BasePart") or inst:IsA("Folder")) then
        return false
    end
    return string.find(string.lower(inst.Name), CONFIG.CHEST_NAME, 1, true) ~= nil
end

-- Ignora filhos de um baú já registrado (evita contagem dupla)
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

-- Varredura completa do mapa
local function scan()
    local ok, err = pcall(function()
        for _, inst in ipairs(workspace:GetDescendants()) do
            register(inst)
        end
    end)
    if not ok then warn("[ErrorChestFarm] Erro no scan:", err) end
end

-- Lista de baús existentes e pendentes
local function getPending()
    local list = {}
    for chest in pairs(State.Known) do
        if isValid(chest) and not State.Completed[chest] then
            list[#list + 1] = chest
        end
    end
    return list
end

-- Baú mais próximo do jogador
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

----------------------------------------------------------------
-- TELEPORTE
----------------------------------------------------------------
local function teleportTo(chest)
    local root, pos = getRoot(), getPosition(chest)
    if not (root and pos) then return false end
    local ok = pcall(function()
        root.AssemblyLinearVelocity = Vector3.zero
        root.CFrame = CFrame.new(pos + CONFIG.TP_OFFSET)
    end)
    return ok
end

----------------------------------------------------------------
-- INTERAÇÃO / AUTO CLICK
----------------------------------------------------------------
local function virtualClick(pos)
    if not VirtualInputManager then return end
    pcall(function()
        local cam = workspace.CurrentCamera or Camera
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
    -- 1) ClickDetector / ProximityPrompt dentro do baú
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
    -- 2) Clique virtual na tela (fallback / auto click)
    local pos = getPosition(chest)
    if pos then virtualClick(pos) end
end

----------------------------------------------------------------
-- ROTINA DE FARM
----------------------------------------------------------------
local updateUI -- definido na seção de UI

local function processChest(chest, alive)
    State.Visits[chest] = (State.Visits[chest] or 0) + 1
    if not teleportTo(chest) then return end
    task.wait(0.3)

    local startTime = os.clock()
    while alive() and isValid(chest)
        and (os.clock() - startTime) < CONFIG.INTERACT_TIME do
        -- reteleporta caso tenha sido puxado para longe
        local root, pos = getRoot(), getPosition(chest)
        if root and pos and (root.Position - pos).Magnitude > CONFIG.MAX_DISTANCE then
            teleportTo(chest)
        end
        interact(chest)
        task.wait(CONFIG.CLICK_DELAY)
    end

    if not alive() then return end
    -- Concluído: baú sumiu OU tempo esgotado OU visitas máximas
    if not isValid(chest) or State.Visits[chest] >= CONFIG.MAX_VISITS
        or true then
        markDone(chest)
    end
end

local function farmLoop(myToken)
    local function alive()
        return State.Running and State.Token == myToken and not State.Destroyed
    end

    local lastScan = 0
    while alive() do
        local ok, err = pcall(function()
            -- detecção contínua de novos baús
            if os.clock() - lastScan >= CONFIG.SCAN_INTERVAL then
                scan()
                lastScan = os.clock()
            end

            if not getRoot() then task.wait(1) return end

            local chest = getNearest(getPending())
            if chest then
                processChest(chest, alive)
            else
                task.wait(1) -- nada pendente: aguarda novos baús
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
    if State.Running then return end        -- impede rotinas simultâneas
    State.Running = true
    State.Token += 1
    local myToken = State.Token
    task.spawn(farmLoop, myToken)
    if updateUI then updateUI() end
end

local function stopFarm()
    State.Running = false
    State.Token += 1                        -- invalida a rotina atual
    if updateUI then updateUI() end
end

local function teleportToNearest()
    scan()
    local pending = getPending()
    local chest = getNearest(pending)
    if not chest then
        -- se tudo foi concluído, vai ao mais próximo existente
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
-- INTERFACE GRÁFICA
----------------------------------------------------------------
local COLORS = {
    Bg      = Color3.fromRGB(22, 22, 30),
    Header  = Color3.fromRGB(32, 32, 46),
    Accent  = Color3.fromRGB(120, 90, 255),
    Green   = Color3.fromRGB(46, 190, 110),
    Red     = Color3.fromRGB(220, 70, 80),
    Blue    = Color3.fromRGB(60, 130, 230),
    Text    = Color3.fromRGB(235, 235, 245),
    SubText = Color3.fromRGB(150, 150, 170),
}

local function create(class, props, children)
    local obj = Instance.new(class)
    for k, v in pairs(props) do obj[k] = v end
    for _, c in ipairs(children or {}) do c.Parent = obj end
    return obj
end

local function corner(r) return create("UICorner", { CornerRadius = UDim.new(0, r) }) end

-- Escolhe o melhor parent para a GUI
local gui = create("ScreenGui", {
    Name = "ErrorChestFarmGUI",
    ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    DisplayOrder = 999,
})
do
    local ok = pcall(function()
        if gethui then gui.Parent = gethui() else gui.Parent = CoreGui end
    end)
    if not ok or not gui.Parent then
        gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end
end

local HEADER_H, FULL_H, WIDTH = 36, 252, 250

local main = create("Frame", {
    Name = "Main",
    Size = UDim2.fromOffset(WIDTH, FULL_H),
    Position = UDim2.new(0.5, -WIDTH / 2, 0.3, 0),
    BackgroundColor3 = COLORS.Bg,
    BorderSizePixel = 0,
    ClipsDescendants = true,
    Parent = gui,
}, {
    corner(10),
    create("UIStroke", { Color = COLORS.Accent, Thickness = 1.5, Transparency = 0.3 }),
})

-- Cabeçalho (área de arraste)
local header = create("Frame", {
    Name = "Header",
    Size = UDim2.new(1, 0, 0, HEADER_H),
    BackgroundColor3 = COLORS.Header,
    BorderSizePixel = 0,
    Parent = main,
})
create("TextLabel", {
    Size = UDim2.new(1, -50, 1, 0),
    Position = UDim2.fromOffset(12, 0),
    BackgroundTransparency = 1,
    Text = "⚡ Error Chest Farm",
    Font = Enum.Font.GothamBold,
    TextSize = 14,
    TextColor3 = COLORS.Text,
    TextXAlignment = Enum.TextXAlignment.Left,
    Parent = header,
})
local minBtn = create("TextButton", {
    Size = UDim2.fromOffset(28, 24),
    Position = UDim2.new(1, -34, 0.5, -12),
    BackgroundColor3 = COLORS.Accent,
    Text = "–",
    Font = Enum.Font.GothamBold,
    TextSize = 18,
    TextColor3 = COLORS.Text,
    AutoButtonColor = true,
    Parent = header,
}, { corner(6) })

-- Conteúdo
local content = create("Frame", {
    Name = "Content",
    Size = UDim2.new(1, -20, 1, -(HEADER_H + 10)),
    Position = UDim2.fromOffset(10, HEADER_H + 6),
    BackgroundTransparency = 1,
    Parent = main,
}, {
    create("UIListLayout", {
        Padding = UDim.new(0, 6),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }),
})

local function infoLabel(order)
    return create("TextLabel", {
        Size = UDim2.new(1, 0, 0, 22),
        BackgroundColor3 = COLORS.Header,
        Font = Enum.Font.GothamMedium,
        TextSize = 13,
        TextColor3 = COLORS.Text,
        LayoutOrder = order,
        Parent = content,
    }, { corner(6) })
end

local function button(text, color, order)
    return create("TextButton", {
        Size = UDim2.new(1, 0, 0, 34),
        BackgroundColor3 = color,
        Text = text,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = Color3.new(1, 1, 1),
        LayoutOrder = order,
        Parent = content,
    }, { corner(8) })
end

local statusLabel = infoLabel(1)
local foundLabel  = infoLabel(2)
local doneLabel   = infoLabel(3)
local startBtn    = button("START AUTO FARM", COLORS.Green, 4)
local stopBtn     = button("STOP AUTO FARM", COLORS.Red, 5)
local tpBtn       = button("TELEPORT TO ERROR CHEST", COLORS.Blue, 6)

-- Atualiza os textos da UI
updateUI = function()
    if State.Destroyed then return end
    pcall(function()
        if State.Running then
            statusLabel.Text = "Status: 🟢 ON"
            statusLabel.TextColor3 = COLORS.Green
        else
            statusLabel.Text = "Status: 🔴 OFF"
            statusLabel.TextColor3 = COLORS.Red
        end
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

-- Arrastar (mouse e toque)
do
    local dragging, dragInput, dragStart, startPos
    table.insert(Connections, header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = main.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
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
            local delta = input.Position - dragStart
            main.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
        end
    end))
end

----------------------------------------------------------------
-- DETECÇÃO CONTÍNUA + LIMPEZA
----------------------------------------------------------------
-- Novos baús assim que aparecem no mapa
table.insert(Connections, workspace.DescendantAdded:Connect(function(inst)
    pcall(function()
        register(inst)
        updateUI()
    end)
end))

-- Varredura periódica (independente do farm) para manter contadores
task.spawn(function()
    while not State.Destroyed do
        scan()
        updateUI()
        task.wait(CONFIG.SCAN_INTERVAL)
    end
end)

-- Destruição total do script
ENV.__ErrorChestFarm = {
    Destroy = function()
        State.Destroyed = true
        stopFarm()
        for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
        pcall(function() gui:Destroy() end)
    end,
}

scan()
updateUI()
print("[ErrorChestFarm] Carregado com sucesso.")
