-- forsaken_menu.lua
-- Client-side Luau for an executor. Not run against the game.
-- Flow: key screen with floating star particles -> tabbed menu (INSERT toggles it).

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local localPlayer = Players.LocalPlayer

local CONFIG = {
    accessKey = "iplaycwalldaylong", -- compared case-insensitively
    toggleKey = Enum.KeyCode.Insert,
    particleCount = 45,

    -- FILL: exact Instance name of a generator in Workspace (find it with Dex)
    generatorName = nil,
    -- FILL: name of the ProximityPrompt inside it (nil = any ProximityPrompt under it)
    generatorPromptName = nil,

    -- FILL (optional): stamina ModuleScript path relative to ReplicatedStorage, e.g. "A.B.C".
    -- HYPOTHESIS: unknown for this game. With nil, the fallback scan pins any numeric
    -- attribute / NumberValue / IntValue named "*stamina*" on your Player and Character.
    staminaModulePath = nil,
    staminaField = "Stamina",
    staminaMaxField = "MaxStamina",

    aimFov = 150,         -- pixels, uncalibrated
    aimSmoothing = 0.25,  -- 0..1, higher snaps faster, uncalibrated
    walkSpeed = 24,       -- uncalibrated; the game may override it
    teamCheck = true,
}

local THEME = {
    bg = Color3.fromRGB(22, 22, 28),
    bar = Color3.fromRGB(28, 28, 36),
    row = Color3.fromRGB(34, 34, 44),
    stroke = Color3.fromRGB(60, 60, 78),
    text = Color3.fromRGB(232, 232, 240),
    sub = Color3.fromRGB(150, 150, 170),
    accent = Color3.fromRGB(99, 102, 241),
    on = Color3.fromRGB(52, 211, 153),
    off = Color3.fromRGB(70, 70, 88),
    bad = Color3.fromRGB(239, 68, 68),
    warn = Color3.fromRGB(250, 204, 21),
}

local state = { aimbot = false, speed = false, stamina = false, autoGen = false }
local connections = {}
local menuGui = nil
local defaultSpeed = 16

local function track(conn)
    table.insert(connections, conn)
    return conn
end

-- ===== ui helpers =====

local function create(class, props, children)
    local inst = Instance.new(class)
    local parent = nil
    for k, v in pairs(props or {}) do
        if k == "Parent" then
            parent = v
        else
            inst[k] = v
        end
    end
    for _, child in ipairs(children or {}) do
        child.Parent = inst
    end
    if parent then inst.Parent = parent end
    return inst
end

local function rounded(radius)
    return create("UICorner", { CornerRadius = UDim.new(0, radius) })
end

local function label(props)
    props.BackgroundTransparency = 1
    props.Font = props.Font or Enum.Font.Gotham
    props.TextColor3 = props.TextColor3 or THEME.text
    props.TextSize = props.TextSize or 14
    return create("TextLabel", props)
end

local function nextOrder(container)
    local n = (container:GetAttribute("n") or 0) + 1
    container:SetAttribute("n", n)
    return n
end

local function newScreenGui(name)
    local g = create("ScreenGui", {
        Name = name,
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 999,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    })
    g.Parent = localPlayer:WaitForChild("PlayerGui")
    return g
end

-- ===== particles =====

