local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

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
    TrainGap = 3,         -- jarak di depan Bark, belum dikalibrasi
    GiantMin = 1000,      -- nilai attribute Giant untuk +1000% (info dari user)
}

local Mutations = { "Shiny", "Wet", "Bloom", "Electric", "Chocolate", "Gold", "Toxic",
    "Diamond", "Rainbow", "Volcanic", "Dark Matter", "Frozen", "Void", "Astral", "Nebula",
    "Divine", "+1000%", "Glitched" }

local alive, running, runId = true, false, 0
local Flags = { chop = false, chocolate = false, train = false }
local activeTween = nil
local connections = {}
local setStatus = function() end
local done = {} -- pohon yang gagal ditebang, dilewati sampai siklus berikutnya
local lastLog = nil
local function log(message)
    if message ~= lastLog then
        lastLog = message
        print("[AH] " .. message)
    end
end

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
    if Config.Selected["+1000%"] and Config.GiantMin and type(giant) == "number"
        and giant >= Config.GiantMin then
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
    return tree.Parent ~= nil and tree:GetAttribute("State") ~= "Felled"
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
-- nearest = true: paling deket dari semua zona, false: zona tertinggi dulu
local function findTarget(pick, nearest)
    local root = rootPart()
    if not root then return nil end
    local best, bestDist, bestMutation, bestZone = nil, math.huge, nil, nil
    for _, zone in ipairs(getZones()) do
        if zone.index <= Config.MaxZone then
            local folder = zone.inst:FindFirstChild("Trees")
            for _, tree in ipairs(folder and folder:GetChildren() or {}) do
                if isStanding(tree) and not done[tree:GetAttribute("TreeId") or tree] then
                    local mutation = pick(tree)
                    local dist = (tree:GetPivot().Position - root.Position).Magnitude
                    if mutation and dist < bestDist then
                        best, bestDist, bestMutation, bestZone = tree, dist, mutation, zone.index
                    end
                end
            end
            if best and not nearest then break end
        end
    end
    return best, bestMutation, bestZone
end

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
local function unequip()
    local _, hum = rootPart()
    if hum then hum:UnequipTools() end
end

local function trunkPosition(tree)
    local trunk = tree:FindFirstChild("TrunkBase")
    return trunk and trunk.Position or tree:GetPivot().Position, trunk
end

local function standPoint(tree, position, radius)
    local best, bestGap = nil, -1
    for step = 0, 15 do
        local angle = step * math.pi / 8
        local point = position + Vector3.new(math.cos(angle), 0, math.sin(angle)) * radius
        local gap = math.huge
        for _, other in ipairs(tree.Parent:GetChildren()) do
            if other ~= tree and isStanding(other) then
                local offset = (trunkPosition(other) - point) * Vector3.new(1, 0, 1)
                gap = math.min(gap, offset.Magnitude)
            end
        end
        if gap > bestGap then best, bestGap = point, gap end
    end
    return best
end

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

-- ayun terus sampai tumbang; nyerah kalau health ga berubah 15 detik
local function chop(tree, before, position, id, pick)
    local lastHealth, changedAt = tree:GetAttribute("Health"), os.clock()
    while active(id) do
        if not isStanding(tree) then return true end
        if not pick(tree) then return false end
        local tool = equipAxe()
        if not tool then
            setStatus("axe ga ketemu di backpack")
            return false
        end
        tool:Activate()
        task.wait(Config.SwingDelay)
        local health = tree:GetAttribute("Health")
        if health ~= lastHealth then
            lastHealth, changedAt = health, os.clock()
        elseif os.clock() - changedAt > 15 then
            setStatus("health pohon ga turun")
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

local function chocolateOnly(tree)
    local value = tree:GetAttribute("Mutation")
    if type(value) == "string" and string.find(normalize(value), "chocolate", 1, true) == 1 then
        return "Chocolate"
    end
    return nil
end

