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
    ChopGap = 3,          -- jarak dari batang, belum dikalibrasi
    SwingDelay = 0.25,
    ChopTimeout = 60,
    FruitRadius = 35,     -- belum dikalibrasi
    AxeKeyword = "axe",
    Selected = {},
}

local Mutations = { "Shiny", "Wet", "Bloom", "Electric", "Chocolate", "Gold", "Toxic",
    "Diamond", "Rainbow", "Volcanic", "Dark Matter", "Frozen", "Void", "Astral", 
    "Nebula", "Divine", "+1000%", "Glitched" }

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
local function normalize(text)
    return (string.gsub(string.lower(text), "[%s_%-]", ""))
end

-- atribut pohon: Mutation (string), Giant (angka, 0 = biasa)
local function wantedMutation(tree)
    local giant = tree:GetAttribute("Giant")
    if Config.Selected["+1000%"] and type(giant) == "number" and giant > 0 then
        return "+1000%"
    end
    local value = tree:GetAttribute("Mutation")
    if type(value) ~= "string" then return nil end
    value = normalize(value)
    for _, mutation in ipairs(Mutations) do
        -- prefix, supaya "Gold" juga cocok dengan "Golden"
        if Config.Selected[mutation] and string.find(value, normalize(mutation), 1, true) == 1 then
            return mutation
        end
    end
    return nil
end

local function isStanding(tree)
    local health = tree:GetAttribute("Health")
    return tree.Parent ~= nil and tree:GetAttribute("State") == "Standing"
        and type(health) == "number" and health > 0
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
            local folder = zone.inst:FindFirstChild("Trees")
            if folder then trees = folder:GetChildren() end
            for _, tree in ipairs(trees) do
                if (skipped[tree] or 0) < os.clock() and isStanding(tree) then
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

local function chop(tree, before, position, id)
    local started = os.clock()
    local startHealth = tree:GetAttribute("Health")
    while active(id) and os.clock() - started < Config.ChopTimeout do
        if not isStanding(tree) or #newFruits(before, position) > 0 then return true end
        local tool = equipAxe()
        if not tool then
            setStatus("axe ga ketemu di backpack")
            return false
        end
        tool:Activate()
        if mouse2click and (not isrbxactive or isrbxactive()) then pcall(mouse2click) end
        task.wait(Config.SwingDelay)
        if os.clock() - started > 8 and tree:GetAttribute("Health") == startHealth then
            setStatus("health pohon ga turun, cek swing / jarak")
            task.wait(2)
            return false
        end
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
                local trunk = tree:FindFirstChild("TrunkBase")
                local position = trunk and trunk.Position or tree:GetPivot().Position
                local root = rootPart()
                local away = root and (root.Position - position) * Vector3.new(1, 0, 1) or Vector3.zero
                away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
                local stand = position + away * ((tree:GetAttribute("TrunkRadius") or 2.4) + Config.ChopGap)
                local standY = trunk and trunk.Position.Y - trunk.Size.Y / 2 + 3 or Config.HomeCFrame.Position.Y
                stand = Vector3.new(stand.X, standY, stand.Z)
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
local GAME_NAME = "Chop a Tree and Grow an Egg"
local HUB_NAME = "KRIT Hub"
local W, H = 480, 280

local BG, SIDE = Color3.fromRGB(8, 10, 16), Color3.fromRGB(13, 17, 28)
local CARD, ACCENT = Color3.fromRGB(21, 28, 46), Color3.fromRGB(40, 130, 255)
local TEXT, MUTED = Color3.fromRGB(232, 240, 255), Color3.fromRGB(125, 145, 185)
local RED = Color3.fromRGB(230, 70, 90)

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

local holder = (gethui and gethui()) or LocalPlayer:WaitForChild("PlayerGui")
-- buang gui lama yang ketinggalan
for _, old in ipairs(holder:GetChildren()) do
    if old.Name == "ChopFarm" then old:Destroy() end
end
local gui = make("ScreenGui", { Name = "ChopFarm", ResetOnSpawn = false, DisplayOrder = 999 }, holder)

local viewport = workspace.CurrentCamera.ViewportSize
local fit = math.min(1, (viewport.X - 40) / W, (viewport.Y - 40) / H)