local function startParticles(parent, count)
    local layer = create("Frame", {
        Name = "Particles",
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Parent = parent,
    })
    local rng = Random.new()
    local stars = {}
    for i = 1, count do
        local size = rng:NextInteger(2, 6)
        local base = rng:NextNumber(0.2, 0.7)
        local dot = create("Frame", {
            Size = UDim2.fromOffset(size, size),
            AnchorPoint = Vector2.new(0.5, 0.5),
            BackgroundColor3 = Color3.fromRGB(235, 240, 255),
            BackgroundTransparency = base,
            BorderSizePixel = 0,
            Parent = layer,
        }, { create("UICorner", { CornerRadius = UDim.new(1, 0) }) })
        stars[i] = {
            inst = dot,
            x = rng:NextNumber(),
            y = rng:NextNumber(),
            vx = rng:NextNumber(-0.01, 0.01),
            vy = rng:NextNumber(-0.02, -0.004),
            phase = rng:NextNumber(0, 6.28),
            twinkle = rng:NextNumber(0.5, 1.5),
            base = base,
        }
        dot.Position = UDim2.fromScale(stars[i].x, stars[i].y)
    end

    local t = 0
    local conn = RunService.RenderStepped:Connect(function(dt)
        t += dt
        for _, s in ipairs(stars) do
            s.x += s.vx * dt
            s.y += s.vy * dt
            if s.x < -0.02 then s.x = 1.02 elseif s.x > 1.02 then s.x = -0.02 end
            if s.y < -0.02 then s.y = 1.02 elseif s.y > 1.02 then s.y = -0.02 end
            s.inst.Position = UDim2.fromScale(s.x, s.y)
            s.inst.BackgroundTransparency =
                math.clamp(s.base + math.sin(t * s.twinkle + s.phase) * 0.2, 0, 1)
        end
    end)
    return layer, conn
end

-- ===== game helpers =====

local function getHumanoid()
    local char = localPlayer.Character
    return char and char:FindFirstChildOfClass("Humanoid")
end

local function restoreSpeed()
    local hum = getHumanoid()
    if hum then hum.WalkSpeed = defaultSpeed end
end

-- aimbot

local function isValidTarget(player)
    if player == localPlayer then return false end
    if CONFIG.teamCheck and player.Team ~= nil and player.Team == localPlayer.Team then
        return false
    end
    local char = player.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local head = char and char:FindFirstChild("Head")
    return hum ~= nil and hum.Health > 0 and head ~= nil
end

local function getClosestTarget(camera)
    local mouse = UserInputService:GetMouseLocation()
    local best, bestDist = nil, CONFIG.aimFov
    for _, player in ipairs(Players:GetPlayers()) do
        if isValidTarget(player) then
            local head = player.Character.Head
            local screenPos, onScreen = camera:WorldToViewportPoint(head.Position)
            if onScreen then
                local dist = (Vector2.new(screenPos.X, screenPos.Y) - mouse).Magnitude
                if dist < bestDist then
                    best, bestDist = head, dist
                end
            end
        end
    end
    return best
end

local function aimStep()
    if not state.aimbot then return end
    if not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then return end
    local camera = Workspace.CurrentCamera
    if not camera then return end
    local target = getClosestTarget(camera)
    if not target then return end
    local goal = CFrame.lookAt(camera.CFrame.Position, target.Position)
    camera.CFrame = camera.CFrame:Lerp(goal, CONFIG.aimSmoothing)
end

-- speed

local function speedStep()
    if not state.speed then return end
    local hum = getHumanoid()
    if hum then hum.WalkSpeed = CONFIG.walkSpeed end
end

-- infinite stamina

local staminaState = {
    module = nil,
    values = {},
    peaks = setmetatable({}, { __mode = "k" }),
    lastScan = 0,
    enabledAt = 0,
    foundAny = false,
    reported = {},
    warned = false,
}

local function nameHas(name, needle)
    return string.find(string.lower(name), needle, 1, true) ~= nil
end

local function resolvePath(root, path)
    local node = root
    for segment in string.gmatch(path, "[^%.]+") do
        node = node and node:FindFirstChild(segment)
    end
    return node
end

local function reportOnce(key)
    if not staminaState.reported[key] then
        staminaState.reported[key] = true
        print("[menu] stamina pinned: " .. key)
    end
end