local function harvest(tree, mutation, zone, pick, collect, id)
    log("tebang " .. mutation .. " zone " .. zone)
    unequip()
    if not tree.Parent then return end
    local position, trunk = trunkPosition(tree)
    local stand = standPoint(tree, position, (tree:GetAttribute("TrunkRadius") or 2.4) + Config.ChopGap)
    local standY = trunk and trunk.Position.Y - trunk.Size.Y / 2 + 3 or Config.HomeCFrame.Position.Y
    stand = Vector3.new(stand.X, standY, stand.Z)
    setStatus("menuju " .. mutation .. " di zone " .. zone)
    if not tweenTo(CFrame.lookAt(stand, Vector3.new(position.X, stand.Y, position.Z)), id) then return end
    local before = snapshotFruits()
    setStatus("nebang " .. mutation)
    local felled = pick(tree) and chop(tree, before, position, id, pick)
    unequip()
    if felled and collect then
        local started = os.clock()
        while active(id) and #newFruits(before, position) == 0 and os.clock() - started < 3 do
            task.wait(0.2)
        end
        task.wait(0.5)
        for _, fruit in ipairs(newFruits(before, position)) do pickup(fruit, id) end
        tweenTo(Config.HomeCFrame, id)
        task.wait(1)
    end
    log("hasil zone " .. zone .. ": tumbang=" .. tostring(felled == true)
        .. " health=" .. tostring(tree:GetAttribute("Health")) .. " state=" .. tostring(tree:GetAttribute("State")))
    if not felled and active(id) then done[tree:GetAttribute("TreeId") or tree] = true end
end

-- plot yang tulisan Username-nya sama dengan nama player
local function myPlot()
    local plots = workspace:FindFirstChild("Plots")
    if not plots then return nil end
    local names = { [string.lower(LocalPlayer.Name)] = true, [string.lower(LocalPlayer.DisplayName)] = true }
    for _, plot in ipairs(plots:GetChildren()) do
        local billboard = plot:FindFirstChild("OwnerBillboard", true)
        local username = billboard and billboard:FindFirstChild("Username", true)
        if username and username:IsA("TextLabel") then
            local text = string.gsub(string.lower(username.ContentText), "[@%s]", "")
            if names[text] then return plot end
        end
    end
    return nil
end

-- posisi training disimpan, soalnya plot ikut ke-unload kalau karakter jauh
local trainSpot = nil

local function rememberTraining()
    local plot = myPlot()
    local training = plot and plot:FindFirstChild("Training", true)
    local bark = training and training:FindFirstChild("Bark", true)
    if not bark or not bark:IsA("BasePart") then return end
    -- sisi depan diambil ke arah Spawn plot (asumsi)
    local spawnPoint = plot:FindFirstChild("Spawn", true)
    local root = rootPart()
    local from = spawnPoint and spawnPoint:IsA("BasePart") and spawnPoint.Position
        or (not trainSpot and root and root.Position)
    if not from then return end
    local away = (from - bark.Position) * Vector3.new(1, 0, 1)
    away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
    local stand = bark.Position + away * (math.max(bark.Size.X, bark.Size.Y, bark.Size.Z) / 2 + Config.TrainGap)
    trainSpot = CFrame.lookAt(stand, Vector3.new(bark.Position.X, stand.Y, bark.Position.Z))
end

local function train(id)
    rememberTraining()
    -- belum pernah keliatan: balik ke koordinat dulu biar plot ke-load
    local goal = trainSpot or Config.HomeCFrame
    local root = rootPart()
    if root and (root.Position - goal.Position).Magnitude > 4 then
        tweenTo(goal, id)
    end
end

-- prioritas: auto chop, lalu chocolate, lalu training
-- streaming: zona jauh kosong sampai didatengin
local zoneCenters = {}
-- satu siklus: tiap zona dicek sekali, semua direset bareng
local checked, pending = {}, {}
local cycleStart = os.clock()
local RESET_SECONDS = 300 -- pohon reset tiap 5 menit

local function hasTrees(zone)
    local trees = zone:FindFirstChild("Trees")
    return trees ~= nil and #trees:GetChildren() > 0
end