local main = make("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(W, H), BackgroundColor3 = BG, Active = true }, gui)
corner(main, 16)
local scale = make("UIScale", { Scale = 0 }, main)
local stroke = make("UIStroke", { Thickness = 2, Color = Color3.new(1, 1, 1) }, main)
local gradient = make("UIGradient", { Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, ACCENT),
    ColorSequenceKeypoint.new(0.5, Color3.fromRGB(10, 24, 60)),
    ColorSequenceKeypoint.new(1, ACCENT) }) }, stroke)
connect(RunService.RenderStepped, function(dt) gradient.Rotation = (gradient.Rotation + dt * 60) % 360 end)

local function label(parent, text, pos, size, textSize, color)
    return make("TextLabel", { BackgroundTransparency = 1, Text = text, Position = pos, Size = size,
        TextColor3 = color or TEXT, Font = Enum.Font.GothamBold, TextSize = textSize or 12,
        TextXAlignment = Enum.TextXAlignment.Left }, parent)
end
local function button(parent, text, pos, size, color)
    local b = make("TextButton", { Text = text, Position = pos, Size = size, BackgroundColor3 = color or CARD,
        TextColor3 = TEXT, Font = Enum.Font.GothamBold, TextSize = 12 }, parent)
    corner(b)
    return b
end

local header = make("Frame", { Size = UDim2.new(1, 0, 0, 48), BackgroundTransparency = 1, Active = true }, main)
label(header, GAME_NAME, UDim2.fromOffset(16, 8), UDim2.new(1, -70, 0, 18), 15)
label(header, HUB_NAME, UDim2.fromOffset(16, 27), UDim2.new(1, -70, 0, 14), 11, ACCENT)
local hide = button(header, "X", UDim2.new(1, -40, 0, 10), UDim2.fromOffset(28, 28))
make("Frame", { Position = UDim2.fromOffset(12, 48), Size = UDim2.new(1, -24, 0, 1),
    BackgroundColor3 = CARD, BorderSizePixel = 0 }, main)

local side = make("Frame", { Position = UDim2.fromOffset(10, 58), Size = UDim2.new(0, 104, 1, -68),
    BackgroundColor3 = SIDE }, main)
corner(side, 12)
local content = make("Frame", { Position = UDim2.fromOffset(124, 58), Size = UDim2.new(1, -134, 1, -68),
    BackgroundTransparency = 1 }, main)

local pages, tabs = {}, {}
local function showPage(name)
    for n, page in pairs(pages) do
        page.Visible = n == name
        fade(tabs[n], { BackgroundColor3 = n == name and ACCENT or CARD })
    end
    pages[name].Position = UDim2.fromOffset(14, 0)
    fade(pages[name], { Position = UDim2.new() }, 0.25)