local function pinModule()
    if CONFIG.staminaModulePath == nil then return false end
    if staminaState.module == nil then
        local inst = resolvePath(ReplicatedStorage, CONFIG.staminaModulePath)
        if not (inst and inst:IsA("ModuleScript")) then return false end
        local ok, result = pcall(require, inst)
        if not ok or type(result) ~= "table" then return false end
        staminaState.module = result
    end
    local mod = staminaState.module
    local max = mod[CONFIG.staminaMaxField]
    if type(max) == "number" and max == max then
        mod[CONFIG.staminaField] = max
        reportOnce("module " .. CONFIG.staminaModulePath)
        return true
    end
    return false
end

local function peakFor(inst, key, current)
    local perInst = staminaState.peaks[inst]
    if perInst == nil then
        perInst = {}
        staminaState.peaks[inst] = perInst
    end
    local peak = math.max(perInst[key] or current, current)
    perInst[key] = peak
    return peak
end

local function pinAttributes(inst)
    local attrs = inst:GetAttributes()
    local maxVal = nil
    for name, v in pairs(attrs) do
        if type(v) == "number" and nameHas(name, "stamina") and nameHas(name, "max") then
            maxVal = math.max(maxVal or v, v)
        end
    end
    local found = false
    for name, v in pairs(attrs) do
        if type(v) == "number" and v == v and nameHas(name, "stamina") and not nameHas(name, "max") then
            found = true
            local target = maxVal or peakFor(inst, name, v)
            if v < target then
                inst:SetAttribute(name, target)
                reportOnce(inst:GetFullName() .. " [attribute " .. name .. "]")
            end
        end
    end
    return found
end

local function rescanStaminaValues()
    local found = {}
    local roots = { localPlayer }
    if localPlayer.Character then table.insert(roots, localPlayer.Character) end
    for _, root in ipairs(roots) do
        for _, inst in ipairs(root:GetDescendants()) do
            if (inst:IsA("NumberValue") or inst:IsA("IntValue"))
                and nameHas(inst.Name, "stamina") and not nameHas(inst.Name, "max") then
                table.insert(found, inst)
            end
        end
    end
    staminaState.values = found
end

local function staminaStep()
    if not state.stamina then return end
    local found = pinModule()

    local now = os.clock()
    if now - staminaState.lastScan > 2 then
        staminaState.lastScan = now
        rescanStaminaValues()
    end

    for _, v in ipairs(staminaState.values) do
        if v.Parent ~= nil then
            found = true
            local target = peakFor(v, "Value", v.Value)
            if v.Value < target then
                v.Value = target
                reportOnce(v:GetFullName())
            end
        end
    end

    if pinAttributes(localPlayer) then found = true end
    if localPlayer.Character and pinAttributes(localPlayer.Character) then found = true end

    if found then
        staminaState.foundAny = true
    elseif not staminaState.foundAny and not staminaState.warned
        and now - staminaState.enabledAt > 5 then
        staminaState.warned = true
        warn("[menu] infinite stamina: no stamina value found on Player/Character. "
            .. "Find the stamina ModuleScript or value with Dex and set CONFIG.staminaModulePath.")
    end
end

-- auto generator

local function findGeneratorPrompts()
    local prompts = {}
    if CONFIG.generatorName == nil then return prompts end
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst.Name == CONFIG.generatorName then
            for _, d in ipairs(inst:GetDescendants()) do
                if d:IsA("ProximityPrompt")
                    and (CONFIG.generatorPromptName == nil or d.Name == CONFIG.generatorPromptName) then
                    table.insert(prompts, d)
                end
            end
        end
    end
    return prompts
end

local genAccumulator = 0
local function autoGenStep(dt)
    if not state.autoGen then return end
    genAccumulator += dt
    if genAccumulator < 0.5 then return end
    genAccumulator = 0

    if type(fireproximityprompt) ~= "function" then
        warn("[menu] fireproximityprompt is not provided by this executor, auto generator disabled")
        state.autoGen = false
        return
    end

    local char = localPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not root then return end

    for _, prompt in ipairs(findGeneratorPrompts()) do
        local part = prompt.Parent
        if part and part:IsA("BasePart")
            and (part.Position - root.Position).Magnitude <= prompt.MaxActivationDistance then
            pcall(fireproximityprompt, prompt)
        end
    end