local function resetCycle()
    table.clear(checked)
    table.clear(pending)
    table.clear(done)
    cycleStart = os.clock()
end

local function rememberZones()
    if os.clock() - cycleStart > RESET_SECONDS then resetCycle() end
    for _, zone in ipairs(getZones()) do
        local ground = zone.inst:FindFirstChild("Ground")
        if ground and ground:IsA("BasePart") then
            zoneCenters[zone.index] = ground.Position + Vector3.new(0, ground.Size.Y / 2 + 3, 0)
        end
        if hasTrees(zone.inst) then
            -- masih ada incaran yang belum dicoba: boleh didatengin lagi kalau ke-unload
            local chopLeft, chocoLeft = false, false
            for _, tree in ipairs(zone.inst.Trees:GetChildren()) do
                if isStanding(tree) and not done[tree:GetAttribute("TreeId") or tree] then
                    chopLeft = chopLeft or wantedMutation(tree) ~= nil
                    chocoLeft = chocoLeft or chocolateOnly(tree) ~= nil
                end
            end
            pending[zone.index] = { chop = chopLeft, chocolate = chocoLeft }
            checked[zone.index] = true
        end
    end
end

-- posisi zona yang belum pernah ke-load ditebak lurus dari 2 zona sebelumnya (asumsi)
local function zoneCenter(index)
    if zoneCenters[index] then return zoneCenters[index] end
    local last, prev
    for i = index - 1, 1, -1 do
        if zoneCenters[i] then
            if last then prev = i break end
            last = i
        end
    end
    if not prev then return nil end
    local step = (zoneCenters[last] - zoneCenters[prev]) / (last - prev)
    return zoneCenters[last] + step * (index - last)
end

-- datengin satu zona kosong, true kalau jalan
local function scout(id)
    rememberZones()
    local zones = getZones()
    for i = #zones, 1, -1 do
        local zone = zones[i]
        local left = pending[zone.index]
        if zone.index <= Config.MaxZone and not hasTrees(zone.inst)
            and (not checked[zone.index] or (left and ((Flags.chop and left.chop)
                or (Flags.chocolate and left.chocolate)))) then
            local center = zoneCenter(zone.index)
            if not center and not checked[0] then
                if tweenTo(Config.HomeCFrame, id) then
                    task.wait(3)
                    checked[0] = true
                    rememberZones()
                end
                return true
            end
            if center then
                log("cek zone " .. zone.index)
                if tweenTo(CFrame.new(center), id) then
                    local root = rootPart()
                    if root then
                        root.Anchored = true -- biar ga jatuh selama map loading
                        local started = os.clock()
                        while active(id) and not hasTrees(zone.inst) and os.clock() - started < 4 do
                            task.wait(0.2)
                        end
                        task.wait(0.5)
                        root.Anchored = false
                    end
                    rememberZones()
                end
                if active(id) then
                    checked[zone.index] = true
                    if not hasTrees(zone.inst) then pending[zone.index] = nil end
                end
                return true
            end
        end
    end
    return false
end

local function farmStep(id)
    if not rootPart() then return end
    rememberTraining()
    rememberZones()
    local chop = Flags.chop and next(Config.Selected) ~= nil
    local choco = Flags.chocolate
    if chop or choco then
        local function pick(tree)
            return (chop and wantedMutation(tree)) or (choco and chocolateOnly(tree)) or nil
        end
        local tree, mutation, zone = findTarget(pick, chop and choco)
        if tree then
            -- buah cuma diambil kalau pohonnya incaran Auto Chop
            local collect = chop and wantedMutation(tree) ~= nil
            return harvest(tree, mutation, zone, pick, collect, id)
        end
        if scout(id) then return end
    end
    if Flags.train then
        log("training, plot tersimpan=" .. tostring(trainSpot ~= nil))
        return train(id)
    end
    log("balik ke koordinat")
    local root = rootPart()
    if root and (root.Position - Config.HomeCFrame.Position).Magnitude > 6 then
        tweenTo(Config.HomeCFrame, id)
    end
end

