local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer
local env = (getgenv and getgenv()) or _G
if env.ChopFarmStop then pcall(env.ChopFarmStop) end

local Config = {
    HomeCFrame = CFrame.new(82.640007, 3.26048112, -6.36646291e-12,
        -1.19209275e-07, -3.25133414e-08, -1,
        -1.7299163e-08, 1, -3.25133378e-08,
        1, 1.72991594e-08, -1.19209275e-07),
    TweenSpeed = 60,      -- stud per detik
    MaxZone = 28,
    ChopDistance = 6,     -- belum dikalibrasi
    SwingDelay = 0.25,
    ChopTimeout = 60,
    FruitRadius = 35,     -- belum dikalibrasi
    AxeKeyword = "axe",
    Selected = {},
}

local Mutations = { "Shiny", "Wet", "Bloom", "Electric", "Chocolate", "Gold", "Toxic",
    "Diamond", "Rainbow", "Volcanic", "Dark Matter", "Frozen", "Astral", "Nebula",
    "Divine", "+1000%", "Glitched" }

local alive, running, runId = true, false, 0
local activeTween = nil
local skipped = setmetatable({}, { __mode = "k" })
local connections = {}
local setStatus = function() end

local function connect(signal, fn)
    local c = signal:Connect(fn)
    table.insert(connections, c)
    return c
end

---------------------------------------------------------------- deteksi
local function matches(text, mutation)
    text = string.lower(text)
    local key = string.lower(mutation)
    if mutation == "+1000%" then
        return string.find((string.gsub(text, ",", "")), "+1000%", 1, true) ~= nil
    end
    -- harus di awal kata, "Gold" juga cocok dengan "Golden"
    return string.find(" " .. text, "[^%a]" .. key) ~= nil
end

local function collectTexts(tree)
    local texts = { tree.Name }
    local list = tree:GetDescendants()
    table.insert(list, tree)
    for _, obj in ipairs(list) do
        for name, value in pairs(obj:GetAttributes()) do
            if value == true then table.insert(texts, name) end
            if type(value) == "string" then table.insert(texts, value) end
        end
        if obj:IsA("StringValue") then
            table.insert(texts, obj.Value)
        elseif obj:IsA("TextLabel") and obj.Visible then
            table.insert(texts, obj.ContentText)
        end
    end
    return texts
end

local function wantedMutation(tree)
    local texts = collectTexts(tree)
    for _, mutation in ipairs(Mutations) do
        if Config.Selected[mutation] then
            for _, text in ipairs(texts) do
                if matches(text, mutation) then return mutation end
            end
        end
    end
    return nil
end

local function treeZonesFolder()
    local lobby = workspace:FindFirstChild("Lobby")
    return lobby and lobby:FindFirstChild("TreeZones")
end

local function getZones()
    local zones, folder = {}, treeZonesFolder()
    if not folder then return zones end
    for _, child in ipairs(folder:GetChildren()) do
        local n = tonumber(string.match(child.Name, "^Zone%s*(%d+)$"))
        if n then table.insert(zones, { index = n, inst = child }) end
    end
    table.sort(zones, function(a, b) return a.index > b.index end)
    return zones
end

local function addTrees(container, out)
    for _, child in ipairs(container:GetChildren()) do
        if child:IsA("Model") then
            table.insert(out, child)
        elseif child:IsA("Folder") then
            addTrees(child, out)
        end
    end
end

local function rootPart()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then return root, hum, char end
    return nil
end

-- zona tertinggi dulu, lalu pohon terdekat
local function findTarget()
    local root = rootPart()
    if not root then return nil end
    for _, zone in ipairs(getZones()) do
        if zone.index <= Config.MaxZone then
            local trees, best, bestDist, bestMutation = {}, nil, math.huge, nil
            addTrees(zone.inst, trees)
            for _, tree in ipairs(trees) do
                if (skipped[tree] or 0) < os.clock() then
                    local mutation = wantedMutation(tree)
                    local dist = (tree:GetPivot().Position - root.Position).Magnitude
                    if mutation and dist < bestDist then
                        best, bestDist, bestMutation = tree, dist, mutation
                    end
                end
            end
            if best then return best, bestMutation, zone.index end
        end
    end
    return nil
end

---------------------------------------------------------------- gerak
local function active(id)
    return alive and running and id == runId
end