end

-- ===== menu widgets =====

local function makeDraggable(handle, target)
    local dragging, dragStart, startPos = false, nil, nil
    track(handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = target.Position
        end
    end))
    track(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - dragStart
            target.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + d.X,
                startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end))
end

local function addToggle(page, text, initial, onChange)
    local row = create("Frame", {
        Size = UDim2.new(1, 0, 0, 38),
        BackgroundColor3 = THEME.row,
        BorderSizePixel = 0,
        LayoutOrder = nextOrder(page),
        Parent = page,
    }, { rounded(8) })
    label({
        Size = UDim2.new(1, -70, 1, 0),
        Position = UDim2.fromOffset(12, 0),
        Text = text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Parent = row,
    })
    local pill = create("Frame", {
        Size = UDim2.fromOffset(40, 20),
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, -12, 0.5, 0),
        BackgroundColor3 = THEME.off,
        BorderSizePixel = 0,
        Parent = row,
    }, { rounded(10) })
    local knob = create("Frame", {
        Size = UDim2.fromOffset(16, 16),
        Position = UDim2.fromOffset(2, 2),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BorderSizePixel = 0,
        Parent = pill,
    }, { rounded(8) })
    local click = create("TextButton", {
        Size = UDim2.fromScale(1, 1),
        BackgroundTransparency = 1,
        Text = "",
        Parent = row,
    })

    local on = initial
    local function render(animate)
        local info = TweenInfo.new(animate and 0.15 or 0)
        TweenService:Create(pill, info, { BackgroundColor3 = on and THEME.on or THEME.off }):Play()
        TweenService:Create(knob, info, {
            Position = on and UDim2.fromOffset(22, 2) or UDim2.fromOffset(2, 2),
        }):Play()
    end
    render(false)
    track(click.MouseButton1Click:Connect(function()
        on = not on
        render(true)
        onChange(on)
    end))
end

local function addSlider(page, text, min, max, initial, step, onChange)
    local row = create("Frame", {
        Size = UDim2.new(1, 0, 0, 52),
        BackgroundColor3 = THEME.row,
        BorderSizePixel = 0,
        LayoutOrder = nextOrder(page),
        Parent = page,
    }, { rounded(8) })
    label({
        Size = UDim2.new(0.6, 0, 0, 18),
        Position = UDim2.fromOffset(12, 6),
        Text = text,
        TextXAlignment = Enum.TextXAlignment.Left,
        Parent = row,
    })
    local valueLabel = label({
        Size = UDim2.new(0.4, -12, 0, 18),
        Position = UDim2.new(0.6, 0, 0, 6),
        TextColor3 = THEME.sub,
        TextXAlignment = Enum.TextXAlignment.Right,
        Parent = row,
    })
    local hit = create("Frame", {
        Size = UDim2.new(1, -24, 0, 22),
        Position = UDim2.fromOffset(12, 26),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Parent = row,
    })
    local bar = create("Frame", {
        Size = UDim2.new(1, 0, 0, 6),
        AnchorPoint = Vector2.new(0, 0.5),
        Position = UDim2.new(0, 0, 0.5, 0),
        BackgroundColor3 = THEME.off,
        BorderSizePixel = 0,
        Parent = hit,
    }, { rounded(3) })
    local fill = create("Frame", {
        Size = UDim2.fromScale(0, 1),
        BackgroundColor3 = THEME.accent,
        BorderSizePixel = 0,
        Parent = bar,
    }, { rounded(3) })

    local function render(v)
        fill.Size = UDim2.fromScale((v - min) / (max - min), 1)
        valueLabel.Text = string.format("%g", v)
    end
    render(initial)

    local function setFromX(x)
        local width = hit.AbsoluteSize.X
        if width <= 0 then return end
        local a = math.clamp((x - hit.AbsolutePosition.X) / width, 0, 1)
        local v = min + (max - min) * a
        v = math.clamp(math.floor(v / step + 0.5) * step, min, max)
        render(v)
        onChange(v)
    end

    local dragging = false
    track(hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            setFromX(input.Position.X)
        end
    end))
    track(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            setFromX(input.Position.X)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end))