local function farmLoop(id)
    while active(id) do
        local ok, err = pcall(farmStep, id)
        if not ok then
            warn("[Archeron Hub] " .. tostring(err))
            local root = rootPart()
            if root then root.Anchored = false end
        end
        task.wait(1)
    end
end

---------------------------------------------------------------- gui
local GAME_NAME = "Chop a Tree and Grow an Egg"
local HUB_NAME = "Archeron Hub"
local HUB_ICON = "" -- isi "rbxassetid://ID_GAMBAR"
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
local gui = make("ScreenGui", { Name = "ChopFarm", ResetOnSpawn = false, DisplayOrder = 999,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling }, holder)

local viewport = workspace.CurrentCamera.ViewportSize
local fit = math.min(1, (viewport.X - 40) / W, (viewport.Y - 40) / H)

local main = make("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(W, H), BackgroundColor3 = Color3.new(1, 1, 1), Active = true,
    ClipsDescendants = true }, gui)
make("UIGradient", { Rotation = 35, Color = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(18, 42, 96)),
    ColorSequenceKeypoint.new(0.45, BG),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(10, 26, 64)) }) }, main)
for i = 1, 10 do
    local size = 3 + i % 4 * 2
    local bubble = make("Frame", { Size = UDim2.fromOffset(size, size), Position = UDim2.new(i / 11, 0, 1, 10),
        BackgroundColor3 = ACCENT, BackgroundTransparency = 0.45, BorderSizePixel = 0 }, main)
    corner(bubble, 8)
    TweenService:Create(bubble, TweenInfo.new(5 + i % 5, Enum.EasingStyle.Linear, Enum.EasingDirection.Out, -1,
        false, i * 0.4), { Position = UDim2.new(i / 11, 30, 0, -10) }):Play()
end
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
local icon = make("ImageLabel", { Position = UDim2.fromOffset(12, 7), Size = UDim2.fromOffset(36, 36),
    BackgroundColor3 = ACCENT, Image = HUB_ICON }, header)
corner(icon, 10)
label(header, GAME_NAME, UDim2.fromOffset(58, 8), UDim2.new(1, -110, 0, 18), 14)
label(header, HUB_NAME, UDim2.fromOffset(58, 27), UDim2.new(1, -110, 0, 14), 11, Color3.fromRGB(90, 200, 255))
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
    tabs[name] = button(side, name, UDim2.fromOffset(8, 8 + (index - 1) * 42), UDim2.new(1, -16, 0, 34))
    tabs[name].Activated:Connect(function() showPage(name) end)
    return pages[name]
end
local mainPage, eventPage, settingsPage = addPage("Main", 1), addPage("Event", 2), addPage("Settings", 3)

-- halaman main
local function highestZone()
    local zones = getZones()
    return math.max(28, zones[1] and zones[1].index or 1)
end