end
local function addPage(name, index)
    pages[name] = make("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false }, content)
    -- kategori ditaruh di tengah sidebar
    tabs[name] = button(side, name, UDim2.new(0, 8, 0.5, -38 + (index - 1) * 42), UDim2.new(1, -16, 0, 34))
    tabs[name].Activated:Connect(function() showPage(name) end)
    return pages[name]
end
local mainPage, settingsPage = addPage("Main", 1), addPage("Settings", 2)

-- halaman main
local start = button(mainPage, "MULAI", UDim2.new(), UDim2.new(0, 100, 0, 34), ACCENT)
local status = label(mainPage, "siap", UDim2.fromOffset(110, 0), UDim2.new(1, -110, 0, 34), 11, MUTED)
status.TextWrapped = true
setStatus = function(text) status.Text = text end

local grid = make("ScrollingFrame", { Position = UDim2.fromOffset(0, 44), Size = UDim2.new(1, 0, 1, -44),
    BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = ACCENT,
    CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, mainPage)
make("UIGridLayout", { CellSize = UDim2.new(0.333, -6, 0, 30), CellPadding = UDim2.fromOffset(6, 6),
    SortOrder = Enum.SortOrder.LayoutOrder }, grid)
for i, mutation in ipairs(Mutations) do
    local chip = button(grid, mutation, UDim2.new(), UDim2.new())
    chip.LayoutOrder = i
    chip.Activated:Connect(function()
        local on = not Config.Selected[mutation]
        Config.Selected[mutation] = on or nil
        fade(chip, { BackgroundColor3 = on and ACCENT or CARD })
    end)
end

-- halaman settings
local function highestZone()
    local zones = getZones()
    return zones[1] and zones[1].index or 1
end
Config.MaxZone = highestZone()

local function stepper(y, title, key, step, minValue, maxValue)
    local card = make("Frame", { Position = UDim2.fromOffset(0, y), Size = UDim2.new(1, 0, 0, 40),
        BackgroundColor3 = SIDE }, settingsPage)
    corner(card, 10)
    local text = label(card, "", UDim2.fromOffset(12, 0), UDim2.new(1, -100, 1, 0))
    local function refresh() text.Text = title .. ": " .. Config[key] end
    local function change(delta)
        local top = type(maxValue) == "function" and maxValue() or maxValue
        Config[key] = math.clamp(Config[key] + delta, minValue, top)
        refresh()
    end
    button(card, "-", UDim2.new(1, -78, 0, 5), UDim2.fromOffset(32, 30)).Activated:Connect(function() change(-step) end)
    button(card, "+", UDim2.new(1, -40, 0, 5), UDim2.fromOffset(32, 30)).Activated:Connect(function() change(step) end)
    refresh()
end
stepper(0, "Tween speed", "TweenSpeed", 10, 10, 300)
stepper(48, "Max zone", "MaxZone", 1, 1, highestZone)
button(settingsPage, "Copy struktur zone (debug)", UDim2.fromOffset(0, 96), UDim2.new(1, 0, 0, 34)).Activated:Connect(dumpZones)
local unload = button(settingsPage, "Unload script", UDim2.fromOffset(0, 138), UDim2.new(1, 0, 0, 34), RED)

local function setRunning(value)
    running = value
    runId = runId + 1
    start.Text = value and "STOP" or "MULAI"
    fade(start, { BackgroundColor3 = value and RED or ACCENT })
    if value then
        task.spawn(farmLoop, runId)
    else
        if activeTween then activeTween:Cancel() end
        setStatus("berhenti")
    end
end
start.Activated:Connect(function() setRunning(not running) end)

-- tombol buka tutup
local toggle = button(gui, "KH", UDim2.new(0, 16, 0.3, 0), UDim2.fromOffset(46, 46), BG)
toggle.TextSize = 16
toggle.TextColor3 = ACCENT
toggle:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(0, 14)
make("UIStroke", { Thickness = 2, Color = ACCENT, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, toggle)

local open = true
local function setOpen(value)
    open = value
    if value then main.Visible = true end
    fade(scale, { Scale = value and fit or 0 }, 0.3)
    if not value then
        task.delay(0.3, function()
            if not open then main.Visible = false end
        end)
    end
end

local function isPress(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end
local dragging, moved = nil, false
local function draggable(handle, target)
    connect(handle.InputBegan, function(input)
        if isPress(input) then
            dragging = { input = input, target = target, from = input.Position, pos = target.Position }
            moved = false
        end
    end)
end
draggable(header, main)
draggable(toggle, toggle)
connect(UserInputService.InputChanged, function(input)
    if not dragging then return end
    if input ~= dragging.input and input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
    local d = input.Position - dragging.from
    if d.Magnitude > 6 then moved = true end
    local p = dragging.pos
    dragging.target.Position = UDim2.new(p.X.Scale, p.X.Offset + d.X, p.Y.Scale, p.Y.Offset + d.Y)
end)
connect(UserInputService.InputEnded, function(input)
    if isPress(input) then dragging = nil end
end)

toggle.Activated:Connect(function()
    if not moved then setOpen(not open) end
end)
hide.Activated:Connect(function() setOpen(false) end)

local function destroy()
    if not alive then return end
    setRunning(false)
    alive = false
    for _, c in ipairs(connections) do c:Disconnect() end
    gui:Destroy()
end
env.ChopFarmStop = destroy
unload.Activated:Connect(destroy)

showPage("Main")
setOpen(true)