local function tweenTo(goal, id)
    local root, _, char = rootPart()
    if not root then return false end
    local duration = math.max((goal.Position - root.Position).Magnitude / Config.TweenSpeed, 0.05)
    local changed = {}
    local noclip = RunService.Stepped:Connect(function()
        for _, part in ipairs(char:GetDescendants()) do
            if part:IsA("BasePart") and part.CanCollide then
                changed[part] = true
                part.CanCollide = false
            end
        end
        root.AssemblyLinearVelocity = Vector3.zero
    end)
    local tween = TweenService:Create(root, TweenInfo.new(duration, Enum.EasingStyle.Linear), { CFrame = goal })
    activeTween = tween
    tween:Play()
    local started = os.clock()
    while active(id) and root.Parent and tween.PlaybackState ~= Enum.PlaybackState.Completed
        and os.clock() - started < duration + 2 do
        task.wait()
    end
    local done = tween.PlaybackState == Enum.PlaybackState.Completed
    tween:Cancel()
    noclip:Disconnect()
    for part in pairs(changed) do
        if part.Parent then part.CanCollide = true end
    end
    return done and active(id)
end

---------------------------------------------------------------- tebang & pickup
local function equipAxe()
    local _, hum, char = rootPart()
    if not hum then return nil end
    for _, container in ipairs({ char, LocalPlayer:FindFirstChildOfClass("Backpack") }) do
        for _, tool in ipairs(container:GetChildren()) do
            if tool:IsA("Tool") and string.find(string.lower(tool.Name), Config.AxeKeyword, 1, true) then
                if tool.Parent ~= char then hum:EquipTool(tool) end
                return tool
            end
        end
    end
    return nil
end

local function fruitFolder()
    return workspace:FindFirstChild("GroundFruits")
end

local function snapshotFruits()
    local set, folder = {}, fruitFolder()
    if folder then
        for _, fruit in ipairs(folder:GetChildren()) do set[fruit] = true end
    end
    return set
end

local function newFruits(before, position)
    local out, folder = {}, fruitFolder()
    if folder then
        for _, fruit in ipairs(folder:GetChildren()) do
            if not before[fruit] and fruit:IsA("Model")
                and (fruit:GetPivot().Position - position).Magnitude <= Config.FruitRadius then
                table.insert(out, fruit)
            end
        end
    end
    return out
end

local function treeGone(tree)
    if not tree.Parent then return true end
    for _, part in ipairs(tree:GetDescendants()) do
        if part:IsA("BasePart") and part.Transparency < 1 then return false end
    end
    return true
end

local function chop(tree, before, position, id)
    local started = os.clock()
    while active(id) and os.clock() - started < Config.ChopTimeout do
        if treeGone(tree) or #newFruits(before, position) > 0 then return true end
        local tool = equipAxe()
        if not tool then
            setStatus("axe ga ketemu di backpack")
            return false
        end
        tool:Activate()
        if mouse2click and (not isrbxactive or isrbxactive()) then pcall(mouse2click) end
        task.wait(Config.SwingDelay)
    end
    return false
end

local function pickup(fruit, id)
    local prompt = fruit:FindFirstChildWhichIsA("ProximityPrompt", true)
    if not prompt then return false end
    if not tweenTo(CFrame.new(fruit:GetPivot().Position + Vector3.new(0, 3, 0)), id) then return false end
    for _ = 1, 4 do
        if not active(id) then return false end
        if not fruit.Parent or not prompt.Parent then return true end
        if fireproximityprompt then
            fireproximityprompt(prompt)
        else
            prompt:InputHoldBegin()
            task.wait(prompt.HoldDuration + 0.1)
            prompt:InputHoldEnd()
        end
        task.wait(0.4)
    end
    return not fruit.Parent or not prompt.Parent
end

local function farmLoop(id)
    while active(id) do
        if not treeZonesFolder() then
            setStatus("Workspace.Lobby.TreeZones ga ada")
            task.wait(2)
        elseif next(Config.Selected) == nil then
            setStatus("pilih mutasi dulu")
            task.wait(1)
        elseif not rootPart() then
            setStatus("nunggu respawn")
            task.wait(1)
        else
            local tree, mutation, zone = findTarget()
            if not tree then
                setStatus("nyari mutasi, max zone " .. Config.MaxZone)
                task.wait(1.5)
            elseif tweenTo(Config.HomeCFrame, id) then
                equipAxe()
                local position = tree:GetPivot().Position
                local root = rootPart()
                local away = root and (root.Position - position) * Vector3.new(1, 0, 1) or Vector3.zero
                away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
                local stand = position + away * Config.ChopDistance
                stand = Vector3.new(stand.X, Config.HomeCFrame.Position.Y, stand.Z)
                setStatus("menuju " .. mutation .. " di zone " .. zone)
                if tweenTo(CFrame.lookAt(stand, Vector3.new(position.X, stand.Y, position.Z)), id) then
                    local before = snapshotFruits()
                    setStatus("nebang " .. mutation)
                    if chop(tree, before, position, id) then
                        task.wait(1)
                        local got = 0
                        for _, fruit in ipairs(newFruits(before, position)) do
                            if pickup(fruit, id) then got = got + 1 end
                        end
                        setStatus("dapet " .. got .. " buah, pulang")
                        tweenTo(Config.HomeCFrame, id)
                        task.wait(1)
                    end
                    skipped[tree] = os.clock() + 15
                end
            end
        end
        task.wait(0.1)
    end