local function input(parent, placeholder, text, pos, size)
    local box = make("TextBox", { PlaceholderText = placeholder, Text = text, Position = pos, Size = size,
        BackgroundColor3 = CARD, TextColor3 = TEXT, PlaceholderColor3 = MUTED, Font = Enum.Font.GothamBold,
        TextSize = 12, ClearTextOnFocus = false }, parent)
    corner(box)
    make("UIStroke", { Color = ACCENT, Transparency = 0.5, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, box)
    return box
end

local dropdown = button(mainPage, "Pilih mutasi (0)  v", UDim2.new(), UDim2.new(1, 0, 0, 34))
local zoneLabel = label(mainPage, "Max zone (1 - " .. highestZone() .. ")", UDim2.fromOffset(4, 40), UDim2.new(1, -90, 0, 34))
local zoneBox = input(mainPage, "28", tostring(Config.MaxZone), UDim2.new(1, -80, 0, 40), UDim2.fromOffset(80, 34))
connect(zoneBox.FocusLost, function()
    local n = tonumber(zoneBox.Text)
    if n then Config.MaxZone = math.clamp(math.floor(n), 1, highestZone()) end
    zoneBox.Text = tostring(Config.MaxZone)
end)
local function makeToggle(page, text, y)
    local row = make("TextButton", { Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(0, y),
        Size = UDim2.new(1, 0, 0, 36), BackgroundColor3 = SIDE }, page)
    corner(row, 10)
    label(row, text, UDim2.fromOffset(12, 0), UDim2.new(1, -80, 1, 0), 13)
    local track = make("Frame", { Position = UDim2.new(1, -58, 0.5, -11), Size = UDim2.fromOffset(46, 22),
        BackgroundColor3 = CARD }, row)
    corner(track, 11)
    local knob = make("Frame", { Position = UDim2.fromOffset(3, 3), Size = UDim2.fromOffset(16, 16),
        BackgroundColor3 = TEXT }, track)
    corner(knob, 8)
    local function show(value)
        fade(track, { BackgroundColor3 = value and ACCENT or CARD })
        fade(knob, { Position = UDim2.fromOffset(value and 27 or 3, 3) })
    end
    return row, show
end
local row, showChop = makeToggle(mainPage, "Auto Chop", 80)
local trainRow, showTrain = makeToggle(mainPage, "Auto Training", 120)
local chocoRow, showChoco = makeToggle(eventPage, "Auto Chocolate (Not pickup)", 0)

local panel = make("Frame", { Position = UDim2.fromOffset(0, 40), Size = UDim2.new(1, 0, 1, -40),
    BackgroundTransparency = 1, Visible = false, ZIndex = 5 }, mainPage)
local search = input(panel, "cari mutasi...", "", UDim2.new(), UDim2.new(1, 0, 0, 30))
local list = make("ScrollingFrame", { Position = UDim2.fromOffset(0, 36), Size = UDim2.new(1, 0, 1, -36),
    BackgroundColor3 = SIDE, BorderSizePixel = 0, ScrollBarThickness = 4, ScrollBarImageColor3 = ACCENT,
    CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, panel)
make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, list)

local chips, count = {}, 0
for i, mutation in ipairs(Mutations) do
    local chip = button(list, mutation, UDim2.new(), UDim2.new(1, -8, 0, 28))
    chip.LayoutOrder = i
    chips[mutation] = chip
    chip.Activated:Connect(function()
        local on = not Config.Selected[mutation]
        Config.Selected[mutation] = on or nil
        resetCycle()
        count = count + (on and 1 or -1)
        dropdown.Text = "Pilih mutasi (" .. count .. ")  " .. (panel.Visible and "^" or "v")
        fade(chip, { BackgroundColor3 = on and ACCENT or CARD })
    end)
end
connect(search:GetPropertyChangedSignal("Text"), function()
    local query = string.lower(search.Text)
    for name, chip in pairs(chips) do
        chip.Visible = string.find(string.lower(name), query, 1, true) ~= nil
    end
    list.CanvasPosition = Vector2.zero
end)
dropdown.Activated:Connect(function()
    local show = not panel.Visible
    panel.Visible = show
    for _, item in ipairs({ zoneLabel, zoneBox, row, trainRow }) do
        item.Visible = not show
    end
    dropdown.Text = "Pilih mutasi (" .. count .. ")  " .. (show and "^" or "v")
end)

-- halaman settings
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
local function restart()
    runId = runId + 1
    running = alive and (Flags.chop or Flags.chocolate or Flags.train)
    if activeTween then activeTween:Cancel() end
    if running then task.spawn(farmLoop, runId) else setStatus("") end
end
local function bind(toggleRow, show, key)
    toggleRow.Activated:Connect(function()
        Flags[key] = not Flags[key]
        show(Flags[key])
        restart()
    end)
end
bind(row, showChop, "chop")
bind(trainRow, showTrain, "train")
bind(chocoRow, showChoco, "chocolate")

-- tombol buka tutup
local toggle = button(gui, "AH", UDim2.new(0, 16, 0.3, 0), UDim2.fromOffset(46, 46), BG)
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
    alive = false
    restart()
    for _, c in ipairs(connections) do c:Disconnect() end
    gui:Destroy()
end
env.ChopFarmStop = destroy
showPage("Main")
setOpen(true)