end

local function addButton(page, text, color, onClick)
    local btn = create("TextButton", {
        Size = UDim2.new(1, 0, 0, 36),
        BackgroundColor3 = color,
        BorderSizePixel = 0,
        AutoButtonColor = true,
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        TextColor3 = Color3.new(1, 1, 1),
        Text = text,
        LayoutOrder = nextOrder(page),
        Parent = page,
    }, { rounded(8) })
    track(btn.MouseButton1Click:Connect(onClick))
end

local function addNote(page, text, color)
    label({
        Size = UDim2.new(1, 0, 0, 34),
        Text = text,
        TextColor3 = color or THEME.sub,
        TextSize = 12,
        TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        LayoutOrder = nextOrder(page),
        Parent = page,
    })
end

-- ===== main menu =====

local function unload()
    for _, c in ipairs(connections) do
        c:Disconnect()
    end
    table.clear(connections)
    restoreSpeed()
    if menuGui then
        menuGui:Destroy()
        menuGui = nil
    end
end

local function buildMenu()
    menuGui = newScreenGui("ForsakenMenu")

    local window = create("Frame", {
        Name = "Window",
        Size = UDim2.fromOffset(540, 340),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.fromScale(0.5, 0.5),
        BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        Parent = menuGui,
    }, { rounded(12), create("UIStroke", { Color = THEME.stroke, Thickness = 1 }) })

    local titleBar = create("Frame", {
        Size = UDim2.new(1, 0, 0, 36),
        BackgroundColor3 = THEME.bar,
        BorderSizePixel = 0,
        Parent = window,
    })
    label({
        Size = UDim2.new(1, 0, 1, 0),
        Text = "Forsaken Menu",
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        Parent = titleBar,
    })

    local dotColors = {
        Color3.fromRGB(255, 95, 86),
        Color3.fromRGB(255, 189, 46),
        Color3.fromRGB(39, 201, 63),
    }
    for i, color in ipairs(dotColors) do
        create("Frame", {
            Size = UDim2.fromOffset(11, 11),
            Position = UDim2.fromOffset(12 + (i - 1) * 18, 12),
            BackgroundColor3 = color,
            BorderSizePixel = 0,
            Parent = titleBar,
        }, { rounded(6) })
    end
    -- red dot unloads the menu
    local closeBtn = create("TextButton", {
        Size = UDim2.fromOffset(13, 13),
        Position = UDim2.fromOffset(11, 11),
        BackgroundTransparency = 1,
        Text = "",
        Parent = titleBar,
    })
    track(closeBtn.MouseButton1Click:Connect(unload))

    makeDraggable(titleBar, window)

    local sidebar = create("Frame", {
        Size = UDim2.new(0, 130, 1, -36),
        Position = UDim2.fromOffset(0, 36),
        BackgroundColor3 = THEME.bar,
        BorderSizePixel = 0,
        Parent = window,
    }, {
        create("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }),
        create("UIPadding", {
            PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8),
        }),
    })

    local contentArea = create("Frame", {
        Size = UDim2.new(1, -146, 1, -52),
        Position = UDim2.fromOffset(138, 44),
        BackgroundTransparency = 1,
        Parent = window,
    })

    local tabs = {}
    local function selectTab(name)
        for tabName, tab in pairs(tabs) do
            local active = tabName == name
            tab.page.Visible = active
            tab.button.BackgroundColor3 = active and THEME.accent or THEME.bar
            tab.button.TextColor3 = active and Color3.new(1, 1, 1) or THEME.sub
        end
    end

    local function addTab(name)
        local page = create("ScrollingFrame", {
            Size = UDim2.fromScale(1, 1),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ScrollBarThickness = 3,
            AutomaticCanvasSize = Enum.AutomaticSize.Y,
            CanvasSize = UDim2.new(0, 0, 0, 0),
            Visible = false,
            Parent = contentArea,
        }, {
            create("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }),
            create("UIPadding", { PaddingRight = UDim.new(0, 6) }),
        })
        local button = create("TextButton", {
            Size = UDim2.new(1, 0, 0, 30),
            BackgroundColor3 = THEME.bar,
            BorderSizePixel = 0,
            Font = Enum.Font.GothamMedium,
            TextSize = 13,
            TextColor3 = THEME.sub,
            Text = name,
            LayoutOrder = nextOrder(sidebar),
            Parent = sidebar,
        }, { rounded(6) })
        tabs[name] = { page = page, button = button }
        track(button.MouseButton1Click:Connect(function() selectTab(name) end))
        return page
    end

    local combat = addTab("Combat")
    addToggle(combat, "Aimbot (hold RMB)", false, function(on) state.aimbot = on end)
    addSlider(combat, "Aim FOV (px)", 20, 600, CONFIG.aimFov, 5, function(v) CONFIG.aimFov = v end)
    addSlider(combat, "Aim smoothing", 0.05, 1, CONFIG.aimSmoothing, 0.05, function(v) CONFIG.aimSmoothing = v end)
    addToggle(combat, "Team check", CONFIG.teamCheck, function(on) CONFIG.teamCheck = on end)

    local movement = addTab("Movement")
    addToggle(movement, "Speed", false, function(on)
        state.speed = on
        if not on then restoreSpeed() end
    end)
    addSlider(movement, "Walk speed", 16, 120, CONFIG.walkSpeed, 1, function(v) CONFIG.walkSpeed = v end)
    addToggle(movement, "Infinite stamina", false, function(on)
        state.stamina = on
        if on then
            staminaState.enabledAt = os.clock()
            staminaState.warned = false
            staminaState.lastScan = 0
        end
    end)
    addNote(movement,
        "Stamina pins any value named *stamina* on your Player/Character. "
        .. "If the game keeps stamina on the server, this will not stick.", THEME.warn)

    local misc = addTab("Misc")
    addToggle(misc, "Auto generator", false, function(on)
        state.autoGen = on
        if on and CONFIG.generatorName == nil then
            warn("[menu] CONFIG.generatorName is unset, auto generator has nothing to target")
        end
    end)
    addNote(misc,
        "Needs CONFIG.generatorName (and optionally generatorPromptName) filled in. "
        .. "Only fires the ProximityPrompt.", THEME.warn)

    local settings = addTab("Settings")
    addNote(settings, "INSERT shows or hides the menu. The red dot unloads it.")
    addButton(settings, "Unload", THEME.bad, unload)

    selectTab("Combat")

    track(UserInputService.InputBegan:Connect(function(input, processed)
        if not processed and input.KeyCode == CONFIG.toggleKey then
            window.Visible = not window.Visible
        end
    end))

    track(RunService.RenderStepped:Connect(aimStep))
    track(RunService.Heartbeat:Connect(speedStep))
    track(RunService.Heartbeat:Connect(staminaStep))
    track(RunService.Heartbeat:Connect(autoGenStep))
end

-- ===== key screen =====

local function shake(frame)
    task.spawn(function()
        local base = frame.Position
        for _, dx in ipairs({ 10, -10, 6, -6, 0 }) do
            frame.Position = base + UDim2.fromOffset(dx, 0)
            task.wait(0.04)
        end
    end)
end

local function showKeyScreen(onSuccess)
    local gui = newScreenGui("ForsakenKey")
    local backdrop = create("Frame", {
        Size = UDim2.fromScale(1, 1),
        BackgroundColor3 = Color3.fromRGB(5, 7, 15),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Parent = gui,
    })
    local _, particleConn = startParticles(backdrop, CONFIG.particleCount)
    TweenService:Create(backdrop, TweenInfo.new(0.5), { BackgroundTransparency = 0.1 }):Play()

    local card = create("Frame", {
        Size = UDim2.fromOffset(330, 250),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 24),
        BackgroundColor3 = THEME.bg,
        BorderSizePixel = 0,
        Parent = backdrop,
    }, { rounded(14), create("UIStroke", { Color = THEME.stroke, Thickness = 1 }) })

    local icon = create("Frame", {
        Size = UDim2.fromOffset(38, 38),
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 16),
        BackgroundColor3 = THEME.bar,
        BorderSizePixel = 0,
        Parent = card,
    }, { rounded(19), create("UIStroke", { Color = THEME.accent, Thickness = 1.5 }) })
    label({
        Size = UDim2.fromScale(1, 1),
        Text = "F",
        Font = Enum.Font.GothamBold,
        TextSize = 18,
        Parent = icon,
    })

    label({
        Size = UDim2.new(1, 0, 0, 20),
        Position = UDim2.fromOffset(0, 64),
        Text = "Access Key Required",
        Font = Enum.Font.GothamBold,
        TextSize = 16,
        Parent = card,
    })
    label({
        Size = UDim2.new(1, 0, 0, 16),
        Position = UDim2.fromOffset(0, 86),
        Text = "Enter your access key to continue",
        TextColor3 = THEME.sub,
        TextSize = 12,
        Parent = card,
    })

    local box = create("TextBox", {
        Size = UDim2.new(1, -40, 0, 34),
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 114),
        BackgroundColor3 = THEME.row,
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 13,
        TextColor3 = THEME.text,
        PlaceholderText = "Enter key here...",
        PlaceholderColor3 = THEME.sub,
        Text = "",
        ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left,
        Parent = card,
    }, {
        rounded(8),
        create("UIStroke", { Color = THEME.stroke, Thickness = 1 }),
        create("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }),
    })

    local status = label({
        Size = UDim2.new(1, 0, 0, 16),
        Position = UDim2.fromOffset(0, 152),
        Text = "",
        TextSize = 12,
        Parent = card,
    })

    local verifyBtn = create("TextButton", {
        Size = UDim2.new(1, -40, 0, 32),
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 174),
        BackgroundColor3 = THEME.accent,
        BorderSizePixel = 0,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = Color3.new(1, 1, 1),
        Text = "Verify Access Key",
        Parent = card,
    }, { rounded(8) })

    local closeBtn = create("TextButton", {
        Size = UDim2.new(1, -40, 0, 28),
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 212),
        BackgroundColor3 = THEME.row,
        BorderSizePixel = 0,
        Font = Enum.Font.Gotham,
        TextSize = 13,
        TextColor3 = THEME.sub,
        Text = "Close",
        Parent = card,
    }, { rounded(8) })

    TweenService:Create(card, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
        Position = UDim2.fromScale(0.5, 0.5),
    }):Play()

    local busy = false

    local function verify()
        if busy then return end
        local entered = string.match(box.Text, "^%s*(.-)%s*$")
        if string.lower(entered) == string.lower(CONFIG.accessKey) then
            busy = true
            status.Text = "Key accepted"
            status.TextColor3 = THEME.on
            TweenService:Create(backdrop, TweenInfo.new(0.3), { BackgroundTransparency = 1 }):Play()
            task.delay(0.35, function()
                particleConn:Disconnect()
                gui:Destroy()
                onSuccess()
            end)
        else
            status.Text = "Invalid key"
            status.TextColor3 = THEME.bad
            shake(card)
        end
    end

    verifyBtn.MouseButton1Click:Connect(verify)
    box.FocusLost:Connect(function(enterPressed)
        if enterPressed then verify() end
    end)
    closeBtn.MouseButton1Click:Connect(function()
        busy = true
        particleConn:Disconnect()
        gui:Destroy()
    end)
end

-- ===== start =====

local startHum = getHumanoid()
if startHum then defaultSpeed = startHum.WalkSpeed end

showKeyScreen(buildMenu)