end

---------------------------------------------------------------- dump struktur
local function dumpZones()
    local lines = {}
    local function walk(inst, depth)
        if depth > 5 or #lines > 300 then return end
        local extra = ""
        local ok, json = pcall(HttpService.JSONEncode, HttpService, inst:GetAttributes())
        if ok and json ~= "[]" and json ~= "{}" then extra = " " .. json end
        if inst:IsA("TextLabel") then extra = extra .. " text=" .. inst.ContentText end
        table.insert(lines, string.rep("  ", depth) .. inst.Name .. " [" .. inst.ClassName .. "]" .. extra)
        for i, child in ipairs(inst:GetChildren()) do
            if i > 12 then break end
            walk(child, depth + 1)
        end
    end
    local zones = getZones()
    if zones[#zones] then walk(zones[#zones].inst, 0) end
    local text = table.concat(lines, "\n")
    print(text)
    if setclipboard then setclipboard(text) end
    setStatus(#lines > 0 and "struktur zone di-copy" or "zone ga ketemu")
end

---------------------------------------------------------------- gui
local function make(class, props, parent)
    local inst = Instance.new(class)
    for k, v in pairs(props) do inst[k] = v end
    inst.Parent = parent
    return inst
end
local function corner(parent, r) make("UICorner", { CornerRadius = UDim.new(0, r or 8) }, parent) end
local function fade(inst, props, t)
    TweenService:Create(inst, TweenInfo.new(t or 0.2, Enum.EasingStyle.Quint), props):Play()
end

local BG, CARD = Color3.fromRGB(19, 24, 22), Color3.fromRGB(32, 40, 36)
local ACCENT, TEXT = Color3.fromRGB(122, 214, 92), Color3.fromRGB(235, 242, 232)
local RED = Color3.fromRGB(226, 86, 74)

local gui = make("ScreenGui", { Name = "ChopFarm", ResetOnSpawn = false }, nil)
gui.Parent = (gethui and gethui()) or LocalPlayer:WaitForChild("PlayerGui")

local main = make("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(300, 0), BackgroundColor3 = BG, ClipsDescendants = true }, gui)
corner(main, 14)
local stroke = make("UIStroke", { Thickness = 2, Color = Color3.new(1, 1, 1) }, main)
local gradient = make("UIGradient", { Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, ACCENT),
    ColorSequenceKeypoint.new(0.5, Color3.fromRGB(150, 92, 52)),
    ColorSequenceKeypoint.new(1, ACCENT) }) }, stroke)
connect(RunService.RenderStepped, function(dt) gradient.Rotation = (gradient.Rotation + dt * 60) % 360 end)

local function label(parent, text, pos, size, textSize)
    return make("TextLabel", { BackgroundTransparency = 1, Text = text, Position = pos, Size = size,
        TextColor3 = TEXT, Font = Enum.Font.FredokaOne, TextSize = textSize or 13,
        TextXAlignment = Enum.TextXAlignment.Left }, parent)
end
local function button(parent, text, pos, size, color)
    local b = make("TextButton", { Text = text, Position = pos, Size = size, BackgroundColor3 = color or CARD,
        TextColor3 = TEXT, Font = Enum.Font.FredokaOne, TextSize = 13, AutoButtonColor = true }, parent)
    corner(b)
    return b
end

local header = make("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, Active = true }, main)
local dot = make("Frame", { Position = UDim2.fromOffset(14, 15), Size = UDim2.fromOffset(10, 10),
    BackgroundColor3 = RED }, header)
corner(dot, 5)
TweenService:Create(dot, TweenInfo.new(0.8, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
    { BackgroundTransparency = 0.7 }):Play()
label(header, "Lumber Farm", UDim2.fromOffset(32, 0), UDim2.new(1, -110, 1, 0), 18)
local minimize = button(header, "_", UDim2.new(1, -72, 0, 8), UDim2.fromOffset(28, 24))
local close = button(header, "X", UDim2.new(1, -38, 0, 8), UDim2.fromOffset(28, 24), RED)

local body = make("ScrollingFrame", { Position = UDim2.fromOffset(10, 44), Size = UDim2.new(1, -20, 1, -124),
    BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
    CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, main)
make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, body)

local order = 0
local function row(height)
    order = order + 1
    return make("Frame", { Size = UDim2.new(1, -6, 0, height), BackgroundTransparency = 1, LayoutOrder = order }, body)
end

local function stepper(title, key, step, minValue, maxValue)
    local r = row(30)
    local text = label(r, "", UDim2.new(), UDim2.new(1, -80, 1, 0))
    local function refresh() text.Text = title .. ": " .. Config[key] end
    local function change(delta)
        local top = type(maxValue) == "function" and maxValue() or maxValue
        Config[key] = math.clamp(Config[key] + delta, minValue, top)
        refresh()
    end
    button(r, "-", UDim2.new(1, -72, 0, 0), UDim2.fromOffset(34, 30)).Activated:Connect(function() change(-step) end)
    button(r, "+", UDim2.new(1, -34, 0, 0), UDim2.fromOffset(34, 30)).Activated:Connect(function() change(step) end)
    refresh()
end

local function highestZone()
    local zones = getZones()
    return zones[1] and zones[1].index or 1
end
Config.MaxZone = highestZone()
stepper("tween speed", "TweenSpeed", 10, 10, 300)
stepper("max zone", "MaxZone", 1, 1, highestZone)

label(row(20), "mutasi incaran", UDim2.new(), UDim2.fromScale(1, 1))
local grid = row(0)
grid.AutomaticSize = Enum.AutomaticSize.Y
make("UIGridLayout", { CellSize = UDim2.new(0.5, -4, 0, 28), CellPadding = UDim2.fromOffset(6, 6),
    SortOrder = Enum.SortOrder.LayoutOrder }, grid)
for i, mutation in ipairs(Mutations) do
    local chip = button(grid, mutation, UDim2.new(), UDim2.new())
    chip.LayoutOrder = i
    chip.Activated:Connect(function()
        local on = not Config.Selected[mutation]
        Config.Selected[mutation] = on or nil
        fade(chip, { BackgroundColor3 = on and ACCENT or CARD, TextColor3 = on and BG or TEXT })
    end)
end
button(row(30), "copy struktur zone (debug)", UDim2.new(), UDim2.fromScale(1, 1)).Activated:Connect(dumpZones)

local status = label(main, "siap", UDim2.new(0, 12, 1, -76), UDim2.new(1, -24, 0, 22), 12)
status.TextTruncate = Enum.TextTruncate.AtEnd
setStatus = function(text) status.Text = text end

local start = button(main, "MULAI", UDim2.new(0, 10, 1, -50), UDim2.new(1, -20, 0, 40), ACCENT)
start.TextSize = 17

local function setRunning(value)
    running = value
    runId = runId + 1
    start.Text = value and "STOP" or "MULAI"
    fade(start, { BackgroundColor3 = value and RED or ACCENT })
    dot.BackgroundColor3 = value and ACCENT or RED
    if value then
        task.spawn(farmLoop, runId)
    else
        if activeTween then activeTween:Cancel() end
        setStatus("berhenti")
    end
end
start.Activated:Connect(function() setRunning(not running) end)

local function fullHeight()
    local camera = workspace.CurrentCamera
    return math.min(420, camera.ViewportSize.Y - 30)
end
local minimized = false
minimize.Activated:Connect(function()
    minimized = not minimized
    body.Visible, status.Visible, start.Visible = not minimized, not minimized, not minimized
    fade(main, { Size = UDim2.fromOffset(300, minimized and 40 or fullHeight()) }, 0.3)
end)

local dragInput, dragStart, startPos
connect(header.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragInput, dragStart, startPos = input, input.Position, main.Position
    end
end)
connect(UserInputService.InputChanged, function(input)
    if dragInput and (input == dragInput or input.UserInputType == Enum.UserInputType.MouseMovement) then
        local d = input.Position - dragStart
        main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
    end
end)
connect(UserInputService.InputEnded, function(input)
    if input == dragInput or input.UserInputType == Enum.UserInputType.MouseButton1 then dragInput = nil end
end)

local function destroy()
    if not alive then return end
    setRunning(false)
    alive = false
    for _, c in ipairs(connections) do c:Disconnect() end
    gui:Destroy()
end
env.ChopFarmStop = destroy
close.Activated:Connect(destroy)

fade(main, { Size = UDim2.fromOffset(300, fullHeight()) }, 0.5)
