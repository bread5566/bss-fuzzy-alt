-- BSS Fuzzy Alt Auto-Progression (по гайду /home/bound/Desktop/bss/FUZZY_ALT_GUIDE.md)
-- Телепорт между полями/ульем/NPC + быстрый мувмент для сбора токенов на поле
-- Оценка аккаунта при старте + GUI со статусом и переключателем развития
-- Anti-AFK: left mouse click on Player.Idled + every 15 minutes

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = pcall(function() return game:GetService("VirtualInputManager") end)
    and game:GetService("VirtualInputManager") or nil

local player = Players.LocalPlayer

-- Only in Bee Swarm Simulator. A bot loaded while the client sat in the Roblox menu (during a
-- restart) kept running there next to the real one: it wrote "disconnected" into the heartbeat
-- the watchdog reads and zeros into the web panel, every few seconds, for as long as the
-- client lived.
local BSS_PLACE_ID = 1537690962
if game.PlaceId ~= BSS_PLACE_ID or not player then
    warn("[BSS] not in Bee Swarm Simulator (PlaceId " .. tostring(game.PlaceId) .. "), bot not started")
    return
end

-- Heartbeat for cordial-watchdog.sh: one line in bss_heartbeat_<UserId>.txt every 10 s, so the
-- watchdog can tell a live game from a dropped connection without running code in the client
-- (frequent external exec calls crashed the client inside the executor).
if writefile then
    _G.BSS_HeartbeatGen = (_G.BSS_HeartbeatGen or 0) + 1
    local gen = _G.BSS_HeartbeatGen -- a reloaded bot starts a new loop; the old one stops
    task.spawn(function()
        local file = "bss_heartbeat_" .. tostring(player.UserId) .. ".txt"
        local memFile = "bss_memory_" .. tostring(player.UserId) .. ".txt"
        local memLog, tick = {}, 0
        while _G.BSS_HeartbeatGen == gen and player.Parent and game.PlaceId == BSS_PLACE_ID do
            local status = "ingame"
            pcall(function()
                local nc = game:GetService("NetworkClient")
                local code = game:GetService("GuiService"):GetErrorCode()
                if code ~= Enum.ConnectionError.OK or not nc:FindFirstChildOfClass("ClientReplicator") then
                    status = "disconnected"
                end
            end)
            pcall(writefile, file, string.format("%d %s\n", os.time(), status))
            -- Memory journal, every 5 min, for finding a leak over a long session without exec:
            -- Lua heap in KB and the size of the folders the bot works with (last 288 = 24 h)
            tick += 1
            if tick % 30 == 1 then
                local function count(name)
                    local f = workspace:FindFirstChild(name)
                    return f and #f:GetChildren() or -1
                end
                table.insert(memLog, string.format("%s lua=%dKB tokens=%d particles=%d gadgets=%d",
                    os.date("%H:%M"), math.floor(gcinfo()), count("Collectibles"), count("Particles"), count("Gadgets")))
                if #memLog > 288 then table.remove(memLog, 1) end
                pcall(writefile, memFile, table.concat(memLog, "\n") .. "\n")
            end
            task.wait(10)
        end
    end)
end

-- The game's own loading screen can stay up when the client joins straight from a link and the
-- bot starts early (seen under Cordial: the game ran at 60 fps behind "Loading..."). Hide it
-- once the character is in the world.
task.spawn(function()
    for _ = 1, 120 do
        local pg = player:FindFirstChild("PlayerGui")
        local ls = pg and pg:FindFirstChild("LoadingScreenGui")
        if player.Character and player.Character:FindFirstChild("HumanoidRootPart") then
            task.wait(15)
            ls = pg and pg:FindFirstChild("LoadingScreenGui")
            if ls and ls:IsA("ScreenGui") and ls.Enabled then ls.Enabled = false end
            return
        end
        task.wait(1)
    end
end)
if not player then
    return "error: LocalPlayer not found"
end

-- Остановка предыдущей копии скрипта при повторном запуске
if _G.BSS_FuzzyAlt and type(_G.BSS_FuzzyAlt.Destroy) == "function" then
    pcall(_G.BSS_FuzzyAlt.Destroy)
end

--------------------------------------------------------------------------------
-- КОНФИГУРАЦИЯ И БАЗА ДАННЫХ ПО ГАЙДУ FUZZY_ALT_GUIDE.md
--------------------------------------------------------------------------------
local CONFIG = {
    FieldWalkSpeed = 70,          -- скорость бега по полю за токенами
    NormalWalkSpeed = 32,         -- базовая скорость вне фарма
    BackpackFillThreshold = 0.94, -- при каком % заполнения рюкзака лететь на улей
    TokenSearchRadius = 95,       -- радиус поиска токенов от центра поля
    PreferBlueOnMidgame = true,   -- приоритет синих полей на этапе Bubble/Diamond Mask
    AntiAfkInterval = 15 * 60,    -- anti-AFK click interval, seconds
    AvoidDeadlyMobsUntilBees = 35, -- below this bee count leave fields with Werewolf etc. instead of dodging
    FieldAvoidSeconds = 150,      -- how long to stay away from a field where a deadly mob appeared
    RetreatHealthFraction = 0.5,  -- teleport to hive when health drops below this while mobs are near
    -- Buying quest food is off: in the live game a fed Treat left the inventory but the
    -- Mother Bear "Feed Treats" counter did not move, and 170K honey went on Treats that counted for nothing.
    BuyQuestFood = false,
    FoodBudgetFraction = 0.25,    -- if BuyQuestFood is on: share of current honey spent per run (Treat = 10K)
    -- Quests from these NPCs are ignored completely (no farming for them, no new quests taken).
    -- Ready quests are still turned in for the free reward.
    -- Matched by substring, case-insensitive ("dapper" matches "Dapper Bear")
    -- "bee bear": the event Bee Bear is not in the game, so its quests can be neither done nor
    -- handed in (BeeBear21_9 sat "ready" and pulled the bot to hand it in)
    IgnoredQuestNpcs = { "dapper", "bee bear" },
    -- Pollen colour the account is built for: "Red", "Blue" or "White", chosen in the menu and saved
    -- per account. Picks the farm field when no quest needs one and, in the endgame, whose repeatable
    -- quests come first (Riley Bee for red, Bucko Bee for blue).
    HiveColor = "Blue",
    -- From this many bees the account is endgame: the main bears' story quests are done by then, and
    -- their repeatable pool quests (Black Bear "Delve Into Dandelions": 200M pollen) are not worth the time.
    -- Repeatable quests are then taken and farmed only from the colour's quest bee (Riley/Bucko Bee).
    EndgameBees = 40,
    -- Hive balloon: after the bag is empty the bot stays at the hive until the balloon is converted
    -- too (measured 2.7M pollen/s on a 48-bee hive, so 600M takes about four minutes). Only with
    -- BalloonSeparateTrips does it also fly home for the balloon alone, when it holds more than
    -- BalloonTripBags bags of pollen and the last trip was BalloonTripMinutes ago.
    DeflateBalloon = true,
    BalloonMaxSeconds = 360,
    BalloonTripBags = 2,
    BalloonTripMinutes = 15,
    -- Extra trips to the hive only to deflate a big balloon (off: deflate only with a full bag)
    BalloonSeparateTrips = false,
    -- Ant Challenge whenever a quest wants ants and there is a pass, at most this often (0 = never).
    -- It was 120 to save passes, which left Riley's Fire Ant tasks waiting for two hours.
    AntChallengeEveryMinutes = 3,
    -- Endgame: hunt Rhino Beetles/Mantises for blueberries and Ladybugs/Scorpions for strawberries
    -- while the blender's stock of that berry is below this (0 = never)
    BerryFromMobsBelow = 500,
    -- King Beetle and Tunnel Bear when their timers are ready and the hive's average bee level is
    -- at least the boss's level + 2 (Commando Chick and Stump Snail are left alone on purpose;
    -- Coconut Crab is off)
    FarmBosses = true,
}

local function isIgnoredQuestNpc(npc)
    local low = string.lower(tostring(npc or ""))
    for _, n in ipairs(CONFIG.IgnoredQuestNpcs) do
        if string.find(low, string.lower(n), 1, true) then return true end
    end
    return false
end

-- Все 23 поля и минимальное количество пчел для входа (из fields/README.md)
local FIELDS = {
    { name = "Sunflower Field",     bees = 0,  color = "Mixed" },
    { name = "Dandelion Field",     bees = 0,  color = "White" },
    { name = "Mushroom Field",      bees = 0,  color = "Red"   },
    { name = "Blue Flower Field",   bees = 0,  color = "Blue"  },
    { name = "Clover Field",        bees = 0,  color = "Mixed" },
    { name = "Spider Field",        bees = 5,  color = "White" },
    { name = "Bamboo Field",        bees = 5,  color = "Blue"  },
    { name = "Strawberry Field",    bees = 5,  color = "Red"   },
    { name = "Pineapple Patch",     bees = 10, color = "White" },
    { name = "Stump Field",         bees = 10, color = "Blue"  },
    { name = "Cactus Field",        bees = 15, color = "Mixed" },
    { name = "Pumpkin Patch",       bees = 15, color = "White" },
    { name = "Pine Tree Forest",    bees = 15, color = "Blue"  },
    { name = "Rose Field",          bees = 15, color = "Red"   },
    { name = "Mountain Top Field",  bees = 25, color = "Mixed" },
    { name = "Coconut Field",       bees = 35, color = "White" },
    { name = "Pepper Patch",        bees = 35, color = "Red"   },
}

-- Оптимальные цепочки покупок (раздел 3 FUZZY_ALT_GUIDE.md)
local UPGRADE_CHAINS = {
    Tools = {
        "Scooper", "Rake", "Magnet", "Vacuum", "Super-Scooper",
        "Honey Dipper", "Golden Rake", "Porcelain Dipper", "Petal Wand"
    },
    Bags = {
        "Pouch", "Jar", "Backpack", "Canister", "Mega-Jug",
        "Compressor", "Elite Barrel", "Port-O-Hive", "Porcelain Port-O-Hive"
    },
    Masks = {
        "Helmet", "Propeller Hat", "Beekeeper's Mask",
        "Honey Mask", "Bubble Mask", "Diamond Mask"
    },
    Belts = {
        "Belt Pocket", "Belt Bag", "Mondo Belt Bag", "Honeycomb Belt", "Petal Belt"
    },
    Boots = {
        "Basic Boots", "Hiking Boots", "Beekeeper's Boots"
    },
}

-- Стартовые промокоды БЕЗ сгорающих бустов (раздел 1.1 FUZZY_ALT_GUIDE.md)
local SAFE_STARTER_CODES = {
    "38217", "Bopmaster", "Connoisseur", "Crawlers",
    "Roof", "Wax", "Nectar", "GumdropsForScience", "BeesBuzz123"
}

-- Приоритет квестовых NPC по фазам
local QUEST_NPC_PRIORITY = {
    { name = "Mother Bear",   minBees = 0, note = "Star Egg #10, Star Treat #14" },
    { name = "Black Bear",    minBees = 0, note = "Silver #6, Gold #15, Diamond #35, Mythic #75" },
    { name = "Panda Bear",    minBees = 0, note = "Silver #8, Gold #12, Diamond #17, Star Egg #22, Star Treat #27" },
    { name = "Science Bear",  minBees = 0, note = "+5% Convert/квест, Translators #21/#26/#31" },
    { name = "Dapper Bear",  minBees = 10, note = "Diamond Egg #10, Beequip Case, Mythic #15" },
    { name = "Brown Bear",    minBees = 0, note = "Diamond Egg #75, Mythic #100" },
    { name = "Onett",        minBees = 30, note = "Star Journey #1-5 -> Star Treat" },
    { name = "Spirit Bear",  minBees = 35, note = "Spirit Petals #10/#20/#30" },
    { name = "Polar Bear",   minBees = 15, note = "Минимальный приоритет" },
    -- Pool quests need the bee translated first (flag RileyBeeTranslated / BuckoBeeTranslated)
    { name = "Riley Bee",    minBees = 25, note = "Red endgame: repeatable red pollen quests" },
    { name = "Bucko Bee",    minBees = 25, note = "Blue endgame: repeatable blue pollen quests" },
}

--------------------------------------------------------------------------------
-- СОСТОЯНИЕ СКРИПТА
--------------------------------------------------------------------------------
local state = {
    alive = true,
    running = false, -- переключатель развития (ON/OFF в GUI)
    status = "Ожидание оценки...",
    reason = "Оценка прогресса аккаунта при входе",
    phase = "Не определена",
    assessment = {
        honey = 0,
        pollen = 0,
        capacity = 0,
        beeCount = 0,
        maxSlots = 0,
        giftedCount = 0,
        fuzzyCount = 0,
        tool = "Неизвестно",
        bag = "Неизвестно",
        mask = "Нет / Неизвестно",
        nextGoal = "Оценка...",
        activeQuests = {},
        questSummary = "Не считано",
        hive = nil,
    },
    targetField = nil,
    codesRedeemed = false,
}

--------------------------------------------------------------------------------
-- УТИЛИТЫ ДЛЯ ПЕРСОНАЖА, УЛЬЯ И ТЕЛЕПОРТА
--------------------------------------------------------------------------------
local function getCharacter()
    local char = player.Character
    if not char then return nil, nil, nil end
    local root = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChildOfClass("Humanoid")
    return char, root, hum
end

local function formatNumber(n)
    n = tonumber(n) or 0
    if n >= 1e12 then return string.format("%.2fT", n / 1e12) end
    if n >= 1e9 then return string.format("%.2fB", n / 1e9) end
    if n >= 1e6 then return string.format("%.2fM", n / 1e6) end
    if n >= 1e3 then return string.format("%.1fK", n / 1e3) end
    return tostring(math.floor(n))
end

local function teleportTo(cf)
    local _, root, _ = getCharacter()
    if not root then return false end
    pcall(function()
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end)
    root.CFrame = cf + Vector3.new(0, 4, 0)
    return true
end

local function getEventsFolder()
    return ReplicatedStorage:FindFirstChild("Events")
end

local function fireEvent(name, ...)
    local events = getEventsFolder()
    if not events then return false end
    local remote = events:FindFirstChild(name)
    if not remote then return false end
    local args = { ... }
    local ok = pcall(function()
        if remote:IsA("RemoteEvent") then
            remote:FireServer(table.unpack(args))
        elseif remote:IsA("RemoteFunction") then
            remote:InvokeServer(table.unpack(args))
        end
    end)
    return ok
end

local function findPlayerHive()
    local honeycombs = workspace:FindFirstChild("Honeycombs")
    if not honeycombs then return nil end

    for _, hive in ipairs(honeycombs:GetChildren()) do
        local owner = hive:FindFirstChild("Owner")
        if owner and owner:IsA("ObjectValue") and owner.Value == player then
            return hive
        end
    end
    return nil
end

local function getHiveCFrame(hive)
    if not hive then return nil end
    local spawnPos = hive:FindFirstChild("SpawnPos")
    if spawnPos then
        if spawnPos:IsA("CFrameValue") then return spawnPos.Value end
        if spawnPos:IsA("BasePart") then return spawnPos.CFrame end
    end
    if hive:IsA("Model") and hive.PrimaryPart then
        return hive.PrimaryPart.CFrame
    end
    local part = hive:FindFirstChildWhichIsA("BasePart", true)
    return part and part.CFrame or nil
end

local function getActivateButton()
    local pgui = player:FindFirstChild("PlayerGui")
    if not pgui then return nil end
    local sg = pgui:FindFirstChild("ScreenGui")
    if not sg then return nil end
    return sg:FindFirstChild("ActivateButton", true)
end

local function waitForActivateButton(timeout)
    local deadline = os.clock() + (timeout or 2.5)
    while os.clock() < deadline and state.alive do
        local btn = getActivateButton()
        if btn and btn:IsA("GuiObject") and btn.Visible then
            return btn
        end
        task.wait(0.08)
    end
    return nil
end

local function pressKeyE()
    if not VirtualInputManager then return false end
    return pcall(function()
        VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.E, false, game)
        task.wait(0.08)
        VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.E, false, game)
    end)
end

local function clickAt(x, y)
    if not VirtualInputManager then return false end
    return pcall(function()
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, game, 0)
        task.wait(0.04)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
end

local function tryPressActivateButton()
    local btn = getActivateButton()
    if btn and btn:IsA("GuiButton") and btn.Visible then
        pressKeyE()
        local pos = btn.AbsolutePosition
        local sz = btn.AbsoluteSize
        clickAt(pos.X + sz.X * 0.5, pos.Y + sz.Y * 0.5)
    end
end

local function claimFreeHiveIfNeeded()
    local existing = findPlayerHive()
    if existing then return existing end

    local honeycombs = workspace:FindFirstChild("Honeycombs")
    if not honeycombs then return nil end

    for _, hive in ipairs(honeycombs:GetChildren()) do
        local owner = hive:FindFirstChild("Owner")
        if owner and owner:IsA("ObjectValue") and owner.Value == nil then
            local pos = getHiveCFrame(hive)
            if pos then
                state.status = "Захват улья..."
                state.reason = "У аккаунта ещё нет улья — занимаем свободный улей (" .. hive.Name .. ")"
                local _, root, _ = getCharacter()
                if root then
                    pcall(function()
                        root.AssemblyLinearVelocity = Vector3.zero
                        root.AssemblyAngularVelocity = Vector3.zero
                    end)
                    root.CFrame = pos + Vector3.new(0, 2, 0)
                end

                -- Занимаем улей напрямую через ClaimHive:FireServer(idVal)
                local hiveId = hive:FindFirstChild("HiveID")
                local idVal = (hiveId and hiveId.Value) or tonumber(string.match(hive.Name, "%d+")) or 1
                task.wait(0.25)
                for _ = 1, 3 do
                    fireEvent("ClaimHive", idVal)
                    task.wait(0.45)
                    local claimed = findPlayerHive()
                    if claimed then return claimed end
                    pressKeyE()
                    task.wait(0.35)
                    claimed = findPlayerHive()
                    if claimed then return claimed end
                end
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- СКАНИРОВАНИЕ И ОЦЕНКА ПРОГРЕССА АККАУНТА
--------------------------------------------------------------------------------
local function readStats()
    local honey, pollen, capacity = 0, 0, 0
    local coreStats = player:FindFirstChild("CoreStats")
    if coreStats then
        local h = coreStats:FindFirstChild("Honey")
        local p = coreStats:FindFirstChild("Pollen")
        local c = coreStats:FindFirstChild("Capacity")
        if h then honey = h.Value end
        if p then pollen = p.Value end
        if c then capacity = c.Value end
    end
    return honey, pollen, capacity
end

-- Children that really are Instances. Under Cordial a hive cell unlocked during the session
-- (C1,6 after buying slot 26) came back from GetChildren/FindFirstChild as a Color3 value,
-- and indexing it threw "FindFirstChild is not a valid member of Color3".
local function instanceChildren(parent)
    local list = {}
    for _, ch in ipairs(parent:GetChildren()) do
        if typeof(ch) == "Instance" then
            table.insert(list, ch)
        end
    end
    return list
end

local function scanHive()
    local hive = findPlayerHive()
    local beeCount, maxSlots, giftedCount, fuzzyCount = 0, 0, 0, 0
    if hive then
        local cells = hive:FindFirstChild("Cells")
        if cells then
            for _, cell in ipairs(instanceChildren(cells)) do
                local lockedVal = cell:FindFirstChild("CellLocked")
                if not (lockedVal and lockedVal.Value) then
                    maxSlots += 1
                end
                local beeType = cell:FindFirstChild("BeeType")
                local cellType = cell:FindFirstChild("CellType")
                local bName = (beeType and tostring(beeType.Value)) or (cellType and tostring(cellType.Value)) or ""
                if bName ~= "" and bName ~= "Empty" then
                    beeCount += 1
                    if string.find(string.lower(bName), "fuzzy") then
                        fuzzyCount += 1
                    end
                end
                local gifted = cell:FindFirstChild("Gifted")
                if gifted and gifted:IsA("BoolValue") and gifted.Value then
                    giftedCount += 1
                end
            end
        end
    end
    -- Fallback через leaderstats / PlayerGui если улей ещё не заклеймлен
    if beeCount == 0 then
        local ls = player:FindFirstChild("leaderstats")
        if ls then
            local beesVal = ls:FindFirstChild("Bees")
            if beesVal then beeCount = tonumber(beesVal.Value) or 0 end
        end
    end
    return hive, beeCount, maxSlots, giftedCount, fuzzyCount
end

-- Whose repeatable quests an endgame account of that colour works on
local FOCUS_QUEST_BEE = { Red = "Riley Bee", Blue = "Bucko Bee" }
local COLOR_NAMES_RU = { Red = "красная", Blue = "синяя", White = "белая" }

-- The colour is saved per account with the executor's writefile, so a restart keeps the choice
local SETTINGS_FILE = "bss_fuzzy_alt_" .. tostring(player.UserId) .. ".json"

local function loadSettings()
    if type(readfile) ~= "function" or type(isfile) ~= "function" then return end
    local ok, data = pcall(function()
        if not isfile(SETTINGS_FILE) then return nil end
        return game:GetService("HttpService"):JSONDecode(readfile(SETTINGS_FILE))
    end)
    if ok and type(data) == "table" and COLOR_NAMES_RU[data.HiveColor] then
        CONFIG.HiveColor = data.HiveColor
    end
end

local function saveSettings()
    if type(writefile) ~= "function" then return end
    pcall(function()
        writefile(SETTINGS_FILE, game:GetService("HttpService"):JSONEncode({ HiveColor = CONFIG.HiveColor }))
    end)
end

loadSettings()

local function detectHiveColor()
    return CONFIG.HiveColor
end

-- Endgame: repeatable quests from anyone but the colour's quest bee are left alone
local function isQuestSkipped(qt)
    if isIgnoredQuestNpc(qt.npc) then return true end
    local a = state.assessment
    -- "a.endgame and ..." is false, not nil, before the endgame; compared with ~= nil that
    -- skipped every repeatable quest (Polar Bear, Brown Bear) on accounts below EndgameBees
    if not a.endgame then return false end
    local focus = a.hiveColor and FOCUS_QUEST_BEE[a.hiveColor]
    return focus ~= nil and qt.repeatable == true and qt.npc ~= focus
end

local function scanEquipment()
    local tool, bag, mask = "Нет", "Нет", "Нет"
    local char = player.Character

    local function checkContainer(container)
        if not container then return end
        for _, item in ipairs(container:GetChildren()) do
            local n = item.Name
            for _, tName in ipairs(UPGRADE_CHAINS.Tools) do
                if n == tName then tool = n end
            end
            for _, bName in ipairs(UPGRADE_CHAINS.Bags) do
                if n == bName then bag = n end
            end
            for _, mName in ipairs(UPGRADE_CHAINS.Masks) do
                if n == mName then mask = n end
            end
            if item:IsA("Tool") and tool == "Нет" then
                tool = n
            end
        end
    end

    checkContainer(char)
    checkContainer(player:FindFirstChild("Backpack"))

    -- Доп. проверка аксессуаров / GUI
    if char then
        for _, acc in ipairs(char:GetChildren()) do
            if acc:IsA("Accessory") then
                for _, mName in ipairs(UPGRADE_CHAINS.Masks) do
                    if string.find(acc.Name, mName, 1, true) then mask = mName end
                end
                for _, bName in ipairs(UPGRADE_CHAINS.Bags) do
                    if string.find(acc.Name, bName, 1, true) then bag = bName end
                end
            end
        end
    end

    return tool, bag, mask
end

local cachedStatMod, cachedQuestsMod, cachedBadgesMod

local function getClientStats()
    if not cachedStatMod then
        local m = ReplicatedStorage:FindFirstChild("ClientStatCache")
        if m then
            local ok, mod = pcall(require, m)
            if ok then cachedStatMod = mod end
        end
    end
    if cachedStatMod then
        local ok, st = pcall(function() return cachedStatMod:Get() end)
        if ok and type(st) == "table" then return st end
    end
    return nil
end

-- Quest progress from ClientStatCache goes stale: fed Treats count on the server, but the
-- client only sees them after a rejoin (confirmed live: cache said 40/250, after rejoin 61/250).
-- RetrievePlayerStats returns the server's current copy; it is used for everything quest-related.
-- ClientStatCache:FullReset(serverStats) puts that copy into the client cache, which is what
-- the game's own quest and inventory UI reads (checked live: cache 70/250 -> 77/250, matching
-- the server, with no rejoin). maxAge 0 means "an action just happened": fetch and push now.
local serverStatsCache, serverStatsAt, lastCacheResetAt = nil, 0, 0
local function getQuestStats(maxAge)
    maxAge = maxAge or 5
    if serverStatsCache and os.clock() - serverStatsAt < maxAge then
        return serverStatsCache
    end
    local events = ReplicatedStorage:FindFirstChild("Events")
    local remote = events and events:FindFirstChild("RetrievePlayerStats")
    if remote and remote:IsA("RemoteFunction") then
        local ok, st = pcall(function() return remote:InvokeServer() end)
        if ok and type(st) == "table" and type(st.Quests) == "table" then
            serverStatsCache, serverStatsAt = st, os.clock()
            getClientStats()
            if cachedStatMod and type(cachedStatMod.FullReset) == "function"
                and (maxAge == 0 or os.clock() - lastCacheResetAt > 30)
            then
                lastCacheResetAt = os.clock()
                pcall(function() cachedStatMod:FullReset(st) end)
            end
            return st
        end
    end
    return getClientStats()
end

-- Call after anything the server changes (feeding, hatching, buying, turning in a quest)
local function refreshStatsNow()
    return getQuestStats(0)
end

-- Quests:CanComplete sometimes throws "require can not be used during the parallel phase"
-- (seen in the live game). When it does, decide from Progress: every task at fraction >= 1.
local function isQuestReady(qmod, qname, stats)
    local ok, res = pcall(function() return qmod:CanComplete(qname, stats) end)
    if ok then return res == true end
    local okP, prog = pcall(function() return qmod:Progress(qname, stats) end)
    if not okP or type(prog) ~= "table" or #prog == 0 then return false end
    for _, p in ipairs(prog) do
        if type(p) ~= "table" or (tonumber(p[1]) or 0) < 1 then return false end
    end
    return true
end

local function getQuestsModule()
    if not cachedQuestsMod then
        local m = ReplicatedStorage:FindFirstChild("Quests")
        if m then
            local ok, mod = pcall(require, m)
            if ok then cachedQuestsMod = mod end
        end
    end
    return cachedQuestsMod
end

local function getBadgesModule()
    if not cachedBadgesMod then
        local m = ReplicatedStorage:FindFirstChild("Badges")
        if m then
            local ok, mod = pcall(require, m)
            if ok then cachedBadgesMod = mod end
        end
    end
    return cachedBadgesMod
end

-- Badges module (checked live): CheckIfSetIsReadyToCollect(setName, stats) and
-- ClientCollect(setName) are plain functions (a ":" call shifts the arguments and always
-- returned false). Readiness is read from the server copy of the stats, because the client
-- cache lags behind just like quest progress does.
local lastBadgeClaimAt = 0
local function claimReadyBadges()
    local bmod = getBadgesModule()
    if not bmod then return 0 end
    local stats = getQuestStats(0)
    if not stats then return 0 end

    local okSets, sets = pcall(function() return bmod:GetOrderedSets() end)
    if not okSets or type(sets) ~= "table" then return 0 end

    local before = {}
    for k, v in pairs(stats.Badges or {}) do
        before[k] = tonumber(v) or 0
    end

    local tried = 0
    for _, setData in ipairs(sets) do
        local sname = type(setData) == "table" and (setData.Name or setData.ID) or tostring(setData)
        if sname and sname ~= "" then
            local okR, ready = pcall(bmod.CheckIfSetIsReadyToCollect, sname, stats)
            -- Playtime can report false and still be collectable, so unknown/false sets are
            -- still asked for once every 10 minutes
            if (okR and ready) or os.clock() - lastBadgeClaimAt > 600 then
                tried += 1
                local okC = type(bmod.ClientCollect) == "function"
                    and okR and ready
                    and pcall(bmod.ClientCollect, sname)
                if not okC then
                    fireEvent("BadgeEvent", "Collect", sname)
                end
            end
        end
    end
    if os.clock() - lastBadgeClaimAt > 600 then
        lastBadgeClaimAt = os.clock()
    end
    if tried == 0 then return 0 end

    task.wait(0.5)
    local afterStats = getQuestStats(0)
    local claimed = 0
    if afterStats and type(afterStats.Badges) == "table" then
        for k, v in pairs(afterStats.Badges) do
            if (tonumber(v) or 0) > (before[k] or 0) then
                claimed += 1
                state.status = "Награда за бейдж: " .. tostring(k)
                state.reason = "Автосбор бейджика (" .. tostring(k) .. " -> тир " .. tostring(v) .. ")"
            end
        end
    end
    return claimed
end

-- Bee food that quests may ask for (pattern in task text -> inventory item name)
local FEED_ITEMS = {
    { pat = "blueberr",       key = "Blueberry" },
    { pat = "strawberr",      key = "Strawberry" },
    { pat = "pineapple",      key = "Pineapple" },
    { pat = "sunflower seed", key = "SunflowerSeed" },
    { pat = "sunflowerseed",  key = "SunflowerSeed" },
    { pat = "bitterberr",     key = "Bitterberry" },
    { pat = "neonberr",       key = "Neonberry" },
    { pat = "moon charm",     key = "MoonCharm" },
    { pat = "mooncharm",      key = "MoonCharm" },
    { pat = "gingerbread",    key = "GingerbreadBear" },
    { pat = "treat",          key = "Treat" },
}

local function isRoyalJellyText(txt)
    return string.find(txt, "royal jelly", 1, true) or string.find(txt, "royaljelly", 1, true)
end
-- Never spend these automatically, even if a quest mentions them
local FEED_FORBIDDEN = { "star treat", "startreat", "atomic treat" }

local function taskText(t)
    local parts = {}
    for k, v in pairs(t) do
        if type(v) == "string" then
            table.insert(parts, v)
        elseif type(v) == "function" and k == "Description" then
            -- Pool quests (Riley/Bucko) build their text from the player's stats; seen:
            -- "Feed 30 Strawberries to your Bees." behind a function, so the task was never fed
            local ok, txt = pcall(v, getQuestStats())
            if ok and type(txt) == "string" then table.insert(parts, txt) end
        end
    end
    return string.lower(table.concat(parts, " "))
end

-- Returns the item to feed if the quest task is a "feed bees" task
local function parseFeedTask(t)
    local txt = taskText(t)
    -- "Use N Royal Jelly" quests do not always say "feed"
    if isRoyalJellyText(txt) and not string.find(txt, "star", 1, true) then
        return "RoyalJelly"
    end
    if not string.find(txt, "feed", 1, true) then return nil end
    for _, bad in ipairs(FEED_FORBIDDEN) do
        if string.find(txt, bad, 1, true) then return nil end
    end
    for _, it in ipairs(FEED_ITEMS) do
        if string.find(txt, it.pat, 1, true) then return it.key end
    end
    return "Treat"
end

local function scanActiveQuests()
    local activeQuests = {}
    local questTargets = {}
    local mobQuestTargets = {}
    local feedTargets = {}
    -- "Catch N <Colour> Bloom Petals [in the X Field]": Have Total tasks tagged Petals/Caught
    local petalTargets = {}
    state.assessment.petalTargets = petalTargets
    -- Other "Collect N <Tag> Tokens" tasks (Riley's Rage tokens): shown in the panel, and a Rage
    -- task sends the bot to Commando Chick (runBosses)
    local tokenTargets = {}
    state.assessment.tokenTargets = tokenTargets
    local stats = getQuestStats()
    local qmod = getQuestsModule()

    if stats and qmod and type(stats.Quests) == "table" and type(stats.Quests.Active) == "table" then
        for _, aq in ipairs(stats.Quests.Active) do
            local qname = aq.Name
            local okDef, qdef = pcall(function() return qmod:Get(qname) end)
            if okDef and type(qdef) == "table" then
                local npc = qdef.NPC or "NPC"
                local okProg, prog = pcall(function() return qmod:Progress(qname, stats) end)
                local canComplete = isQuestReady(qmod, qname, stats)

                local honeyReward = 0
                if type(qdef.Rewards) == "table" then
                    for _, rew in ipairs(qdef.Rewards) do
                        if rew.Category == "Honey" and tonumber(rew.Amount) then
                            honeyReward += tonumber(rew.Amount)
                        end
                    end
                end

                local summaryParts = {}
                -- Some quests build their task list from the player's stats (seen: Sticker-Seeker)
                local tasks = qdef.Tasks
                if type(tasks) == "function" then
                    local okT, res = pcall(tasks, stats)
                    tasks = okT and res or nil
                end
                if type(tasks) == "table" then
                    for ti, t in ipairs(tasks) do
                        local p = (okProg and type(prog) == "table") and prog[ti] or nil
                        local frac = (type(p) == "table" and tonumber(p[1])) or 0
                        local curVal = (type(p) == "table" and tonumber(p[2])) or 0
                        local done = frac >= 1
                        -- Brown Bear pool quests store Amount as a function; Progress()[3] holds the real number
                        local taskAmt = (type(p) == "table" and tonumber(p[3])) or tonumber(t.Amount) or 0
                        local isGoo = t.Type == "Collect Goo"
                        -- "Collect 500 Pollen with the Rake" (Tag = "Rake") only counts pollen from
                        -- that tool or source; farming it as plain pollen kept the main account on
                        -- Pepper Patch for hours at 0/500, and its small remainder outbid every
                        -- other quest. Such tasks are left alone.
                        local toolOnly = (t.Type == "Collect Pollen" or isGoo) and type(t.Tag) == "string" and t.Tag ~= ""
                        if not done and toolOnly then
                            table.insert(summaryParts, string.format("%s: только %s, пропуск", t.Type, t.Tag))
                        elseif not done and (t.Type == "Collect Pollen" or isGoo) then
                            -- Goo comes off the flowers wherever goo lands, so a goo task is farmed
                            -- like pollen on its field; with no field and no colour, on the
                            -- account's own colour (as is plain "Collect N Pollen")
                            local color = t.Color
                            if not t.Zone and not color then color = CONFIG.HiveColor end
                            table.insert(questTargets, {
                                key = qname .. "#" .. ti,
                                npc = npc,
                                questName = qname,
                                zone = t.Zone,
                                color = color,
                                goo = isGoo,
                                amount = taskAmt,
                                current = curVal,
                                honeyReward = honeyReward,
                                repeatable = qdef.Repeatable == true,
                            })
                            local tag = (isGoo and "Goo " or "") .. (t.Zone or (t.Color and (t.Color .. " Pollen")) or (isGoo and "" or "Pollen"))
                            table.insert(summaryParts, string.format("%s %s/%s", tag, formatNumber(curVal), formatNumber(taskAmt)))
                        elseif not done and t.Type == "Collect Tokens" and (t.Tag == "Strawberry" or t.Tag == "Blueberry") then
                            -- Berry tokens drop from mobs: strawberries from Ladybugs and Scorpions,
                            -- blueberries from Rhino Beetles and Mantises (seen: Riley's "Collect 70
                            -- Strawberry Tokens" never moved while the bot farmed pollen)
                            local mobs = (t.Tag == "Strawberry") and { "Ladybug", "Scorpion" } or { "Rhino Beetle", "Mantis" }
                            for _, mob in ipairs(mobs) do
                                table.insert(mobQuestTargets, {
                                    npc = npc,
                                    questName = qname,
                                    monsterType = mob,
                                    repeatable = qdef.Repeatable == true,
                                    amount = taskAmt,
                                    current = curVal,
                                })
                            end
                            table.insert(summaryParts, string.format("%s tokens %d/%d", t.Tag, curVal, taskAmt))
                        elseif not done and t.Type == "Collect Tokens" and type(t.Tag) == "string" then
                            table.insert(tokenTargets, {
                                npc = npc,
                                questName = qname,
                                tag = t.Tag,
                                repeatable = qdef.Repeatable == true,
                                amount = taskAmt,
                                current = curVal,
                            })
                            table.insert(summaryParts, string.format("%s tokens %d/%d", t.Tag, curVal, taskAmt))
                        elseif not done and t.Type == "Defeat Monsters" and t.MonsterType then
                            table.insert(mobQuestTargets, {
                                npc = npc,
                                questName = qname,
                                monsterType = t.MonsterType,
                                repeatable = qdef.Repeatable == true,
                                amount = taskAmt,
                                current = curVal,
                            })
                            table.insert(summaryParts, string.format("%s %d/%d", t.MonsterType, curVal, taskAmt))
                        elseif not done and type(t.Tag) == "table" and t.Tag[1] == "Petals" and t.Tag[2] == "Caught" then
                            local field = (t.Tag[3] == "InByColor") and t.Tag[4] or nil
                            table.insert(petalTargets, {
                                npc = npc,
                                questName = qname,
                                repeatable = qdef.Repeatable == true,
                                color = t.Tag[#t.Tag],
                                field = field,
                                amount = taskAmt,
                                current = curVal,
                            })
                            table.insert(summaryParts, string.format("Petals %s%s %d/%d", tostring(t.Tag[#t.Tag]),
                                field and (" " .. field) or "", curVal, taskAmt))
                        elseif not done and t.Type == "Discover Bees" then
                            -- Royal Jelly turns a bee into a random type, which is how new types
                            -- get discovered. One jelly per pass, each on the cheapest common bee
                            -- (getRoyalJellyCell); not in the endgame, where jelly feeds the blender.
                            if not state.assessment.endgame then
                                table.insert(feedTargets, {
                                    key = qname .. "#" .. ti,
                                    npc = npc,
                                    questName = qname,
                                    item = "RoyalJelly",
                                    amount = taskAmt,
                                    current = curVal,
                                    remaining = 1,
                                })
                            end
                            table.insert(summaryParts, string.format("Bee types %d/%d", curVal, taskAmt))
                        elseif not done then
                            local feedItem = parseFeedTask(t)
                            if feedItem then
                                local amount = math.max(1, taskAmt)
                                table.insert(feedTargets, {
                                    key = qname .. "#" .. ti,
                                    npc = npc,
                                    questName = qname,
                                    item = feedItem,
                                    amount = amount,
                                    current = curVal,
                                    remaining = math.max(1, amount - curVal),
                                })
                                table.insert(summaryParts, string.format("Feed %s %d/%d", feedItem, curVal, amount))
                            end
                        end
                    end
                end

                if canComplete then
                    table.insert(questTargets, {
                        npc = npc,
                        questName = qname,
                        canComplete = true,
                        honeyReward = honeyReward,
                    })
                    table.insert(activeQuests, string.format("%s: %s [ГОТОВ!]", npc, qname))
                elseif #summaryParts > 0 then
                    table.insert(activeQuests, string.format("%s: %s (%s)", npc, qname, table.concat(summaryParts, ", ")))
                else
                    table.insert(activeQuests, string.format("%s: %s", npc, qname))
                end
            end
        end
        return activeQuests, questTargets, mobQuestTargets, feedTargets
    end

    -- Fallback: чтение из GUI, если модули еще не прогрузились
    local pgui = player:FindFirstChild("PlayerGui")
    local screenGui = pgui and pgui:FindFirstChild("ScreenGui")
    if screenGui then
        for _, desc in ipairs(screenGui:GetDescendants()) do
            if desc:IsA("TextLabel") and desc.Visible and desc.Text ~= "" then
                local txt = desc.Text
                for _, npc in ipairs(QUEST_NPC_PRIORITY) do
                    if string.find(txt, npc.name, 1, true) and #txt < 120 then
                        table.insert(activeQuests, txt)
                        break
                    end
                end
            end
        end
    end
    return activeQuests, questTargets, mobQuestTargets, feedTargets
end

--------------------------------------------------------------------------------
-- DARK SCYTHE GOAL AND BLENDER CRAFTING
--------------------------------------------------------------------------------
-- Kept in its own scope: the main chunk is at Luau's 200-local limit
local manageBlender, darkScytheSummary, blenderPanelInfo
do
    -- Red endgame goal. Requirements read from the game (Collectors "Dark Scythe", Red HQ):
    -- 250 Riley Bee pool quests, 2.5T honey and the ingredients below.
    local DARK_SCYTHE = {
        name = "Dark Scythe",
        honey = 2500000000000,
        rileyQuests = 250,
        items = {
            { key = "RedExtract", amount = 1500 },
            { key = "Stinger", amount = 150 },
            { key = "HardWax", amount = 100 },
            { key = "CausticWax", amount = 50 },
            { key = "SuperSmoothie", amount = 50 },
            { key = "InvigoratingVial", amount = 3 },
        },
    }

    -- Crafts are spread out instead of done at once: a goal item is only crafted up to the least
    -- finished goal item plus this share, so shared ingredients (Royal Jelly, Enzymes, Red Extract)
    -- are not all sunk into one item while another one still sits at zero.
    local CRAFT_BALANCE_STEP = 0.10
    -- Orders of up to 50 (5 min per unit). An ingredient made for another recipe (Glitter for Star
    -- Jelly, Star Jelly for Super Smoothie) is made in a full batch of whatever the stock allows,
    -- not just the few the next order needs, so the blender is not refilled every few minutes.
    local CRAFT_MAX_UNITS = 50

    local blenderRecipesMod = nil
    local recipeCache = {}
    local function getRecipe(item)
        if recipeCache[item] ~= nil then return recipeCache[item] or nil end
        if not blenderRecipesMod then
            local m = ReplicatedStorage:FindFirstChild("BlenderRecipes")
            local ok, mod = pcall(require, m)
            if ok and type(mod) == "table" then blenderRecipesMod = mod end
        end
        local r = nil
        if blenderRecipesMod and type(blenderRecipesMod.Get) == "function" then
            local ok, res = pcall(blenderRecipesMod.Get, item)
            if ok and type(res) == "table" and type(res.Ingredients) == "table" then r = res end
        end
        recipeCache[item] = r or false
        return r
    end

    local function eggCount(stats, key)
        local eggs = stats and type(stats.Eggs) == "table" and stats.Eggs or {}
        return tonumber(eggs[key]) or 0
    end

    -- Recipe depth: raw items 0, Red Extract 1, Caustic Wax 2 (needs Hard Wax), Super Smoothie 3
    local depthCache = {}
    local function recipeDepth(item, seen)
        if depthCache[item] then return depthCache[item] end
        seen = seen or {}
        if seen[item] then return 0 end
        seen[item] = true
        local r = getRecipe(item)
        local d = 0
        if r then
            for _, ing in ipairs(r.Ingredients) do
                d = math.max(d, recipeDepth(ing.Type, seen) + 1)
            end
        end
        depthCache[item] = d
        return d
    end

    local function craftableNow(stats, item)
        local r = getRecipe(item)
        if not r then return 0 end
        local n = math.huge
        for _, ing in ipairs(r.Ingredients) do
            n = math.min(n, math.floor(eggCount(stats, ing.Type) / math.max(1, ing.Amount)))
        end
        return n == math.huge and 0 or n
    end

    local craftSkipUntil = {}

    -- Walks down from `item` to the deepest thing that can actually be put in the blender now.
    -- `want` is how many of `item` are still wanted; returns item, count, or nil plus the missing raw item.
    local function resolveCraft(stats, item, want, depth)
        depth = depth or 0
        if depth > 8 or want <= 0 then return nil end
        local r = getRecipe(item)
        if not r then return nil, item end
        if craftSkipUntil[item] and os.clock() < craftSkipUntil[item] then return nil end
        local can = craftableNow(stats, item)
        if can > 0 then
            if depth > 0 then
                return item, math.max(1, math.min(can, CRAFT_MAX_UNITS))
            end
            return item, math.max(1, math.min(want, can, CRAFT_MAX_UNITS))
        end
        -- Not enough of some ingredient: craft that one first, the hardest-to-get first
        local bestMissing, bestShort, rawMissing = nil, -1, nil
        for _, ing in ipairs(r.Ingredients) do
            local short = ing.Amount * math.min(want, CRAFT_MAX_UNITS) - eggCount(stats, ing.Type)
            if short > 0 then
                if getRecipe(ing.Type) then
                    local sub, cnt, raw = resolveCraft(stats, ing.Type, short, depth + 1)
                    if sub then
                        local d = recipeDepth(sub)
                        if d > bestShort then
                            bestShort, bestMissing = d, { sub, cnt }
                        end
                    elseif raw then
                        rawMissing = rawMissing or raw
                    end
                else
                    rawMissing = rawMissing or ing.Type
                end
            end
        end
        if bestMissing then return bestMissing[1], bestMissing[2] end
        return nil, rawMissing
    end

    local craftNote = ""

    -- Next order for the goal: complex items first, each kept near the least finished one
    local function pickGoalCraft(stats)
        local minFrac = 1
        for _, it in ipairs(DARK_SCYTHE.items) do
            if getRecipe(it.key) then
                minFrac = math.min(minFrac, eggCount(stats, it.key) / it.amount)
            end
        end
        local order = {}
        for _, it in ipairs(DARK_SCYTHE.items) do
            if getRecipe(it.key) then table.insert(order, it) end
        end
        table.sort(order, function(x, y) return recipeDepth(x.key) > recipeDepth(y.key) end)

        local allowed = math.min(1, minFrac + CRAFT_BALANCE_STEP)
        local missing = {}
        for _, it in ipairs(order) do
            local have = eggCount(stats, it.key)
            local cap = math.max(have + 1, math.ceil(allowed * it.amount))
            local want = math.min(it.amount, cap) - have
            if want > 0 then
                local item, count, raw = resolveCraft(stats, it.key, want)
                if item then
                    return item, count, it.key
                elseif raw then
                    missing[raw] = true
                end
            end
        end
        local m = {}
        for k in pairs(missing) do table.insert(m, k) end
        return nil, nil, nil, table.concat(m, ", ")
    end

    -- Gear ingredients (every account): the missing Red Extract, Enzymes, Glue... of the next
    -- gear per group (state.gearPlan from autoBuyEquipment), cheapest gear first. The blender
    -- used to run only for the red endgame's Dark Scythe, so the alt sat on 1.9K strawberries
    -- without the one Red Extract its Beekeeper's Boots needed.
    local function pickGearCraft(stats)
        local missing = {}
        for _, gp in ipairs(state.gearPlan or {}) do
            for _, ing in ipairs(gp.ingredients or {}) do
                local short = (ing.need or 0) - eggCount(stats, ing.key)
                if short > 0 and getRecipe(ing.key) then
                    local item, count, raw = resolveCraft(stats, ing.key, short)
                    if item then return item, count, gp.name end
                    if raw then missing[raw] = true end
                end
            end
        end
        local m = {}
        for k in pairs(missing) do table.insert(m, k) end
        return nil, nil, nil, table.concat(m, ", ")
    end

    local blenderOrder = nil      -- our own order: { recipe, count, doneAt, before }
    local foreignOrderSeen = {}   -- StartTime -> os.clock() when first seen (orders placed by hand)
    local blenderTimeFactor = 1.0 -- grows if an order turned out not to be finished at doneAt
    local lastBlenderCheck = 0

    local function darkScytheActive()
        local a = state.assessment
        return a.endgame and a.hiveColor == "Red"
    end

    -- Royal Jelly is in nearly every recipe (10 per extract, 33 per Hard Wax, 5252 per Caustic
    -- Wax) and the blender stalled at 2 jelly. JellyDispenser sells it for 1M honey each (from
    -- ItemPackages.GetCost; seen: 10 bought standing at the machine, RJ 2 -> 12). Keep a stock,
    -- spending at most RJ_HONEY_SHARE of the honey per purchase so the 2.5T for the scythe still grows.
    local RJ_STOCK_LOW, RJ_STOCK, RJ_HONEY_SHARE, RJ_PRICE = 300, 1000, 0.05, 1000000
    local rjBuyAfter = 0
    local function restockRoyalJelly(stats)
        if os.clock() < rjBuyAfter then return false end
        local have = eggCount(stats, "RoyalJelly")
        if have >= RJ_STOCK_LOW then return false end
        local honey = tonumber(stats.Honey) or 0
        local n = math.min(RJ_STOCK - have, math.floor(honey * RJ_HONEY_SHARE / RJ_PRICE))
        if n < 10 then return false end
        local events = getEventsFolder()
        local pkg = events and events:FindFirstChild("ItemPackageEvent")
        local sh = workspace:FindFirstChild("Shops") and workspace.Shops:FindFirstChild("JellyDispenser")
        local fl = sh and sh:FindFirstChild("Floor")
        local part = (fl and fl:IsA("ObjectValue") and fl.Value) or (sh and sh:FindFirstChildWhichIsA("BasePart", true))
        if not pkg or not part or not part:IsA("BasePart") then rjBuyAfter = os.clock() + 600 return false end
        local _, root = getCharacter()
        local back = root and root.CFrame
        state.status = string.format("Покупка: Royal Jelly x%d", n)
        state.reason = string.format("Для блендера (Dark Scythe): RJ %d, по 1M мёда", have)
        teleportTo(part.CFrame + Vector3.new(0, 4, 0))
        task.wait(0.8)
        pcall(function() return pkg:InvokeServer("Purchase", { Type = "RoyalJelly", Category = "Eggs", Amount = n }) end)
        task.wait(0.8)
        local got = eggCount(getQuestStats(0), "RoyalJelly") - have
        craftNote = string.format("Блендер: куплено Royal Jelly x%d", got)
        if got <= 0 then rjBuyAfter = os.clock() + 600 end
        if back then teleportTo(back) end
        return got > 0
    end

    manageBlender = function()
        if os.clock() - lastBlenderCheck < 20 then return end
        lastBlenderCheck = os.clock()
        local events = getEventsFolder()
        local bc = events and events:FindFirstChild("BlenderCommand")
        if not bc then return end
        local stats = getQuestStats(0)
        if not stats then return end
        local scythe = darkScytheActive()
        if scythe and restockRoyalJelly(stats) then stats = getQuestStats(0) or stats end

        local bs = type(stats.BlenderState) == "table" and stats.BlenderState or nil
        if bs then
            local recipe = tostring(bs.Recipe)
            local count = tonumber(bs.Count) or 1
            local r = getRecipe(recipe)
            local unit = (r and tonumber(r.Time)) or 300
            local doneAt
            -- StartTime is on the player's in-game PlayTime clock (seen: StartTime 4039083 next to
            -- PlaytimeAtLoad 4039197), which is why the blender only runs while you are in game.
            -- PlayTime now = PlaytimeAtLoad + time() since this client joined.
            local playLoad, start = tonumber(stats.PlaytimeAtLoad), tonumber(bs.StartTime)
            local playNow = playLoad and (playLoad + time())
            if playNow and start and playNow >= start - 5 then
                doneAt = os.clock() + (start + unit * count - playNow) + 10
            elseif blenderOrder and blenderOrder.recipe == recipe then
                doneAt = blenderOrder.doneAt
            else
                -- Fallback without PlaytimeAtLoad: collect once it has surely run its full time
                -- since we first saw it
                local key = tostring(bs.StartTime)
                foreignOrderSeen[key] = foreignOrderSeen[key] or os.clock()
                doneAt = foreignOrderSeen[key] + unit * count * blenderTimeFactor + 15
            end
            if os.clock() < doneAt then
                craftNote = string.format("Блендер: %s x%d, ~%d мин", recipe, count, math.ceil((doneAt - os.clock()) / 60))
                return
            end
            local before = eggCount(stats, recipe)
            -- StopOrder hands a finished order over (seen: 1 Glue, 343 s after PlaceOrder, Glue 95 -> 96)
            pcall(function() return bc:InvokeServer("StopOrder") end)
            task.wait(0.6)
            local after = getQuestStats(0)
            local got = eggCount(after, recipe) - before
            if got >= count then
                craftNote = string.format("Блендер: забрали %s x%d", recipe, count)
            else
                -- Not finished yet: StopOrder cancelled it with a refund. Wait longer next time.
                blenderTimeFactor = math.min(4, blenderTimeFactor * 1.5)
                craftNote = string.format("Блендер: %s не был готов (возврат), время x%.1f", recipe, blenderTimeFactor)
            end
            blenderOrder = nil
            refreshStatsNow()
            return
        end

        local item, count, forGoal, missing
        if scythe then
            item, count, forGoal, missing = pickGoalCraft(stats)
        end
        if not item then
            local gi, gc, gg, gm = pickGearCraft(stats)
            if gi then
                item, count, forGoal = gi, gc, gg
            elseif not scythe then
                missing = gm
            end
        end
        if not item then
            craftNote = (missing and missing ~= "") and ("Блендер: не хватает " .. missing) or "Блендер: крафт по цели не нужен"
            return
        end
        local ok, res = pcall(function()
            return bc:InvokeServer("PlaceOrder", { Recipe = item, Count = count })
        end)
        if ok and type(res) == "table" then
            local r = getRecipe(item)
            local unit = (r and tonumber(r.Time)) or 300
            blenderOrder = { recipe = item, count = count, doneAt = os.clock() + unit * count * blenderTimeFactor + 15 }
            craftNote = string.format("Блендер: %s x%d (для %s)", item, count, forGoal)
            state.reason = craftNote
            refreshStatsNow()
        else
            -- Usually a badge requirement (Red Extract needs 3 Mushroom badges)
            craftSkipUntil[item] = os.clock() + 1800
            craftNote = "Блендер: заказ " .. item .. " не принят, пропуск 30 мин"
        end
    end

    -- Blender order and the Dark Scythe goal for the web panel (panel/)
    blenderPanelInfo = function(stats)
        local info = { note = craftNote }
        local bs = stats and type(stats.BlenderState) == "table" and stats.BlenderState or nil
        if bs and bs.Recipe then
            local r = getRecipe(tostring(bs.Recipe))
            local unit = (r and tonumber(r.Time)) or 300
            local count = tonumber(bs.Count) or 1
            local playLoad, start = tonumber(stats.PlaytimeAtLoad), tonumber(bs.StartTime)
            local left = nil
            if playLoad and start then left = math.max(0, start + unit * count - (playLoad + time())) end
            info.order = { recipe = tostring(bs.Recipe), count = count, secondsLeft = left, total = unit * count }
        end
        if darkScytheActive() then
            local totals = type(stats.Totals) == "table" and stats.Totals or {}
            local qpc = type(totals.QuestPoolCounts) == "table" and totals.QuestPoolCounts or {}
            local items = {}
            for _, it in ipairs(DARK_SCYTHE.items) do
                table.insert(items, { key = it.key, have = eggCount(stats, it.key), need = it.amount })
            end
            info.goal = {
                name = DARK_SCYTHE.name,
                honey = tonumber(stats.Honey) or 0, honeyNeed = DARK_SCYTHE.honey,
                quests = tonumber(qpc["Riley Bee"]) or 0, questsNeed = DARK_SCYTHE.rileyQuests,
                items = items,
            }
        end
        return info
    end

    -- One-line progress toward the goal for the menu
    darkScytheSummary = function(stats)
        stats = stats or getClientStats()
        if not stats then return "" end
        local totals = type(stats.Totals) == "table" and stats.Totals or {}
        local qpc = type(totals.QuestPoolCounts) == "table" and totals.QuestPoolCounts or {}
        local parts = {
            string.format("Riley %d/%d", tonumber(qpc["Riley Bee"]) or 0, DARK_SCYTHE.rileyQuests),
            string.format("мёд %s/%s", formatNumber(tonumber(stats.Honey) or 0), formatNumber(DARK_SCYTHE.honey)),
        }
        for _, it in ipairs(DARK_SCYTHE.items) do
            local have = eggCount(stats, it.key)
            if have < it.amount then
                table.insert(parts, string.format("%s %d/%d", it.key, have, it.amount))
            end
        end
        return DARK_SCYTHE.name .. ": " .. table.concat(parts, ", ") .. (craftNote ~= "" and (" | " .. craftNote) or "")
    end
end

local function determinePhaseAndNextGoal(a)
    local bees = a.beeCount
    local phase, nextGoal

    if a.endgame then
        local focus = a.hiveColor and FOCUS_QUEST_BEE[a.hiveColor]
        phase = string.format("Эндгейм: %s пыльца", COLOR_NAMES_RU[a.hiveColor] or "?")
        nextGoal = focus
            and string.format("Повторяющиеся квесты %s, остальные повторяющиеся пропускаем", focus)
            or "Белая пыльца: лучшие белые поля и квесты, без повторяющихся"
        if a.hiveColor == "Red" then
            nextGoal = darkScytheSummary()
        end
        return phase, nextGoal
    end

    if bees < 15 then
        phase = "Фаза 1: Старт (0-15 пчел)"
        if a.tool == "Scooper" or a.tool == "Rake" then
            nextGoal = "Апгрейд палки -> Magnet/Super-Scooper + Black/Mother/Panda Bear"
        elseif bees < 10 then
            nextGoal = "Добить 10 пчел (Basic Eggs) -> открыть Dapper Bear"
        else
            nextGoal = "15 пчел + Golden Rake/Port-O-Hive; Gold Eggs беречь на Honey Mask!"
        end
    elseif bees < 35 then
        phase = "Фаза 2: Мидгейм (15-35 пчел)"
        if a.mask ~= "Honey Mask" and a.mask ~= "Bubble Mask" and a.mask ~= "Diamond Mask" then
            nextGoal = "Porcelain Dipper/Port-O-Hive + Honey Mask (5 Gold Eggs) + Polar Bear нон-стоп"
        elseif bees < 25 then
            nextGoal = "Слоты до 25-30 + Black/Panda/Science Bear (Translators -> Bucko)"
        else
            nextGoal = "Слоты 26-35 (692M) + забрать Diamond Egg под Onett (30 пчел)"
        end
    elseif bees < 45 or a.mask ~= "Diamond Mask" then
        phase = "Фаза 3: Зона 35+ и путь к SSA"
        if a.mask ~= "Diamond Mask" then
            nextGoal = "Скрафтить Diamond Mask + пройти Spirit Bear #10/#20 + Onett #5"
        else
            nextGoal = "40-45 слотов + 29 одаренных обычных -> открыть Star Eggs -> SSA (Guiding Star)"
        end
    else
        phase = "Финал: Fuzzy Alt"
        if a.fuzzyCount < 8 then
            nextGoal = "Роллить Royal Jelly под 10-16+ Fuzzy Bee + апнуть уровень 15+"
        else
            nextGoal = "Фарм/поддержка мейна: Fuzzy Bee 15+ ур., Polar Power 40+, нектары"
        end
    end

    return phase, nextGoal
end

local function assessAccount()
    state.status = "Оценка аккаунта..."
    local honey, pollen, capacity = readStats()
    local hive, beeCount, maxSlots, giftedCount, fuzzyCount = scanHive()
    local tool, bag, mask = scanEquipment()
    local activeQuests, questTargets, mobQuestTargets, feedTargets = scanActiveQuests()

    local a = state.assessment
    a.honey = honey
    a.pollen = pollen
    a.capacity = capacity
    a.hive = hive
    a.beeCount = beeCount
    a.maxSlots = maxSlots
    a.giftedCount = giftedCount
    a.fuzzyCount = fuzzyCount
    a.tool = tool
    a.bag = bag
    a.mask = mask
    a.activeQuests = activeQuests
    a.questTargets = questTargets
    a.mobQuestTargets = mobQuestTargets
    a.feedTargets = feedTargets
    a.hiveColor = detectHiveColor()
    a.endgame = beeCount >= CONFIG.EndgameBees
    -- Blender berries from mobs: Rhino Beetles and Mantises drop blueberries, Ladybugs and
    -- Scorpions strawberries. When the stock is below BerryFromMobsBelow, those mobs are hunted
    -- like a mob quest (same spawner timers and field rules), after the real mob quests.
    if a.endgame and CONFIG.BerryFromMobsBelow and CONFIG.BerryFromMobsBelow > 0 then
        local st = getClientStats()
        local eggs = st and type(st.Eggs) == "table" and st.Eggs or {}
        local need = {}
        for item, mobs in pairs({ Blueberry = { "Rhino Beetle", "Mantis" }, Strawberry = { "Ladybug", "Scorpion" } }) do
            local have = tonumber(eggs[item]) or 0
            if have < CONFIG.BerryFromMobsBelow then
                table.insert(need, string.format("%s %d", item, have))
                for _, mob in ipairs(mobs) do
                    table.insert(mobQuestTargets, {
                        npc = "Блендер", questName = "Ягоды: " .. item, monsterType = mob,
                        repeatable = false, amount = CONFIG.BerryFromMobsBelow, current = have, berries = true,
                    })
                end
            end
        end
        a.berryNeed = table.concat(need, ", ")
    end
    a.questSummary = #activeQuests > 0
        and string.format("%d активн. (%s)", #activeQuests, activeQuests[1])
        or "Нет активных квестов"

    state.phase, a.nextGoal = determinePhaseAndNextGoal(a)
    state.status = "Оценка завершена"
    state.reason = a.nextGoal
end

--------------------------------------------------------------------------------
-- ПРОМОКОДЫ (ТОЛЬКО СТАРТОВЫЕ БЕЗОПАСНЫЕ ИЗ РАЗДЕЛА 1.1)
--------------------------------------------------------------------------------
local function redeemSafeStarterCodes()
    if state.codesRedeemed then return end
    state.codesRedeemed = true
    for _, code in ipairs(SAFE_STARTER_CODES) do
        fireEvent("PromoCodeEvent", code)
        task.wait(0.15)
    end
end

--------------------------------------------------------------------------------
-- ВЫБОР ПОЛЯ, ТЕЛЕПОРТ И СБОР ТОКЕНОВ НА ПОЛЕ (С УВЕЛИЧЕННЫМ MOVESPEED)
--------------------------------------------------------------------------------
local fieldOutlineBox = nil

local function clearFieldOutline()
    if fieldOutlineBox and fieldOutlineBox.Parent then
        fieldOutlineBox:Destroy()
    end
    fieldOutlineBox = nil
    local old = workspace:FindFirstChild("BSS_FuzzyAlt_FieldOutline")
    if old then
        old:Destroy()
    end
end

local function updateFieldOutline(fieldPart)
    clearFieldOutline()
    if not fieldPart or not fieldPart:IsA("BasePart") then return end

    local folder = Instance.new("Folder")
    folder.Name = "BSS_FuzzyAlt_FieldOutline"

    local boxPart = Instance.new("Part")
    boxPart.Name = "Bounds"
    boxPart.Anchored = true
    boxPart.CanCollide = false
    boxPart.CanQuery = false
    boxPart.CanTouch = false
    boxPart.Transparency = 1
    boxPart.Size = Vector3.new(fieldPart.Size.X, 4, fieldPart.Size.Z)
    boxPart.CFrame = fieldPart.CFrame + Vector3.new(0, 1, 0)
    boxPart.Parent = folder

    local sel = Instance.new("SelectionBox")
    sel.Adornee = boxPart
    sel.Color3 = Color3.fromRGB(0, 225, 255)
    sel.LineThickness = 0.12
    sel.SurfaceColor3 = Color3.fromRGB(0, 180, 255)
    sel.SurfaceTransparency = 0.88
    sel.Parent = boxPart

    local halfX = fieldPart.Size.X * 0.5
    local halfZ = fieldPart.Size.Z * 0.5
    local thickness = 0.45
    local edges = {
        { size = Vector3.new(fieldPart.Size.X, thickness, thickness), offset = Vector3.new(0, 2.2, -halfZ) },
        { size = Vector3.new(fieldPart.Size.X, thickness, thickness), offset = Vector3.new(0, 2.2,  halfZ) },
        { size = Vector3.new(thickness, thickness, fieldPart.Size.Z), offset = Vector3.new(-halfX, 2.2, 0) },
        { size = Vector3.new(thickness, thickness, fieldPart.Size.Z), offset = Vector3.new( halfX, 2.2, 0) },
    }
    for i, e in ipairs(edges) do
        local bar = Instance.new("Part")
        bar.Name = "Edge" .. i
        bar.Anchored = true
        bar.CanCollide = false
        bar.CanQuery = false
        bar.CanTouch = false
        bar.Material = Enum.Material.Neon
        bar.Color = Color3.fromRGB(0, 225, 255)
        bar.Size = e.size
        bar.CFrame = fieldPart.CFrame * CFrame.new(e.offset)
        bar.Parent = folder
    end

    folder.Parent = workspace
    fieldOutlineBox = folder
end

local function getFieldPart(fieldName)
    local zones = workspace:FindFirstChild("FlowerZones")
    if not zones then return nil end
    return zones:FindFirstChild(fieldName)
end

local FIELD_BY_BEES = {}
for _, f in ipairs(FIELDS) do
    FIELD_BY_BEES[f.name] = f
end

local BEST_FIELDS_BY_COLOR = {
    White = { "Coconut Field", "Pumpkin Patch", "Pineapple Patch", "Spider Field", "Dandelion Field" },
    Red   = { "Pepper Patch", "Rose Field", "Strawberry Field", "Mushroom Field" },
    Blue  = { "Pine Tree Forest", "Stump Field", "Bamboo Field", "Blue Flower Field" },
}

-- Priority multipliers for quest choice: a higher value lets a harder quest still win.
-- Black Bear first, then the other main bears, then everyone else (1.0)
local NPC_PRIORITY_MULT = {
    ["Black Bear"]   = 2.5,
    ["Mother Bear"]  = 1.8,
    ["Panda Bear"]   = 1.8,
    ["Science Bear"] = 1.8,
    ["Brown Bear"]   = 0.5, -- low priority, same as Polar Bear
    ["Polar Bear"]   = 0.5, -- lowest priority: only when nothing else is close
}

-- Endgame: these bears' quests come last. Their tasks are still done on the way (mobs, pollen
-- when nothing else is close), but they never send the bot to the Ant Challenge on their own:
-- Panda's ant task took a pass while a Riley quest waited to be handed in.
local ENDGAME_LOW_PRIORITY_NPC = { ["Panda Bear"] = true }
local function npcPriorityMult(npc)
    local a = state.assessment
    if a and a.endgame and ENDGAME_LOW_PRIORITY_NPC[npc] then return 0.3 end
    return NPC_PRIORITY_MULT[npc] or 1.0
end

local NPC_QUEST_WEIGHT = {
    ["Black Bear"]   = 100, -- доп. мёд за квесты + яйца (Silver/Gold/Diamond/Mythic)
    ["Science Bear"] = 85,
    ["Mother Bear"]  = 75,
    ["Panda Bear"]   = 70,
    ["Spirit Bear"]  = 70,
    ["Dapper Bear"]  = 65,
    ["Polar Bear"]   = 10,
    ["Onett"]        = 55,
    ["Brown Bear"]   = 40,
}

-- Mobs that cannot be dodged reliably: leave the field instead.
-- untilBees = bee count from which the mob is fought normally (math.huge = always avoid)
local DEADLY_MOBS = {
    -- Werewolf is fought now (hop dodge, see hopDodgeStep): 250 HP, killed in 28 s at 18 bees
    { pat = "king beetle",  untilBees = CONFIG.AvoidDeadlyMobsUntilBees },
    { pat = "tunnel bear",  untilBees = CONFIG.AvoidDeadlyMobsUntilBees },
    { pat = "coconut crab", untilBees = 45 },
    -- Stump Snail is not here: it never attacks the player, and avoiding its field kept
    -- Black Bear's "Solo On The Stump" (1M Stump pollen) waiting for good
}
local fieldAvoidUntil = {}
local avoidLog = {}

local function isDeadlyMob(mobName)
    local low = string.lower(tostring(mobName or ""))
    local bees = state.assessment.beeCount
    for _, d in ipairs(DEADLY_MOBS) do
        if bees < d.untilBees and string.find(low, d.pat, 1, true) then return true end
    end
    return false
end

-- Mob model name plus any type hints (Humanoid.DisplayName, MonsterType value)
local function getMobTypeName(m)
    local parts = { m.Name }
    local hum = m:FindFirstChildOfClass("Humanoid")
    if hum then table.insert(parts, hum.DisplayName) end
    local mt = m:FindFirstChild("MonsterType")
    if mt and mt:IsA("ValueBase") then table.insert(parts, tostring(mt.Value)) end
    return table.concat(parts, " ")
end

-- Live scan of workspace.Monsters: returns the closest alive deadly mob within radius of pos
local function findDeadlyMobNear(pos, radius)
    local monsters = workspace:FindFirstChild("Monsters")
    if not monsters then return nil end
    local best, bestDist, bestName = nil, radius, nil
    for _, m in ipairs(monsters:GetChildren()) do
        local name = getMobTypeName(m)
        if isDeadlyMob(name) then
            local hum = m:FindFirstChildOfClass("Humanoid")
            if not (hum and hum.Health <= 0) then
                local root = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart")
                if root then
                    local d = (Vector3.new(root.Position.X, 0, root.Position.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude
                    if d < bestDist then
                        best, bestDist, bestName = m, d, m.Name
                    end
                end
            end
        end
    end
    return best, bestDist, bestName
end

-- True if a deadly mob is alive on or next to the field
local function isFieldThreatened(fieldName)
    local fp = getFieldPart(fieldName)
    if not fp then return false end
    local r = math.max(fp.Size.X, fp.Size.Z) * 0.5 + 60
    return findDeadlyMobNear(fp.Position, r) ~= nil
end

local function isFieldAvoided(fieldName)
    local t = fieldAvoidUntil[fieldName]
    return t ~= nil and os.clock() < t
end

-- Name of a deadly mob whose spawner next to this field is ready (defined after getFieldMonsterTimers)
local deadlySpawnReadyAt

local function isFieldUnlocked(fieldName, bees)
    local f = FIELD_BY_BEES[fieldName]
    return f and bees >= f.bees and getFieldPart(fieldName) ~= nil
        and not isFieldAvoided(fieldName) and not isFieldThreatened(fieldName)
        and not (deadlySpawnReadyAt and deadlySpawnReadyAt(fieldName))
end

local function isStumpSnailAlive()
    local monsters = workspace:FindFirstChild("Monsters")
    if monsters then
        for _, m in ipairs(monsters:GetChildren()) do
            if string.find(string.lower(m.Name), "stump snail", 1, true) then
                return true
            end
        end
    end
    local spawners = workspace:FindFirstChild("MonsterSpawners")
    local sp = spawners and spawners:FindFirstChild("StumpSnail")
    if sp then
        local att = sp:FindFirstChild("TimerAttachment") or sp:FindFirstChild("Attachment")
        local lbl = att and att:FindFirstChildWhichIsA("TextLabel", true)
        if lbl and lbl.Visible and lbl.Text ~= "" and string.find(lbl.Text, "%d+:%d+") then
            return false
        end
        local stats = getClientStats()
        local mtimes = (stats and type(stats.MonsterTimes) == "table") and stats.MonsterTimes or {}
        local lastKill = tonumber(mtimes["StumpSnail"]) or 0
        local cdObj = sp:FindFirstChild("Cooldown")
        local cooldown = (cdObj and tonumber(cdObj.Value)) or 345600
        local srvNow = math.floor(workspace:GetServerTimeNow())
        return (lastKill + cooldown) - srvNow <= 0
    end
    return true
end

local questProgressSeen = {}
local questStallUntil = {}

-- Time spent away from the quest field (converting at the hive, hunting quest mobs) must not
-- count towards the 180 s "no progress" stall. Converting a 187K bag took over a minute live,
-- which stalled the Cactus quest and sent the bot to Pine Tree Forest by the phase fallback.
local function pauseQuestStallClock(seconds)
    for _, seen in pairs(questProgressSeen) do
        seen.since += seconds
    end
end
local lockedQuestKey = nil

-- Best fields per hive colour, best first (only unlocked ones are used)
local COLOR_FARM_FIELDS = {
    Red   = { "Pepper Patch", "Rose Field", "Strawberry Field", "Mushroom Field" },
    Blue  = { "Pine Tree Forest", "Stump Field", "Bamboo Field", "Blue Flower Field" },
    White = { "Coconut Field", "Pumpkin Patch", "Pineapple Patch", "Spider Field" },
}

local function chooseBestField()
    local bees = state.assessment.beeCount
    local targets = state.assessment.questTargets or {}

    -- 1. Квесты на пыльцу: сначала самые лёгкие (меньше всего осталось собрать),
    --    но основные медведи (особенно Black Bear) получают множитель приоритета.
    --    Квест без прогресса 3 минуты откладывается на 5 минут, чтобы не зацикливаться.
    local now = os.clock()
    local cap = math.max(tonumber(state.assessment.capacity) or 0, 200)
    local bestField, bestReason, bestCost, bestKey = nil, nil, math.huge, nil
    local blockedQuestNote = nil
    local lockedCost, lockedField, lockedReason = nil, nil, nil
    -- Why each quest target was or was not taken, readable as State.questPick when a quest
    -- seems ignored (an easy Polar Bear field task once lost to plain colour farming unexplained)
    local pickLog = {}
    state.questPick = pickLog
    for _, qt in ipairs(targets) do
        if qt.canComplete or not qt.key or isQuestSkipped(qt) then
            table.insert(pickLog, string.format("%s: %s", tostring(qt.key),
                qt.canComplete and "готов к сдаче" or "пропущен (эндгейм/NPC)"))
        end
        if not qt.canComplete and qt.key and not isQuestSkipped(qt) then
            local seen = questProgressSeen[qt.key]
            if not seen or (qt.current or 0) > seen.value then
                questProgressSeen[qt.key] = { value = qt.current or 0, since = now }
            elseif qt.key == lockedQuestKey and now - seen.since > 180 then
                questStallUntil[qt.key] = now + 300
                questProgressSeen[qt.key] = nil
                lockedQuestKey = nil
            end

            local stalled = questStallUntil[qt.key] and now < questStallUntil[qt.key]
            local candField, descTag = nil, nil
            if not stalled then
                if qt.zone and isFieldUnlocked(qt.zone, bees) then
                    candField = qt.zone
                    descTag = qt.zone
                elseif qt.color and BEST_FIELDS_BY_COLOR[qt.color] then
                    for _, fname in ipairs(BEST_FIELDS_BY_COLOR[qt.color]) do
                        if isFieldUnlocked(fname, bees) and not (fname == "Stump Field" and isStumpSnailAlive()) then
                            candField = fname
                            descTag = qt.color .. " Pollen -> " .. fname
                            break
                        end
                    end
                end
            end

            local why
            if stalled then
                why = string.format("нет прогресса, отложен ещё %d с", math.floor(questStallUntil[qt.key] - now))
            elseif candField then
                why = "кандидат: " .. candField
            elseif qt.zone then
                local fb = FIELD_BY_BEES[qt.zone]
                why = (not fb and "поле неизвестно")
                    or (bees < fb.bees and ("нужно пчёл: " .. fb.bees))
                    or (isFieldAvoided(qt.zone) and "поле временно избегается")
                    or (isFieldThreatened(qt.zone) and "опасный моб у поля")
                    or (deadlySpawnReadyAt(qt.zone) and ("готов спавн " .. tostring(deadlySpawnReadyAt(qt.zone))))
                    or "поле не найдено"
            else
                why = "нет поля для цвета " .. tostring(qt.color)
            end
            table.insert(pickLog, string.format("%s: %s", qt.key, why))
            if not candField and not stalled and qt.zone and deadlySpawnReadyAt(qt.zone) then
                blockedQuestNote = string.format("Квест %s (%s) ждёт: на %s готов спавн %s",
                    qt.npc, qt.questName, qt.zone, deadlySpawnReadyAt(qt.zone))
            end
            if candField then
                local remaining = math.max(0, (qt.amount or 0) - (qt.current or 0))
                -- Difficulty = how many full bags are still needed (+0.5 for the trip)
                local fills = remaining / cap + 0.5
                local mult = npcPriorityMult(qt.npc)
                local a = state.assessment
                if a.endgame and a.hiveColor and FOCUS_QUEST_BEE[a.hiveColor] == qt.npc then
                    mult = 3.0
                end
                if (qt.honeyReward or 0) > 0 then
                    mult += 0.2
                end
                local cost = fills / mult
                local honeyNote = (qt.honeyReward and qt.honeyReward > 0)
                    and (" (+" .. formatNumber(qt.honeyReward) .. " мёда)")
                    or ""
                local reason = string.format("Квест %s: %s [%s] осталось %s%s",
                    qt.npc, qt.questName, descTag, formatNumber(remaining), honeyNote)
                if qt.key == lockedQuestKey then
                    lockedCost, lockedField, lockedReason = cost, candField, reason
                end
                if cost < bestCost then
                    bestCost, bestField, bestReason, bestKey = cost, candField, reason, qt.key
                end
            end
        end
    end
    -- Keep the current quest unless another one is clearly easier (prevents flipping between fields)
    if lockedCost and lockedCost <= bestCost * 1.5 then
        return lockedField, lockedReason
    end
    if bestField then
        lockedQuestKey = bestKey
        return bestField, bestReason
    end
    lockedQuestKey = nil

    -- 2. Иначе лучшее открытое поле по стратегии Fuzzy Alt (ранний синий / оптимальный фарм)
    local preferredOrder
    local phaseReason
    if bees >= 35 then
        preferredOrder = { "Pine Tree Forest", "Mountain Top Field", "Pumpkin Patch", "Coconut Field" }
        phaseReason = "Фаза 3 (35+ пчел): синий/основной фарм под Diamond Mask и SSA"
    elseif bees >= 25 then
        preferredOrder = { "Mountain Top Field", "Pine Tree Forest", "Pumpkin Patch", "Bamboo Field" }
        phaseReason = "Фаза 2 (25+ пчел): максимальный фарм меда на слоты 26-35"
    elseif bees >= 15 then
        preferredOrder = { "Pine Tree Forest", "Pumpkin Patch", "Cactus Field", "Bamboo Field" }
        phaseReason = "Фаза 2 (15+ пчел): ранний синий фарм и подготовка к Honey/Bubble Mask"
    elseif bees >= 5 then
        preferredOrder = { "Bamboo Field", "Spider Field", "Strawberry Field", "Blue Flower Field" }
        phaseReason = "Фаза 1 (5+ пчел): быстрый разгон меда на Bamboo/Spider"
    else
        preferredOrder = { "Blue Flower Field", "Clover Field", "Dandelion Field", "Sunflower Field" }
        phaseReason = "Фаза 1 (старт): безопасный фарм на начальных полях"
    end

    local hc = state.assessment.hiveColor
    if hc and COLOR_FARM_FIELDS[hc] then
        preferredOrder = COLOR_FARM_FIELDS[hc]
        phaseReason = string.format("Пыльца: %s — лучшее открытое поле этого цвета", COLOR_NAMES_RU[hc] or hc)
    end

    if blockedQuestNote then
        phaseReason = blockedQuestNote .. " | " .. phaseReason
    end
    for _, fname in ipairs(preferredOrder) do
        for _, f in ipairs(FIELDS) do
            if f.name == fname and isFieldUnlocked(fname, bees) then
                return fname, phaseReason
            end
        end
    end

    for _, fname in ipairs({ "Sunflower Field", "Dandelion Field", "Clover Field", "Blue Flower Field", "Mushroom Field" }) do
        if isFieldUnlocked(fname, bees) then
            return fname, "Запасное поле (основные заняты опасными мобами)"
        end
    end
    return "Sunflower Field", "Запасное стартовое поле"
end

local function getFieldMonsterTimers(fieldPart)
    local spawners = workspace:FindFirstChild("MonsterSpawners")
    if not spawners or not fieldPart then return 0, math.huge, "" end

    local stats = getClientStats()
    local mtimes = (stats and type(stats.MonsterTimes) == "table") and stats.MonsterTimes or {}
    local now = os.time()
    local readyCount = 0
    local minLeft = math.huge
    local names = {}
    local maxR = math.max(fieldPart.Size.X, fieldPart.Size.Z) * 0.65

    for _, sp in ipairs(spawners:GetChildren()) do
        local terr = sp:FindFirstChild("Territory")
        local zone = sp:FindFirstChild("Zone")
        local onField = (terr and terr:IsA("ObjectValue") and terr.Value == fieldPart)
            or (zone and zone:IsA("ObjectValue") and zone.Value == fieldPart)
        -- Matched by distance on purpose: WerewolfCave (territory WerewolfPlateau) is 72-76 studs
        -- from Cactus and Pumpkin, and Werewolf spawned there as soon as the bot stood in Cactus,
        -- then chased it to Pine Tree Forest (seen live, 18 bees).
        -- A spawner whose territory is its own Part (King Beetle lair under Clover, Y 0-26, field at 31.6)
        -- only spawns when the player is inside that Part: skip it unless the field's standing point is in it.
        local tv = terr and terr:IsA("ObjectValue") and terr.Value
        local ownTerritory = tv and tv ~= fieldPart and tv:IsA("BasePart")
        if not onField and ownTerritory then
            local p = tv.CFrame:PointToObjectSpace(fieldPart.Position + Vector3.new(0, 4, 0))
            local h = tv.Size * 0.5
            if math.abs(p.X) <= h.X and math.abs(p.Y) <= h.Y and math.abs(p.Z) <= h.Z then
                onField = true
            end
        elseif not onField then
            local spPos = sp:IsA("BasePart") and sp.Position
                or (sp:FindFirstChild("Attachment") and sp.Attachment:IsA("Attachment") and sp.Attachment.WorldPosition)
            if spPos and (spPos - fieldPart.Position).Magnitude <= maxR then
                onField = true
            end
        end

        if onField then
            local cdObj = sp:FindFirstChild("Cooldown")
            local mtObj = sp:FindFirstChild("MonsterType")
            local cooldown = (cdObj and tonumber(cdObj.Value)) or 300
            local lastKill = tonumber(mtimes[sp.Name]) or 0
            local left = (lastKill + cooldown) - now
            if left <= 0 then
                readyCount += 1
                table.insert(names, (mtObj and tostring(mtObj.Value)) or sp.Name)
            elseif left < minLeft then
                minLeft = left
            end
        end
    end

    return readyCount, minLeft, table.concat(names, ", ")
end

-- Checked before travelling: standing in the field is enough to spawn the mob
deadlySpawnReadyAt = function(fieldName)
    local fp = getFieldPart(fieldName)
    if not fp then return nil end
    local _, _, names = getFieldMonsterTimers(fp)
    for raw in string.gmatch(names or "", "[^,]+") do
        local name = string.gsub(raw, "^%s+", "")
        if isDeadlyMob(name) then
            return name
        end
    end
    return nil
end

-- Flat distance from point p to segment a-b
local function distToSegmentFlat(p, a, b)
    local pf = Vector3.new(p.X, 0, p.Z)
    local af = Vector3.new(a.X, 0, a.Z)
    local bf = Vector3.new(b.X, 0, b.Z)
    local ab = bf - af
    local len2 = ab:Dot(ab)
    if len2 < 1e-4 then
        return (pf - af).Magnitude
    end
    local t = math.clamp((pf - af):Dot(ab) / len2, 0, 1)
    return (pf - (af + ab * t)).Magnitude
end

-- Hitbox size per mob model (cached): half of the widest horizontal extent
local mobRadiusCache = setmetatable({}, { __mode = "k" })

local function getMobRadius(m, rootPart)
    local cached = mobRadiusCache[m]
    if cached then return cached end
    local r = 3
    local ok, size = pcall(function()
        if m:IsA("Model") then return m:GetExtentsSize() end
        return rootPart.Size
    end)
    if ok and size then
        r = math.clamp(math.max(size.X, size.Z) * 0.5, 2, 30)
    end
    mobRadiusCache[m] = r
    return r
end

-- How far point pt is from a mob's attack zone: current body, predicted body and the lunge path between them,
-- minus the extra size of big mobs. Normalized so that a small mob (radius 3) gives plain center distance.
local function threatClearance(pt, th)
    local d1 = (Vector3.new(pt.X, 0, pt.Z) - Vector3.new(th.pos.X, 0, th.pos.Z)).Magnitude
    local d2 = (Vector3.new(pt.X, 0, pt.Z) - Vector3.new(th.predPos.X, 0, th.predPos.Z)).Magnitude
    local d3 = distToSegmentFlat(pt, th.pos, th.lungePos)
    return math.min(d1, d2, d3) - th.pad
end

local function getFieldThreats(fieldPart, playerPos, prevMobPositions, dt)
    local monsters = workspace:FindFirstChild("Monsters")
    if not monsters or not fieldPart then return {} end

    local threats = {}
    local pFlat = Vector3.new(playerPos.X, 0, playerPos.Z)
    local maxFieldDist = math.max(fieldPart.Size.X, fieldPart.Size.Z) * 0.75 + 25

    for _, m in ipairs(monsters:GetChildren()) do
        local mRoot = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart")
        local mHum = m:FindFirstChildOfClass("Humanoid")
        local isDead = mHum and mHum.Health <= 0
        if mRoot and not isDead then
            local mPos = mRoot.Position
            if (mPos - fieldPart.Position).Magnitude <= maxFieldDist then
                local vel = mRoot.AssemblyLinearVelocity
                if vel.Magnitude < 0.5 and prevMobPositions[m] and dt and dt > 0 then
                    vel = (mPos - prevMobPositions[m]) / dt
                end
                prevMobPositions[m] = mPos

                local velFlat = Vector3.new(vel.X, 0, vel.Z)
                local predPos = mPos + velFlat * 0.55
                local mFlat = Vector3.new(mPos.X, 0, mPos.Z)
                local predFlat = Vector3.new(predPos.X, 0, predPos.Z)
                local dist = (pFlat - mFlat).Magnitude
                local predDist = (pFlat - predFlat).Magnitude
                -- Speed component directed at the player (positive = mob is charging us)
                local toPlayer = pFlat - mFlat
                local closing = (toPlayer.Magnitude > 0.1) and velFlat:Dot(toPlayer.Unit) or 0
                -- Big mobs (Rhino, Mantis, Werewolf...) hit much farther than their center point
                local radius = getMobRadius(m, mRoot)
                local pad = math.max(0, radius - 3) + 2
                -- Where the mob ends up if it keeps charging for 1.1 s (attack lunge)
                local lungePos = mPos + velFlat * 1.1
                local lungeDist = distToSegmentFlat(pFlat, mPos, lungePos)
                dist = dist - pad
                predDist = math.min(predDist, lungeDist) - pad

                table.insert(threats, {
                    model = m,
                    name = m.Name,
                    pos = mPos,
                    predPos = predPos,
                    look = mRoot.CFrame.LookVector,
                    speed = velFlat.Magnitude,
                    dist = dist,
                    predDist = predDist,
                    closing = closing,
                    radius = radius,
                    pad = pad,
                    lungePos = lungePos,
                })
            end
        end
    end

    table.sort(threats, function(a, b)
        return math.min(a.dist, a.predDist) < math.min(b.dist, b.predDist)
    end)
    return threats
end

local function isNearThreat(pos, threats, safeRadius)
    if not threats or #threats == 0 then return false end
    local pFlat = Vector3.new(pos.X, 0, pos.Z)
    for _, th in ipairs(threats) do
        if threatClearance(pFlat, th) < safeRadius then
            return true
        end
    end
    return false
end

-- True if the straight run from a to b does not pass near any mob (current or predicted position)
local function isPathSafe(a, b, threats, radius)
    for _, th in ipairs(threats or {}) do
        local r = radius + th.pad
        if distToSegmentFlat(th.pos, a, b) < r
            or distToSegmentFlat(th.predPos, a, b) < r
            or distToSegmentFlat(th.lungePos, a, b) < r
        then
            return false
        end
    end
    return true
end

local lastDodgeDir = nil

-- Samples 16 directions x 3 distances inside the field and picks the point
-- farthest from all mobs, whose path does not cross a mob, preferring the previous direction
local function computeDodgePoint(fieldPart, playerPos, threats)
    local fieldCF = fieldPart.CFrame
    local maxX = math.max(4, fieldPart.Size.X * 0.5 - 5)
    local maxZ = math.max(4, fieldPart.Size.Z * 0.5 - 5)

    local bestPt, bestScore, bestDir = nil, -math.huge, nil
    for i = 0, 15 do
        local ang = (i / 16) * math.pi * 2
        local dir = Vector3.new(math.cos(ang), 0, math.sin(ang))
        for _, dist in ipairs({ 14, 22, 30 }) do
            local cand = playerPos + dir * dist
            local rel = fieldCF:PointToObjectSpace(cand)
            if math.abs(rel.X) <= maxX and math.abs(rel.Z) <= maxZ then
                local pt = fieldCF:PointToWorldSpace(Vector3.new(rel.X, 2, rel.Z))
                local minD = math.huge
                for _, th in ipairs(threats) do
                    minD = math.min(minD, threatClearance(pt, th))
                end
                local score = math.min(minD, 45)
                -- Never pick a point inside or right next to a hitbox
                if minD < 10 then
                    score -= 60
                end
                if not isPathSafe(playerPos, pt, threats, 8) then
                    score -= 30
                end
                -- Edge penalty: being pinned to the field border means no room for the next dodge
                local edge = math.min(maxX - math.abs(rel.X), maxZ - math.abs(rel.Z))
                if edge < 8 then
                    score -= (8 - edge) * 1.5
                end
                -- Keep the previous direction to avoid jittering back and forth
                if lastDodgeDir then
                    score += dir:Dot(lastDodgeDir) * 4
                end
                if score > bestScore then
                    bestScore, bestPt, bestDir = score, pt, dir
                end
            end
        end
    end

    if bestPt then
        lastDodgeDir = bestDir
        return bestPt
    end
    return fieldCF.Position + Vector3.new(0, 2, 0)
end

local function isTokenValid(token, fieldPart, ignoredTokens, now)
    if not token or not token.Parent then return false end
    if not token:IsA("BasePart") then return false end
    -- Одноразовые/уже собранные токены висят с Transparency ~0.70
    if token.Transparency >= 0.3 then return false end
    if ignoredTokens then
        local untilTime = ignoredTokens[token]
        if untilTime and (now or os.clock()) < untilTime then
            return false
        end
    end
    local rel = fieldPart.CFrame:PointToObjectSpace(token.Position)
    local halfX = fieldPart.Size.X * 0.5 + 3
    local halfZ = fieldPart.Size.Z * 0.5 + 3
    return math.abs(rel.X) <= halfX
        and math.abs(rel.Z) <= halfZ
        and rel.Y >= -3
        and rel.Y <= 12
end

-- True if pos is within `radius` studs (flat) of the spawner of a mob we must avoid,
-- e.g. the Werewolf cave on the east edge of Cactus and Pumpkin: walking in spawns it.
local function isNearDeadlySpawner(pos, radius)
    local spawners = workspace:FindFirstChild("MonsterSpawners")
    if not spawners then return false end
    for _, sp in ipairs(spawners:GetChildren()) do
        local mt = sp:FindFirstChild("MonsterType")
        local name = (mt and mt:IsA("StringValue") and mt.Value) or sp.Name
        if isDeadlyMob(name) then
            local spPos = sp:IsA("BasePart") and sp.Position
                or (sp:FindFirstChild("Attachment") and sp.Attachment:IsA("Attachment") and sp.Attachment.WorldPosition)
            if spPos and (Vector3.new(spPos.X, 0, spPos.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude < radius then
                return true
            end
        end
    end
    return false
end

local function findNearestToken(fieldPart, ignoredTokens, threats)
    local collectibles = workspace:FindFirstChild("Collectibles")
    if not collectibles then return nil end
    local _, root, _ = getCharacter()
    if not root then return nil end

    local bestToken = nil
    local bestDist = math.huge
    local rootPos = root.Position
    local now = os.clock()

    for _, token in ipairs(collectibles:GetChildren()) do
        if isTokenValid(token, fieldPart, ignoredTokens, now)
            and not isNearThreat(token.Position, threats, 18)
            and isPathSafe(rootPos, token.Position, threats, 11)
            and not isNearDeadlySpawner(token.Position, 30)
        then
            local distFromPlayer = (token.Position - rootPos).Magnitude
            if distFromPlayer < bestDist then
                bestDist = distFromPlayer
                bestToken = token
            end
        end
    end
    return bestToken, bestDist
end

local function activateTool()
    local char = player.Character
    if not char then return end
    local tool = char:FindFirstChildWhichIsA("Tool")
    if tool then
        pcall(function() tool:Activate() end)
    end
    fireEvent("ToolCollect")
end

local lastBalloonTrip = 0

-- Pollen in the hive balloon (server stats; the client cache lags)
local function getBalloonPollen(maxAge)
    local st = getQuestStats(maxAge)
    local hb = st and type(st.HiveBalloon) == "table" and st.HiveBalloon
    return hb and tonumber(hb.Pollen) or 0
end

local function balloonTripDue()
    -- Off by default: the balloon is deflated only on a normal trip with a full backpack
    if not CONFIG.DeflateBalloon or not CONFIG.BalloonSeparateTrips then return false end
    if os.clock() - lastBalloonTrip < CONFIG.BalloonTripMinutes * 60 then return false end
    local cap = tonumber(state.assessment.capacity) or 0
    return cap > 0 and getBalloonPollen() > cap * CONFIG.BalloonTripBags
end

local function convertPollenAtHive()
    local hive = state.assessment.hive or claimFreeHiveIfNeeded()
    if not hive then
        state.status = "Нет свободного улья!"
        task.wait(2)
        return
    end
    state.assessment.hive = hive
    local hiveCF = getHiveCFrame(hive)
    if not hiveCF then return end

    state.status = "Телепорт к улью (конвертация)"
    local bagFull = (tonumber(state.assessment.capacity) or 0) > 0
        and (tonumber(state.assessment.pollen) or 0) >= state.assessment.capacity * CONFIG.BackpackFillThreshold
    state.reason = bagFull
        and string.format("Рюкзак заполнен (%s/%s) — конвертация мёда в улье",
            formatNumber(state.assessment.pollen), formatNumber(state.assessment.capacity))
        or "Летим сдувать шарик (рюкзак почти пуст, шарик большой)"
    teleportTo(hiveCF)
    task.wait(0.35)
    fireEvent("PlayerHiveCommand", "ToggleHoneyMaking")

    local deadline = os.clock() + 45
    local lastHoney, _, _ = readStats()
    local zeroPollenSince = nil
    local lastHoneyGainAt = os.clock()

    while state.alive and state.running and os.clock() < deadline do
        local honey, pollen, capacity = readStats()
        state.assessment.honey = honey
        state.assessment.pollen = pollen
        state.assessment.capacity = capacity

        if honey > lastHoney then
            lastHoney = honey
            lastHoneyGainAt = os.clock()
        end

        if pollen <= 0 then
            zeroPollenSince = zeroPollenSince or os.clock()
            -- Ждём, пока пчёлы полностью завершат переработку и мёд перестанет прибавляться
            if (os.clock() - zeroPollenSince >= 2.5) and (os.clock() - lastHoneyGainAt >= 2.2) then
                break
            end
        else
            zeroPollenSince = nil
        end

        -- Если далеко от улья (упал/сдвинуло), телепорт обратно
        local _, root, _ = getCharacter()
        if root and (root.Position - hiveCF.Position).Magnitude > 14 then
            teleportTo(hiveCF)
            task.wait(0.3)
            fireEvent("PlayerHiveCommand", "ToggleHoneyMaking")
        end
        task.wait(0.35)
    end

    -- Stay for the balloon: it only converts while honey making is on at the hive
    if CONFIG.DeflateBalloon and state.alive and state.running then
        lastBalloonTrip = os.clock()
        local start = os.clock()
        local best = getBalloonPollen(0)
        local bestAt = os.clock()
        local cap = tonumber(state.assessment.capacity) or 0
        while state.alive and state.running and best > math.max(cap * 0.02, 1)
            and os.clock() - start < CONFIG.BalloonMaxSeconds
        do
            state.status = "Сдуваем шарик"
            state.reason = string.format("В шарике %s пыльцы", formatNumber(best))
            task.wait(3)
            local b = getBalloonPollen(0)
            if b < best then
                best, bestAt = b, os.clock()
            elseif os.clock() - bestAt > 20 then
                break -- not going down any more (honey making got switched off?)
            end
            local _, root = getCharacter()
            if root and (root.Position - hiveCF.Position).Magnitude > 14 then
                teleportTo(hiveCF)
                task.wait(0.3)
                fireEvent("PlayerHiveCommand", "ToggleHoneyMaking")
            end
        end
    end
    task.wait(0.3)
end

local function interactWithQuestNPCs()
    local stats = getQuestStats(0)
    local qmod = getQuestsModule()
    if not stats or not qmod then return end

    -- A pool quest whose requirements no longer hold can never be handed in: Brown Bear's
    -- "Bamboo Field 2" needs fewer than 15 bees and stays Ongoing forever at 18. It must not stop
    -- us from asking that NPC for a quest from its other pool ("Brown Bear 2").
    local function blocksNpc(qdef, qname)
        if not (qdef and qdef.Repeatable) then return true end
        local okR, reqOk = pcall(function() return qmod:CheckRequirements(qname, stats) end)
        return not okR or reqOk ~= false
    end

    local activeNpcs = {}
    local completedAny = false
    for _, aq in ipairs((stats.Quests and stats.Quests.Active) or {}) do
        local okDef, qdef = pcall(function() return qmod:Get(aq.Name) end)
        local npc = (okDef and qdef and qdef.NPC) or nil
        if isQuestReady(qmod, aq.Name, stats) then
            state.status = "Сдача квеста: " .. tostring(aq.Name)
            state.reason = string.format("Сдаём выполненный квест %s (%s)", tostring(aq.Name), tostring(npc or "NPC"))
            fireEvent("CompleteQuest", aq.Name)
            if npc then
                fireEvent("CompleteQuestFromPool", npc)
            end
            completedAny = true
            task.wait(0.25)
        elseif npc and blocksNpc(qdef, aq.Name) then
            activeNpcs[npc] = true
        end
    end

    if completedAny then
        task.wait(0.35)
        stats = getQuestStats(0) or stats
        activeNpcs = {}
        for _, aq in ipairs((stats.Quests and stats.Quests.Active) or {}) do
            local okDef, qdef = pcall(function() return qmod:Get(aq.Name) end)
            if okDef and qdef and qdef.NPC and blocksNpc(qdef, aq.Name) then
                activeNpcs[qdef.NPC] = true
            end
        end
    end

    -- Берём новый квест только у тех NPC, от которых сейчас нет активного квеста
    local completedSet = {}
    for _, qn in ipairs((stats.Quests and stats.Quests.Completed) or {}) do
        completedSet[qn] = true
    end

    local okAll, allQuests = pcall(function() return qmod:GetAllQuests() end)
    for _, npcInfo in ipairs(QUEST_NPC_PRIORITY) do
        if not state.running or not state.alive then return end
        if not isIgnoredQuestNpc(npcInfo.name)
            and state.assessment.beeCount >= npcInfo.minBees and not activeNpcs[npcInfo.name]
        then
            local took = false
            if okAll and type(allQuests) == "table" then
                for _, q in pairs(allQuests) do
                    if type(q) == "table" and q.NPC == npcInfo.name and not q.Repeatable and not completedSet[q.Name] then
                        local okReq, req = pcall(function() return qmod:CheckRequirements(q.Name, stats) end)
                        if okReq and req then
                            state.status = "Новый квест: " .. npcInfo.name
                            state.reason = string.format("Берём квест %s у %s", tostring(q.Name), npcInfo.name)
                            fireEvent("GiveQuest", q.Name)
                            took = true
                            task.wait(0.25)
                            break
                        end
                    end
                end
            end
            local a = state.assessment
            local focus = a.endgame and a.hiveColor and FOCUS_QUEST_BEE[a.hiveColor]
            if not took and (not focus or npcInfo.name == focus) then
                fireEvent("GiveQuestFromPool", npcInfo.name)
            end
        end
    end
end

-- Which shop actually sells the item (workspace.Shops.<Shop>.Items.<Item>)
local function findShopFor(itemName, fallback)
    local shops = workspace:FindFirstChild("Shops")
    if shops then
        for _, sh in ipairs(shops:GetChildren()) do
            local items = sh:FindFirstChild("Items")
            if items and items:FindFirstChild(itemName) then
                return sh.Name
            end
        end
    end
    return fallback
end

-- Basic Egg price from the game (it grows with bee count: 918,857 honey at 18 bees)
local itemPackagesMod = nil
local function getItemPackages()
    if not itemPackagesMod then
        local m = ReplicatedStorage:FindFirstChild("ItemPackages")
        local ok, mod = pcall(require, m)
        if ok and type(mod) == "table" then itemPackagesMod = mod end
    end
    return itemPackagesMod
end

-- Honey price of one item from ItemPackages.GetCost, or nil
local function getItemHoneyCost(itemType, category, stats)
    local mod = getItemPackages()
    if not mod or type(mod.GetCost) ~= "function" then return nil end
    local ok, cost = pcall(mod.GetCost, { Type = itemType, Category = category, Amount = 1 }, stats)
    if ok and type(cost) == "table" and cost.Category == "Honey" then
        return tonumber(cost.Amount)
    end
    return nil
end

-- Badge requirements (Badge Bearer's Guild sprinklers) are checked by the game's own CanPurchase
local function canPurchaseItem(itemType, category, stats)
    local mod = getItemPackages()
    if not mod or type(mod.CanPurchase) ~= "function" then return true end
    local ok, res = pcall(mod.CanPurchase, { Type = itemType, Category = category, Amount = 1 }, stats)
    return not ok or res ~= false
end

local function getBasicEggCost(stats)
    return getItemHoneyCost("Basic", "Eggs", stats)
end

-- Inventory lookup that tolerates naming differences ("Sunflower Seed" vs "SunflowerSeed")
local function findInventoryItem(stats, itemKey)
    local eggs = stats and type(stats.Eggs) == "table" and stats.Eggs or {}
    local want = string.lower((string.gsub(itemKey, "%s", "")))
    for k, v in pairs(eggs) do
        local norm = string.lower((string.gsub(tostring(k), "%s", "")))
        if norm == want or norm == want .. "s" then
            return tostring(k), tonumber(v) or 0
        end
    end
    return itemKey, 0
end

local function getAnyBeeCell()
    local hive = state.assessment.hive or findPlayerHive()
    local cells = hive and hive:FindFirstChild("Cells")
    if not cells then return nil end
    for _, cell in ipairs(instanceChildren(cells)) do
        local beeType = cell:FindFirstChild("BeeType")
        local cellType = cell:FindFirstChild("CellType")
        local bName = (beeType and tostring(beeType.Value)) or (cellType and tostring(cellType.Value)) or ""
        local col = cell:FindFirstChild("CellX")
        local row = cell:FindFirstChild("CellY")
        if bName ~= "" and bName ~= "Empty" and col and row then
            return col.Value, row.Value
        end
    end
    return nil
end

-- Cell contents: CellType holds "Empty", "BasicBee", "FireBee", ...
local function cellBeeName(cell)
    local beeType = cell:FindFirstChild("BeeType")
    local cellType = cell:FindFirstChild("CellType")
    return (beeType and tostring(beeType.Value)) or (cellType and tostring(cellType.Value)) or ""
end

-- Common bees that are fine to reroll with Royal Jelly (lower index = rerolled first)
local REROLL_ORDER = {
    "Basic", "Bomber", "Brave", "Bumble", "Cool", "Hasty", "Looker", "Rad", "Rascal", "Stubborn",
    "Bubble", "Bucko", "Commander", "Demo", "Exhausted", "Fire", "Frosty", "Honey", "Rage", "Riley", "Shocked",
}
local REROLL_RANK = {}
for i, n in ipairs(REROLL_ORDER) do REROLL_RANK[n] = i end

-- Picks the cheapest non-gifted bee to spend Royal Jelly on; never touches gifted or rare bees
local function getRoyalJellyCell()
    local hive = state.assessment.hive or findPlayerHive()
    local cells = hive and hive:FindFirstChild("Cells")
    if not cells then return nil end
    local bestCol, bestRow, bestRank, bestName = nil, nil, math.huge, nil
    for _, cell in ipairs(instanceChildren(cells)) do
        local beeType = cell:FindFirstChild("BeeType")
        local cellType = cell:FindFirstChild("CellType")
        local bName = (beeType and tostring(beeType.Value)) or (cellType and tostring(cellType.Value)) or ""
        bName = string.gsub(bName, "%s*Bee$", "")
        local isGifted = string.find(string.lower(cellBeeName(cell)), "gift", 1, true) ~= nil
        for _, ch in ipairs(cell:GetChildren()) do
            if ch:IsA("BoolValue") and string.find(string.lower(ch.Name), "gift", 1, true) and ch.Value then
                isGifted = true
            end
        end
        for an, av in pairs(cell:GetAttributes()) do
            if string.find(string.lower(an), "gift", 1, true) and av == true then
                isGifted = true
            end
        end
        local col = cell:FindFirstChild("CellX")
        local row = cell:FindFirstChild("CellY")
        local rank = REROLL_RANK[bName]
        if rank and not isGifted and col and row and rank < bestRank then
            bestCol, bestRow, bestRank, bestName = col.Value, row.Value, rank, bName
        end
    end
    return bestCol, bestRow, bestName
end

-- Items that can be bought for honey when the quest needs more than we have
local BUYABLE_FOOD = { Treat = true, Blueberry = true, Strawberry = true, Pineapple = true, SunflowerSeed = true }
local feedFailUntil = {}
local lastFeedAt = 0

-- Feeds bees exactly what active quests ask for (Mother Bear etc.), buying cheap food if short
local function feedBeesForQuests()
    local targets = state.assessment.feedTargets or {}
    if #targets == 0 then return false end
    local col, row = getAnyBeeCell()
    if not col then return false end

    local events = getEventsFolder()
    local hatchEvent = events and events:FindFirstChild("ConstructHiveCellFromEgg")
    local pkgEvent = events and events:FindFirstChild("ItemPackageEvent")
    if not hatchEvent then return false end

    local fedAny = false
    for _, ft in ipairs(targets) do
        if not state.alive then break end
        local failT = feedFailUntil[ft.key]
        if not isIgnoredQuestNpc(ft.npc) and (not failT or os.clock() >= failT) then
            local stats = getClientStats()
            local itemName, have = findInventoryItem(stats, ft.item)

            if CONFIG.BuyQuestFood and have < ft.remaining and BUYABLE_FOOD[ft.item] and pkgEvent then
                -- Purchases only go through standing at the shop (checked live: from afar the
                -- remote returns true and nothing is bought)
                local need = ft.remaining - have
                local unitCost = getItemHoneyCost(itemName, "Eggs", stats)
                local honeyNow = (stats and tonumber(stats.Honey)) or 0
                if unitCost and unitCost > 0 then
                    need = math.min(need, math.floor(honeyNow * CONFIG.FoodBudgetFraction / unitCost))
                end
                local shopName = findShopFor(ft.item, "TreatShop")
                local sh = workspace:FindFirstChild("Shops") and workspace.Shops:FindFirstChild(shopName)
                local floorObj = sh and sh:FindFirstChild("Floor")
                local floorPart = (floorObj and floorObj:IsA("ObjectValue") and floorObj.Value)
                    or (sh and sh:FindFirstChildWhichIsA("BasePart", true))
                if need > 0 and floorPart and floorPart:IsA("BasePart") then
                    state.status = string.format("Покупка: %s x%d", ft.item, need)
                    state.reason = string.format("Квест %s (%s): %s по %s мёда, бюджет %d%% мёда",
                        ft.npc, ft.questName, ft.item, unitCost and formatNumber(unitCost) or "?", CONFIG.FoodBudgetFraction * 100)
                    teleportTo(floorPart.CFrame)
                    task.wait(0.6)
                    pcall(function()
                        pkgEvent:InvokeServer("Purchase", { Type = itemName, Category = "Eggs", Amount = need })
                    end)
                    task.wait(0.8)
                    refreshStatsNow()
                    stats = getClientStats()
                    itemName, have = findInventoryItem(stats, ft.item)
                end
            end

            local amount = math.min(ft.remaining, have)
            if ft.item == "RoyalJelly" then
                -- One jelly at a time, each on the cheapest non-gifted common bee
                local used = 0
                for _ = 1, amount do
                    if not state.alive then break end
                    local rc, rr, rName = getRoyalJellyCell()
                    if not rc then
                        state.status = "Royal Jelly: нет подходящей пчелы"
                        state.reason = "Все пчёлы одарённые или редкие — RJ не тратим"
                        break
                    end
                    state.status = string.format("Royal Jelly -> %s (%d,%d)", rName, rc, rr)
                    state.reason = string.format("Квест %s: %s — используем Royal Jelly", ft.npc, ft.questName)
                    local _, before = findInventoryItem(getClientStats(), "RoyalJelly")
                    pcall(function()
                        hatchEvent:InvokeServer(rc, rr, itemName, 1, false)
                    end)
                    task.wait(0.6)
                    local _, after = findInventoryItem(getClientStats(), "RoyalJelly")
                    if after < before then
                        used += 1
                    else
                        break
                    end
                end
                if used > 0 then
                    fedAny = true
                else
                    feedFailUntil[ft.key] = os.clock() + (amount > 0 and 120 or 60)
                end
            elseif amount > 0 then
                state.status = string.format("Кормление: %s x%d", itemName, amount)
                state.reason = string.format("Квест %s: %s — кормим пчелу %s", ft.npc, ft.questName, itemName)
                local ok = pcall(function()
                    if hatchEvent:IsA("RemoteFunction") then
                        hatchEvent:InvokeServer(col, row, itemName, amount, false)
                    else
                        hatchEvent:FireServer(col, row, itemName, amount, false)
                    end
                end)
                task.wait(0.4)
                task.wait(1.5)
                local _, haveAfter = findInventoryItem(getClientStats(), ft.item)
                local statsAfter = getQuestStats(0)
                -- Did the quest counter move? (task index is the part of the key after '#')
                local progressed = false
                local qmod = getQuestsModule()
                local ti = tonumber(string.match(ft.key, "#(%d+)$"))
                if qmod and ti then
                    local okP, prog = pcall(function() return qmod:Progress(ft.questName, statsAfter) end)
                    local cur = okP and type(prog) == "table" and type(prog[ti]) == "table" and tonumber(prog[ti][2])
                    progressed = cur ~= nil and cur > (ft.current or 0)
                end
                if ok and haveAfter < have and progressed then
                    fedAny = true
                elseif ok and haveAfter < have then
                    -- Item was spent but the quest did not count it: stop feeding this task for 30 min
                    fedAny = true
                    feedFailUntil[ft.key] = os.clock() + 1800
                    state.reason = string.format("%s потрачен, но квест %s не засчитал — пауза 30 мин", itemName, ft.questName)
                else
                    feedFailUntil[ft.key] = os.clock() + 120
                end
            else
                -- Nothing to feed yet: try again later (food drops from tokens and dispensers)
                feedFailUntil[ft.key] = os.clock() + 60
            end
        end
    end
    lastFeedAt = os.clock()
    if fedAny then
        assessAccount()
    end
    return fedAny
end

-- Особо важные токены: 1 = безлимитный ТП, 2 = тикеты до 5/мин, 3 = клей/масло/энзимы/глиттер до 3/мин (по всей карте)
local RARE_TOKEN_IDS = {
    ["1471849394"] = { tier = 1, name = "Gold Egg" },
    ["1471850677"] = { tier = 1, name = "Diamond Egg" },
    ["4520739302"] = { tier = 1, name = "Mythic Egg" },
    ["2007771339"] = { tier = 1, name = "Star Egg" },
    ["2028603146"] = { tier = 1, name = "Star Treat" },
    ["1674871631"] = { tier = 2, name = "Ticket" },
    ["2504978518"] = { tier = 3, name = "Glue" },
    ["2545746569"] = { tier = 3, name = "Oil" },
    ["2584584968"] = { tier = 3, name = "Enzymes" },
    ["2542899798"] = { tier = 3, name = "Glitter" },
}
local ticketTpTimestamps = {}
local craftTpTimestamps = {}

local function getTokenRareInfo(token)
    for _, ch in ipairs(token:GetChildren()) do
        if ch:IsA("Decal") or ch:IsA("Texture") then
            local tex = tostring(ch.Texture)
            local id = string.match(tex, "%d+")
            if id and RARE_TOKEN_IDS[id] then
                return RARE_TOKEN_IDS[id]
            end
        end
    end
    return nil
end

local function canUseRateLimitedTp(list, limit, now)
    local kept = {}
    for _, ts in ipairs(list) do
        if (now - ts) < 60 then
            table.insert(kept, ts)
        end
    end
    table.clear(list)
    for _, ts in ipairs(kept) do
        table.insert(list, ts)
    end
    return #list < limit
end

local function isTokenInUnlockedArea(pos, bees)
    for _, f in ipairs(FIELDS) do
        if bees >= f.bees then
            local fp = getFieldPart(f.name)
            if fp then
                local rel = fp.CFrame:PointToObjectSpace(pos)
                local halfX = fp.Size.X * 0.5 + 4
                local halfZ = fp.Size.Z * 0.5 + 4
                if math.abs(rel.X) <= halfX and math.abs(rel.Z) <= halfZ and rel.Y >= -3 and rel.Y <= 12 then
                    return true
                end
            end
        end
    end
    return false
end

local function tryTeleportRareTokens(returnPart, ignoredTokens, now)
    local collectibles = workspace:FindFirstChild("Collectibles")
    if not collectibles then return false end

    local _, r, _ = getCharacter()
    local origPos = r and r.Position
    local bees = state.assessment.beeCount

    for _, token in ipairs(collectibles:GetChildren()) do
        if token and token.Parent and token:IsA("BasePart") and token.Transparency < 0.3
            and isTokenInUnlockedArea(token.Position, bees)
            and not findDeadlyMobNear(token.Position, 90)
        then
            local untilTime = ignoredTokens and ignoredTokens[token]
            if not untilTime or now >= untilTime then
                local info = getTokenRareInfo(token)
                if info then
                    local allowed = false
                    if info.tier == 1 then
                        allowed = true
                    elseif info.tier == 2 and canUseRateLimitedTp(ticketTpTimestamps, 5, now) then
                        table.insert(ticketTpTimestamps, now)
                        allowed = true
                    elseif info.tier == 3 and canUseRateLimitedTp(craftTpTimestamps, 3, now) then
                        table.insert(craftTpTimestamps, now)
                        allowed = true
                    end

                    if allowed then
                        state.status = "ТП к токену: " .. info.name
                        state.reason = "Редкий дроп по карте (" .. info.name .. ") — автосбор телепортом"
                        teleportTo(CFrame.new(token.Position))
                        if ignoredTokens then
                            ignoredTokens[token] = now + 12
                        end
                        task.wait(0.12)
                        if returnPart and origPos and (token.Position - returnPart.Position).Magnitude > 75 then
                            teleportTo(returnPart.CFrame)
                        end
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- Claimed by ToyEvent from anywhere: Wealth Clock, and the field boosters too (seen: Blue Field
-- Booster claimed from 430 studs away, ToyTimes moved to the server time)
local DISPENSER_TOYS = {
    { name = "Wealth Clock",               noTp = true },
    { name = "Field Booster",              noTp = true },
    { name = "Blue Field Booster",         noTp = true },
    { name = "Red Field Booster",          noTp = true },
    { name = "Treat Dispenser",            noTp = false },
    { name = "Blueberry Dispenser",        noTp = false },
    { name = "Strawberry Dispenser",       noTp = false },
    { name = "Coconut Dispenser",          noTp = false },
    { name = "Glue Dispenser",             noTp = true, direct = true },
    { name = "Free Royal Jelly Dispenser", noTp = false },
    { name = "Free Ant Pass Dispenser",    noTp = false },
    { name = "Free Robo Pass Dispenser",   noTp = false },
    { name = "Honey Dispenser",            noTp = false },
    { name = "Honeystorm",                 noTp = false },
}

local toySkipUntil = {}
local lastToyCheck = 0

local function claimDispensersAndClock()
    lastToyCheck = os.clock()
    local toysFolder = workspace:FindFirstChild("Toys")
    local stats = getClientStats()
    local events = getEventsFolder()
    local toyEvent = events and events:FindFirstChild("ToyEvent")
    if not toysFolder or not stats or not toyEvent then return end

    local ttimes = type(stats.ToyTimes) == "table" and stats.ToyTimes or {}
    local srvNow = math.floor(workspace:GetServerTimeNow())
    local nowClock = os.clock()

    for _, d in ipairs(DISPENSER_TOYS) do
        if not state.running or not state.alive then break end
        if d.direct then
            -- Fired without looking for the toy, but still only once its cooldown is over
            -- (it runs every 30 s now; Glue's cooldown is 22 h)
            local toy = toysFolder:FindFirstChild(d.name)
            local cdObj = toy and toy:FindFirstChild("Cooldown")
            local cd = (cdObj and tonumber(cdObj.Value)) or 79200
            if (tonumber(ttimes[d.name]) or 0) + cd <= srvNow then
                pcall(function() toyEvent:FireServer(d.name) end)
            end
            continue
        end
        local skip = toySkipUntil[d.name]
        if not skip or nowClock >= skip then
            local toy = toysFolder:FindFirstChild(d.name)
            if toy then
                local cdObj = toy:FindFirstChild("Cooldown")
                local cd = (cdObj and tonumber(cdObj.Value)) or 3600
                local last = tonumber(ttimes[d.name]) or 0
                if (last + cd) <= srvNow then
                    state.status = "Диспенсер (ивент): " .. d.name
                    state.reason = "Автосбор без ТП (" .. d.name .. ")"
                    pcall(function() toyEvent:FireServer(d.name) end)
                    task.wait(0.6)
                    -- Server stats: the client copy lagged, and a claim that went through was
                    -- then taken for a refusal and put off for 5 minutes
                    local afterStats = getQuestStats(0)
                    local afterTime = (afterStats and afterStats.ToyTimes and tonumber(afterStats.ToyTimes[d.name])) or 0
                    if afterTime <= last then
                        toySkipUntil[d.name] = os.clock() + 300
                    end
                end
            end
        end
    end
end

local badHatchCellUntil = {}

local function isCellLocked(cell)
    for _, c in ipairs(cell:GetChildren()) do
        if c:IsA("BoolValue") and string.find(string.lower(c.Name), "lock", 1, true) and c.Value then
            return true
        end
    end
    for an, av in pairs(cell:GetAttributes()) do
        if string.find(string.lower(an), "lock", 1, true) and av == true then
            return true
        end
    end
    return false
end

local function getBasicEggCount()
    local _, n = findInventoryItem(getClientStats(), "Basic")
    return n
end

local function invokeHatch(hatchEvent, x, y, item)
    local ok, res = pcall(function()
        if hatchEvent:IsA("RemoteFunction") then
            return hatchEvent:InvokeServer(x, y, item, 1, false)
        end
        hatchEvent:FireServer(x, y, item, 1, false)
    end)
    task.delay(0.5, refreshStatsNow)
    return ok, res
end

local function autoBuyAndHatchBees()
    local hive = state.assessment.hive or findPlayerHive()
    if not hive then return end
    local cells = hive:FindFirstChild("Cells")
    if not cells then return end

    local events = getEventsFolder()
    local pkgEvent = events and events:FindFirstChild("ItemPackageEvent")
    local hatchEvent = events and events:FindFirstChild("ConstructHiveCellFromEgg")
    if not hatchEvent then return end

    -- Empty, unlocked cells in row/column order (slots unlock in order, locked ones are skipped)
    local now = os.clock()
    local candidates = {}
    for _, cell in ipairs(instanceChildren(cells)) do
        local col = cell:FindFirstChild("CellX")
        local row = cell:FindFirstChild("CellY")
        local name = cellBeeName(cell)
        if col and row and (name == "" or name == "Empty") and not isCellLocked(cell) then
            local key = col.Value .. "," .. row.Value
            local badUntil = badHatchCellUntil[key]
            if not badUntil or now >= badUntil then
                table.insert(candidates, { cell = cell, x = col.Value, y = row.Value, key = key })
            end
        end
    end

    -- Cells that did not come back as Instances (see instanceChildren) are found by elimination:
    -- every grid position without a readable cell is tried by coordinates, if the server says
    -- there are more unlocked cells than we can see.
    local known, readableUnlocked, maxX, maxY = {}, 0, 0, 0
    for _, cell in ipairs(instanceChildren(cells)) do
        local col = cell:FindFirstChild("CellX")
        local row = cell:FindFirstChild("CellY")
        if col and row then
            known[col.Value .. "," .. row.Value] = true
            maxX = math.max(maxX, col.Value)
            maxY = math.max(maxY, row.Value)
            if not isCellLocked(cell) then readableUnlocked += 1 end
        end
    end
    local srvStats = getQuestStats()
    local unlockedSrv = srvStats and tonumber(srvStats.UnlockedCells) or 0
    if unlockedSrv > readableUnlocked then
        for y = 1, maxY do
            for x = 1, maxX do
                local key = x .. "," .. y
                local badUntil = badHatchCellUntil[key]
                if not known[key] and (not badUntil or now >= badUntil) then
                    table.insert(candidates, { cell = nil, x = x, y = y, key = key })
                end
            end
        end
    end
    if #candidates == 0 then return end

    -- Nothing to hatch and not enough honey for an egg: do not fly to the hive for nothing
    local stats0 = getClientStats()
    if getBasicEggCount() < 1 then
        local eggCost = getBasicEggCost(stats0)
        local honeyNow = (stats0 and tonumber(stats0.Honey)) or 0
        if eggCost and honeyNow < eggCost then
            state.reason = string.format("Basic Egg стоит %s, мёда %s — копим", formatNumber(eggCost), formatNumber(honeyNow))
            return
        end
    end

    table.sort(candidates, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        return a.x < b.x
    end)

    -- Hatching is done standing at the hive, like a real player
    local hiveCF = getHiveCFrame(hive)
    if hiveCF then
        teleportTo(hiveCF)
        task.wait(0.3)
    end

    local changed = false
    local attempts = 0
    for _, c in ipairs(candidates) do
        if not state.running or not state.alive then break end
        if attempts >= 4 then break end

        local eggs = getBasicEggCount()
        if eggs < 1 then
            if not pkgEvent then break end
            state.status = "Покупка Basic Egg..."
            state.reason = "Есть пустой слот в улье — покупаем Basic Egg"
            pcall(function()
                return pkgEvent:InvokeServer("Purchase", { Type = "Basic", Category = "Eggs", Amount = 1 })
            end)
            task.wait(0.4)
            refreshStatsNow()
            eggs = getBasicEggCount()
            if eggs < 1 then
                state.reason = "Не удалось купить Basic Egg (мало мёда?)"
                break
            end
        end

        attempts += 1
        state.status = "Вылупление пчелы..."
        state.reason = string.format("Ставим Basic Egg в слот (%d,%d)", c.x, c.y)
        invokeHatch(hatchEvent, c.x, c.y, "Basic")

        -- Verify: the egg left the inventory or the cell now has a bee
        local placed = false
        local deadline = os.clock() + 2
        while os.clock() < deadline do
            task.wait(0.2)
            local nm = c.cell and cellBeeName(c.cell) or ""
            if getBasicEggCount() < eggs or (nm ~= "" and nm ~= "Empty") then
                placed = true
                break
            end
        end

        if placed then
            changed = true
            attempts = 0
            local _, rj = findInventoryItem(getClientStats(), "RoyalJelly")
            local hatched = c.cell and cellBeeName(c.cell) or ""
            if rj > 0 and (hatched == "Basic" or hatched == "BasicBee" or hatched == "") then
                state.status = "Royal Jelly -> случайная пчела"
                state.reason = "Меняем новую Basic Bee на случайную через Royal Jelly (1 раз)"
                invokeHatch(hatchEvent, c.x, c.y, "RoyalJelly")
                task.wait(0.4)
            end
        else
            -- This cell refuses eggs (probably locked): skip it for 10 minutes, try the next one
            badHatchCellUntil[c.key] = os.clock() + 600
            state.reason = string.format("Слот (%d,%d) не принял яйцо — пробуем следующий", c.x, c.y)
        end
    end
    if changed then
        assessAccount()
    end
end

-- Полная таблица тиров ВСЕЙ экипировки (включая HQ/эндовую), чтобы никогда не откатывать на тир ниже
local KNOWN_ITEM_TIERS = {
    Tool = {
        ["Scooper"] = 0, ["Rake"] = 1, ["Clippers"] = 1, ["Magnet"] = 2,
        ["Vacuum"] = 3, ["Super-Scooper"] = 4, ["Pulsar"] = 5, ["Electro-Magnet"] = 5,
        ["Scissors"] = 5, ["Honey Dipper"] = 6, ["Bubble Wand"] = 6, ["Scythe"] = 6,
        ["Golden Rake"] = 7, ["Spark Staff"] = 7, ["Porcelain Dipper"] = 8,
        ["Petal Wand"] = 9, ["Tide Popper"] = 10, ["Dark Scythe"] = 10, ["Gummyballer"] = 10,
    },
    Bag = {
        ["Pouch"] = 0, ["Jar"] = 1, ["Backpack"] = 2, ["Canister"] = 3,
        ["Mega-Jug"] = 4, ["Compressor"] = 5, ["Elite Barrel"] = 6,
        ["Port-O-Hive"] = 7, ["Blue Port-O-Hive"] = 7, ["Red Port-O-Hive"] = 7,
        ["Porcelain Port-O-Hive"] = 8, ["Coconut Canister"] = 9,
    },
    Mask = {
        ["Helmet"] = 1, ["Propeller Hat"] = 2, ["Beekeeper's Mask"] = 3,
        ["Honey Mask"] = 4, ["Bubble Mask"] = 4, ["Fire Mask"] = 4,
        ["Diamond Mask"] = 5, ["Demon Mask"] = 5, ["Gummy Mask"] = 5,
    },
    Belt = {
        ["Belt Pocket"] = 1, ["Belt Bag"] = 2, ["Mondo Belt Bag"] = 3,
        ["Honeycomb Belt"] = 4, ["Petal Belt"] = 5,
    },
    Sprinkler = {
        ["Basic Sprinkler"] = 1, ["Silver Soakers"] = 2, ["Golden Gushers"] = 3,
        ["Diamond Drenchers"] = 4, ["The Supreme Saturator"] = 5,
    },
    Boots = {
        ["Basic Boots"] = 1, ["Hiking Boots"] = 2, ["Beekeeper's Boots"] = 3,
        ["Coconut Clogs"] = 4, ["Gummy Boots"] = 5,
    },
}

local GEAR_UPGRADES = {
    -- Инструменты (Collectors)
    { name = "Rake",             cat = "Collector", group = "Tool", tier = 1, shop = "BasicShop",   cost = 800 },
    { name = "Magnet",           cat = "Collector", group = "Tool", tier = 2, shop = "BasicShop",   cost = 5500 },
    { name = "Vacuum",           cat = "Collector", group = "Tool", tier = 3, shop = "BasicShop",   cost = 14000 },
    { name = "Super-Scooper",    cat = "Collector", group = "Tool", tier = 4, shop = "ProShop",     cost = 40000 },
    { name = "Pulsar",           cat = "Collector", group = "Tool", tier = 5, shop = "ProShop",     cost = 125000 },
    { name = "Honey Dipper",     cat = "Collector", group = "Tool", tier = 6, shop = "ProShop",     cost = 1500000 },
    { name = "Golden Rake",      cat = "Collector", group = "Tool", tier = 7, shop = "Mountaintop", cost = 20000000 },
    { name = "Porcelain Dipper", cat = "Collector", group = "Tool", tier = 8, shop = "Mountaintop", cost = 150000000 },
    -- Рюкзаки (Accessory / Backpacks)
    { name = "Jar",                  cat = "Accessory", group = "Bag", tier = 1, shop = "BasicShop",   cost = 650 },
    { name = "Backpack",             cat = "Accessory", group = "Bag", tier = 2, shop = "BasicShop",   cost = 5500 },
    { name = "Canister",             cat = "Accessory", group = "Bag", tier = 3, shop = "BasicShop",   cost = 22000 },
    { name = "Mega-Jug",             cat = "Accessory", group = "Bag", tier = 4, shop = "ProShop",     cost = 50000 },
    { name = "Compressor",           cat = "Accessory", group = "Bag", tier = 5, shop = "ProShop",     cost = 160000 },
    { name = "Elite Barrel",         cat = "Accessory", group = "Bag", tier = 6, shop = "ProShop",     cost = 400000 },
    { name = "Port-O-Hive",          cat = "Accessory", group = "Bag", tier = 7, shop = "ProShop",     cost = 1250000 },
    { name = "Porcelain Port-O-Hive",cat = "Accessory", group = "Bag", tier = 8, shop = "Mountaintop", cost = 250000000 },
    -- Поздняя экипировка с горы (ранние шапки/ремни/ботинки не покупаем)
    { name = "Mondo Belt Bag",       cat = "Accessory", group = "Belt",  tier = 3, shop = "Mountaintop", cost = 12400000 },
    { name = "Beekeeper's Boots",    cat = "Accessory", group = "Boots", tier = 3, shop = "Mountaintop", cost = 15000000 },
    { name = "Beekeeper's Mask",     cat = "Accessory", group = "Mask",  tier = 3, shop = "Mountaintop", cost = 20000000 },
    -- Sprinklers (Badge Bearer's Guild; prices read from ItemPackages, badge requirements by CanPurchase)
    { name = "Basic Sprinkler",       cat = "Sprinkler", group = "Sprinkler", tier = 1, shop = "BadgeBearersGuild", cost = 1111111 },
    { name = "Silver Soakers",        cat = "Sprinkler", group = "Sprinkler", tier = 2, shop = "BadgeBearersGuild", cost = 22222222 },
    { name = "Golden Gushers",        cat = "Sprinkler", group = "Sprinkler", tier = 3, shop = "BadgeBearersGuild", cost = 333333333 },
    { name = "Diamond Drenchers",     cat = "Sprinkler", group = "Sprinkler", tier = 4, shop = "BadgeBearersGuild", cost = 4444444444 },
    { name = "The Supreme Saturator", cat = "Sprinkler", group = "Sprinkler", tier = 5, shop = "BadgeBearersGuild", cost = 55555555555 },
}

local gearSkipUntil = {}

-- Real shop prices come from the game's own item modules:
--   ReplicatedStorage.Accessories.Get(name) -> { Cost = 22000, Ingredients = { {"SoftWax", 1}, ... } }
--   ReplicatedStorage.Collectors.Get(name)  -> same shape for tools
-- These modules must be required with a normal LocalScript identity (2), otherwise
-- their nested requires fail with "Cannot require a non-RobloxScript module".
-- The hardcoded cost in GEAR_UPGRADES is only a fallback.
local setIdentity = setthreadidentity or set_thread_identity or (syn and syn.set_thread_identity)
local itemModules = nil
local priceCache = {}

-- Runs fn in a thread with LocalScript identity, waits up to 2 s
local function runAsLocalScript(fn)
    local done, ok, res = false, false, nil
    task.spawn(function()
        if setIdentity then pcall(setIdentity, 2) end
        ok, res = pcall(fn)
        done = true
    end)
    local deadline = os.clock() + 2
    while not done and os.clock() < deadline do task.wait() end
    return done and ok, res
end

local function getItemModules()
    if itemModules then return itemModules end
    itemModules = {}
    for _, name in ipairs({ "Accessories", "Collectors" }) do
        local m = ReplicatedStorage:FindFirstChild(name)
        if m then
            local ok, mod = runAsLocalScript(function() return require(m) end)
            if ok and type(mod) == "table" then
                table.insert(itemModules, mod)
            end
        end
    end
    return itemModules
end

-- Ingredients come as { {"SoftWax", 1}, {"Pineapple", 150} }; other shapes are tolerated too
local function parseIngredients(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for k, v in pairs(list) do
        if type(v) == "table" then
            local name = v[1] or v.Type or v.Name or v.Item
            local amount = tonumber(v[2] or v.Amount or v.Count)
            if name and amount then
                out[tostring(name)] = (out[tostring(name)] or 0) + amount
            end
        elseif type(k) == "string" and tonumber(v) then
            out[k] = (out[k] or 0) + tonumber(v)
        end
    end
    return out
end

local function lookupGameItem(name)
    for _, mod in ipairs(getItemModules()) do
        local getter = rawget(mod, "Get")
        if type(getter) == "function" then
            -- Get is a plain function in Accessories; try method style as well just in case
            local ok, def = runAsLocalScript(function() return getter(name) end)
            if not (ok and type(def) == "table") then
                ok, def = runAsLocalScript(function() return getter(mod, name) end)
            end
            if ok and type(def) == "table" and tonumber(def.Cost) then
                return {
                    honey = tonumber(def.Cost),
                    ingredients = parseIngredients(def.Ingredients),
                }
            end
        end
    end
    return nil
end

local function getGearPrice(g)
    if g.cat == "Sprinkler" then
        return getItemHoneyCost(g.name, "Sprinkler", getClientStats()) or g.cost, {}, "game"
    end
    local cached = priceCache[g.name]
    if cached == nil then
        cached = lookupGameItem(g.name) or false
        priceCache[g.name] = cached
    end
    if cached then
        return cached.honey, cached.ingredients, "game"
    end
    return g.cost, {}, "table"
end


-- Prints what prices were found (open the console with F9)
local function dumpGearPrices()
    priceCache = {}
    itemModules = nil
    for _, g in ipairs(GEAR_UPGRADES) do
        local honey, ingredients, src = getGearPrice(g)
        local ing = {}
        for k, v in pairs(ingredients) do table.insert(ing, k .. " x" .. v) end
        print(string.format("[BSS] %-22s %12s honey  [%s] shop=%s  %s", g.name, formatNumber(honey), src, tostring(findShopFor(g.name, g.shop)), table.concat(ing, ", ")))
    end
end

-- Hive slots (25 free, up to 50): Mountaintop shop, ItemCategory "HiveSlot", 3,000,000 honey for the 26th.
-- Bought only when every unlocked cell already has a bee; the new cell is then filled by autoBuyAndHatchBees.
local HIVE_MAX_CELLS = 50
local hiveSlotSkipUntil = 0
-- Cheapest gear upgrade the bot wants and has the ingredients for (set by autoBuyEquipment).
-- Gear comes before hive slots: the alt bought slots up to 32 bees while Golden Rake (20M) and
-- Mondo Belt Bag (12.4M) sat unbought, because gear kept the next slot's price in reserve and
-- every slot was bought first. Only gear up to GEAR_BEFORE_SLOT_MAX holds slots back.
local gearWantCost, gearWantName = nil, nil
local GEAR_BEFORE_SLOT_MAX = 300000000

-- Honey price of the next hive slot when the hive is full, else nil (also used as a reserve for gear)
local function getHiveSlotNeed(stats)
    stats = stats or getClientStats()
    local unlocked = stats and tonumber(stats.UnlockedCells)
    if not unlocked or unlocked >= HIVE_MAX_CELLS then return nil end
    local _, beeCount = scanHive()
    if beeCount < unlocked then return nil end
    return getItemHoneyCost("Hive Slot", "HiveSlot", stats), unlocked
end

local function autoBuyHiveSlot()
    if os.clock() < hiveSlotSkipUntil then return end
    local stats = getQuestStats()
    local cost, unlocked = getHiveSlotNeed(stats)
    if not cost then return end
    local honey = tonumber(stats.Honey) or 0
    local reserve = gearWantCost or 0
    if honey < cost + reserve then
        state.reason = string.format("Улей полон (%d/%d) — копим на слот: %s / %s мёда%s",
            unlocked, unlocked, formatNumber(honey), formatNumber(cost + reserve),
            reserve > 0 and (" (сначала экипировка " .. formatNumber(reserve) .. ")") or "")
        return
    end

    local events = getEventsFolder()
    local pkgEvent = events and events:FindFirstChild("ItemPackageEvent")
    if not pkgEvent then return end
    local shops = workspace:FindFirstChild("Shops")
    local sh = shops and shops:FindFirstChild(findShopFor("Hive Slot", "Mountaintop"))
    local floorObj = sh and sh:FindFirstChild("Floor")
    local floorPart = (floorObj and floorObj:IsA("ObjectValue") and floorObj.Value)
        or (sh and sh:FindFirstChildWhichIsA("BasePart", true))
    if floorPart and floorPart:IsA("BasePart") then
        state.status = "Покупка слота в улье"
        state.reason = string.format("Улей полон (%d) — покупаем слот за %s мёда", unlocked, formatNumber(cost))
        teleportTo(floorPart.CFrame)
        task.wait(0.3)
    end
    pcall(function()
        return pkgEvent:InvokeServer("Purchase", { Type = "Hive Slot", Category = "HiveSlot", Amount = 1 })
    end)
    task.wait(0.5)
    local after = getQuestStats(0)
    local nowUnlocked = after and tonumber(after.UnlockedCells) or unlocked
    if nowUnlocked > unlocked then
        state.reason = string.format("Куплен слот улья: %d -> %d", unlocked, nowUnlocked)
        assessAccount()
    else
        state.reason = "Не удалось купить слот улья — повтор через 5 мин"
        hiveSlotSkipUntil = os.clock() + 300
    end
end

local function autoBuyEquipment()
    local stats = getClientStats()
    local events = getEventsFolder()
    local pkgEvent = events and events:FindFirstChild("ItemPackageEvent")
    local shops = workspace:FindFirstChild("Shops")
    if not stats or not pkgEvent or not shops then return end

    local eqTool = tostring(stats.EquippedCollector or "")
    local eqAccTbl = type(stats.EquippedAccessories) == "table" and stats.EquippedAccessories or {}
    local eqBag = tostring(eqAccTbl.Container or stats.EquippedBackpack or "")
    -- Если статы ещё не прогрузились, не считаем тир нулевым
    if eqTool == "" or eqBag == "" or stats.Honey == nil then return end

    local owned = {}
    for _, tbl in ipairs({ stats.Collectors, stats.Backpacks, stats.Accessories, stats.Sprinklers, eqAccTbl }) do
        if type(tbl) == "table" then
            for k, v in pairs(tbl) do
                if type(v) == "string" then
                    owned[v] = true
                elseif v then
                    owned[tostring(k)] = true
                end
            end
        end
    end
    owned[eqTool] = true
    owned[eqBag] = true

    local char = player.Character
    if char then
        for _, ch in ipairs(char:GetChildren()) do
            if ch:IsA("Tool") or ch:IsA("Accessory") then
                owned[ch.Name] = true
            end
        end
    end

    local curTier = { Tool = 0, Bag = 0, Belt = 0, Boots = 0, Mask = 0, Sprinkler = 0 }
    local bestOwned = {}
    -- Защита от неизвестных/особых вещей: если надетая вещь не в таблице, блокируем покупки/переодевание в этой группе
    if KNOWN_ITEM_TIERS.Tool[eqTool] == nil then
        curTier.Tool = 999
    end
    if KNOWN_ITEM_TIERS.Bag[eqBag] == nil then
        curTier.Bag = 999
    end

    -- Demon, Diamond and Gummy Mask share a tier, and pairs() order picked one at random, which
    -- swapped the main account's Demon Mask for Gummy. The mask of the account's colour wins a tie.
    local MASK_FOR_COLOR = { Red = "Demon Mask", Blue = "Diamond Mask", White = "Gummy Mask" }
    local colourMask = MASK_FOR_COLOR[CONFIG.HiveColor]
    local function effTier(group, itemName, tier)
        if group == "Mask" and itemName == colourMask then return tier + 0.5 end
        return tier
    end

    for group, tbl in pairs(KNOWN_ITEM_TIERS) do
        for itemName, tier in pairs(tbl) do
            local t = effTier(group, itemName, tier)
            if owned[itemName] and t > (curTier[group] or 0) then
                curTier[group] = t
                bestOwned[group] = itemName
            end
        end
    end

    -- Надеваем лучший уже имеющийся предмет в каждой группе, если сейчас надет хуже
    local eqSet = { [eqTool] = true, [eqBag] = true, [tostring(stats.EquippedSprinkler or "")] = true }
    for _, v in pairs(eqAccTbl) do
        if type(v) == "string" then eqSet[v] = true end
    end
    -- Something already worn that is as good as the best is left on
    local wornTier = {}
    for name in pairs(eqSet) do
        for group, tbl in pairs(KNOWN_ITEM_TIERS) do
            local tier = tbl[name]
            if tier then
                local t = effTier(group, name, tier)
                if t > (wornTier[group] or 0) then wornTier[group] = t end
            end
        end
    end
    local equippedChanged = false
    for group, bestName in pairs(bestOwned) do
        if curTier[group] < 999 and not eqSet[bestName] and (wornTier[group] or 0) < curTier[group] then
            local cat = (group == "Tool") and "Collector" or (group == "Sprinkler") and "Sprinkler" or "Accessory"
            local okEq, resEq = pcall(function()
                return pkgEvent:InvokeServer("Equip", { Type = bestName, Category = cat })
            end)
            if okEq and resEq then
                equippedChanged = true
                state.status = "Экипировка: " .. bestName
                state.reason = "Надет лучший из имеющихся предметов (" .. bestName .. ")"
                task.wait(0.15)
            end
        end
    end
    if equippedChanged then
        stats = getClientStats() or stats
    end

    -- Выбираем только 1 лучший доступный апгрейд в каждой группе строго выше текущего тира
    -- An empty cell with no egg keeps a Basic Egg's price (10M at 25 bees); gear spends honey
    -- above that. A full hive no longer holds gear back for the next slot: gear goes first
    -- (see gearWantCost).
    local slotReserve = 0
    do
        local unlocked = tonumber(stats.UnlockedCells) or 0
        local _, beeCount = scanHive()
        local _, eggsHave = findInventoryItem(stats, "Basic")
        if beeCount < unlocked and eggsHave < 1 then
            slotReserve = getBasicEggCost(stats) or 0
        end
    end
    local honey = (tonumber(stats.Honey) or 0) - slotReserve
    local now = os.clock()
    local bestPerGroup = {}
    local priceOf = {}
    local wantCost, wantName = nil, nil
    -- Plan for the panel: per group, the next item up and what it still needs
    local plan = {}
    for _, g in ipairs(GEAR_UPGRADES) do
        local cost, ingredients, src = getGearPrice(g)
        if not owned[g.name] and g.tier > (curTier[g.group] or 0) and (curTier[g.group] or 0) < 999
            and (not plan[g.group] or g.tier < plan[g.group].tier)
            and (g.cat ~= "Sprinkler" or canPurchaseItem(g.name, "Sprinkler", stats))
        then
            local ings = {}
            for ingName, ingAmount in pairs(ingredients) do
                local key, have = findInventoryItem(stats, ingName)
                table.insert(ings, { key = key or ingName, have = have or 0, need = ingAmount })
            end
            table.sort(ings, function(x, y) return tostring(x.key) < tostring(y.key) end)
            plan[g.group] = { group = g.group, name = g.name, tier = g.tier, cost = cost, ingredients = ings }
        end
        -- Every ingredient (Glue, Blue Extract, ...) must already be in the inventory
        local hasIngredients = true
        for ingName, ingAmount in pairs(ingredients) do
            local _, have = findInventoryItem(stats, ingName)
            if have < ingAmount then
                hasIngredients = false
                break
            end
        end
        priceOf[g.name] = { cost = cost, src = src }
        local skipUntil = gearSkipUntil[g.name]
        if not owned[g.name] and g.tier > (curTier[g.group] or 0) and hasIngredients
            and cost <= GEAR_BEFORE_SLOT_MAX
            and (g.cat ~= "Sprinkler" or canPurchaseItem(g.name, "Sprinkler", stats))
            and (not wantCost or cost < wantCost)
        then
            wantCost = cost
            wantName = g.name
        end
        if not owned[g.name]
            and (not skipUntil or now >= skipUntil)
            and g.tier > (curTier[g.group] or 0)
            and honey >= cost
            and hasIngredients
            and (g.cat ~= "Sprinkler" or canPurchaseItem(g.name, "Sprinkler", stats))
        then
            local prev = bestPerGroup[g.group]
            if not prev or g.tier > prev.tier then
                bestPerGroup[g.group] = g
            end
        end
    end

    gearWantCost, gearWantName = wantCost, wantName
    local planList = {}
    for _, it in pairs(plan) do table.insert(planList, it) end
    table.sort(planList, function(x, y) return x.cost < y.cost end)
    state.gearPlan = planList

    local toBuy = {}
    for _, g in pairs(bestPerGroup) do
        table.insert(toBuy, g)
    end
    if #toBuy == 0 then return end
    table.sort(toBuy, function(a, b) return priceOf[a.name].cost > priceOf[b.name].cost end)

    local boughtAny = false
    local visitedShop = nil
    for _, g in ipairs(toBuy) do
        if not state.running or not state.alive then break end
        local curStats = getClientStats()
        local curHoney = ((curStats and tonumber(curStats.Honey)) or 0) - slotReserve
        local gCost = priceOf[g.name].cost
        if curHoney < gCost then continue end

        local shopName = findShopFor(g.name, g.shop)
        local sh = shops:FindFirstChild(shopName)
        local floorObj = sh and sh:FindFirstChild("Floor")
        local floorPart = (floorObj and floorObj:IsA("ObjectValue") and floorObj.Value)
            or (sh and sh:FindFirstChild("Terrain"))
            or (sh and sh:FindFirstChildWhichIsA("BasePart", true))
        if floorPart and floorPart:IsA("BasePart") then
            if visitedShop ~= shopName then
                state.status = "Покупка экипировки: " .. g.name
                state.reason = string.format("Летим в %s за %s (%s мёда, цена: %s)", shopName, g.name, formatNumber(gCost),
                    priceOf[g.name].src == "game" and "из игры" or "из таблицы")
                teleportTo(floorPart.CFrame)
                visitedShop = shopName
                task.wait(0.25)
            end
            local okBuy, resBuy = pcall(function()
                return pkgEvent:InvokeServer("Purchase", { Type = g.name, Category = g.cat })
            end)
            if okBuy and resBuy then
                boughtAny = true
                task.wait(0.2)
                refreshStatsNow()
            else
                gearSkipUntil[g.name] = os.clock() + 300
            end
        end
    end

    if boughtAny then
        assessAccount()
    end
end

local mobSpawnerCooldownUntil = {}
local mobTypeCooldownUntil = {}

local function isSpawnerOnCooldown(sp, mtimes, srvNow)
    local untilClock = mobSpawnerCooldownUntil[sp.Name]
    if untilClock and os.clock() < untilClock then
        return true
    end

    local att = sp:FindFirstChild("TimerAttachment") or sp:FindFirstChild("Attachment")
    if att then
        local tgui = att:FindFirstChildWhichIsA("BillboardGui", true)
        local lbl = att:FindFirstChildWhichIsA("TextLabel", true)
        if lbl and lbl.Text ~= "" and string.find(lbl.Text, "%d+:%d+") then
            if (not tgui or tgui.Enabled) and lbl.Visible then
                return true
            end
        end
    end

    local cdObj = sp:FindFirstChild("Cooldown")
    local cooldown = (cdObj and tonumber(cdObj.Value)) or 300
    local lastKill = tonumber(mtimes[sp.Name]) or 0
    return (lastKill + cooldown) - srvNow > 0
end

local activeMobQuestLock = nil

local function isDangerousMob(mobName, beeCount)
    local low = string.lower(tostring(mobName or ""))
    if string.find(low, "werewolf", 1, true)
        or string.find(low, "mantis", 1, true)
        or string.find(low, "scorpion", 1, true)
        or string.find(low, "king beetle", 1, true)
        or string.find(low, "tunnel bear", 1, true)
        or string.find(low, "coconut crab", 1, true)
        or string.find(low, "stump snail", 1, true)
        or string.find(low, "vicious", 1, true)
        or string.find(low, "windy", 1, true)
    then
        return true
    end
    if string.find(low, "spider", 1, true) and (beeCount or 0) < 15 then
        return true
    end
    return false
end

local function hasDangerousThreat(threats, beeCount)
    for _, th in ipairs(threats or {}) do
        if isDangerousMob(th.name, beeCount) then
            return th
        end
    end
    return nil
end

local lastMobTpAt = 0

-- Searches a grid over the whole field for the point farthest from every mob hitbox
-- (including predicted lunge paths). Returns nil if no point is clear enough.
local function findSafeTpPoint(fieldPart, threats, playerPos)
    local fieldCF = fieldPart.CFrame
    local maxX = math.max(4, fieldPart.Size.X * 0.5 - 5)
    local maxZ = math.max(4, fieldPart.Size.Z * 0.5 - 5)
    local step = math.max(5, math.min(maxX, maxZ) / 5)

    local bestPos, bestScore = nil, -math.huge
    for x = -maxX, maxX + 0.01, step do
        for z = -maxZ, maxZ + 0.01, step do
            local pt = fieldCF:PointToWorldSpace(Vector3.new(x, 3, z))
            local minD = math.huge
            for _, th in ipairs(threats) do
                minD = math.min(minD, threatClearance(pt, th))
                -- Do not land in front of a mob (where it is looking/charging)
                local toPt = Vector3.new(pt.X - th.pos.X, 0, pt.Z - th.pos.Z)
                if toPt.Magnitude > 0.1 then
                    local look = Vector3.new(th.look.X, 0, th.look.Z)
                    if look.Magnitude > 0.1 and look.Unit:Dot(toPt.Unit) > 0.6 then
                        minD -= 8
                    end
                end
            end
            if minD >= 18 then
                local edge = math.min(maxX - math.abs(x), maxZ - math.abs(z))
                local score = math.min(minD, 50) + math.min(edge, 10) * 0.5
                -- Slight preference for nearby points so bees and tokens stay close
                score -= (Vector3.new(pt.X, 0, pt.Z) - Vector3.new(playerPos.X, 0, playerPos.Z)).Magnitude * 0.05
                if score > bestScore then
                    bestScore, bestPos = score, pt
                end
            end
        end
    end
    return bestPos
end

-- Short hop straight up over a mob's attack. Werewolf (measured live, 18 bees): walks at 25,
-- stops 30-50 studs away, then leaps at 200-400 studs/s for 35% HP. A sideways teleport after
-- the leap started still took 2 hits of 7; hopping 15 studs for 0.7 s on the leap, or for 1 s
-- after a big mob stood still for 2 s, took 0 hits and the bees killed it in 28 s. Hovering
-- 35 studs up for longer made it stop attacking and despawn, so the hops stay short and low.
local hopUntil, hopPos = 0, nil
local mobStillSince = setmetatable({}, { __mode = "k" })
local function hopDodgeStep(r, fieldPart, threats)
    local now = os.clock()
    if hopPos then
        if now < hopUntil then
            r.CFrame = CFrame.new(hopPos)
            r.AssemblyLinearVelocity = Vector3.zero
            return true
        end
        hopPos = nil
    end
    for _, th in ipairs(threats or {}) do
        local centerDist = th.dist + th.pad
        if th.speed < 5 then
            mobStillSince[th.model] = mobStillSince[th.model] or now
        else
            mobStillSince[th.model] = nil
        end
        local leaping = th.speed > 55 and (th.closing or 0) > 20 and centerDist < 80
        local still = mobStillSince[th.model]
        local windup = still and now - still > 2.0 and centerDist < 60 and th.radius >= 7
        if leaping or windup then
            mobStillSince[th.model] = nil
            hopPos = Vector3.new(r.Position.X, fieldPart.Position.Y + 18, r.Position.Z)
            hopUntil = now + (leaping and 0.7 or 1.0)
            r.CFrame = CFrame.new(hopPos)
            r.AssemblyLinearVelocity = Vector3.zero
            return true, th
        end
    end
    return false
end

local function tryDodgeDangerousMobByTp(r, fieldPart, threats, dangerous, isDangerous)
    local now = os.clock()
    if (now - lastMobTpAt) < 0.35 then return false end
    local closing = dangerous.closing or 0
    local attacking
    if isDangerous ~= false then
        attacking = (dangerous.dist < 18)
            or (dangerous.predDist < 16)
            or (closing > 12 and dangerous.dist < 26)
    else
        -- Regular mobs: teleport only when walking away is no longer enough
        attacking = (dangerous.dist < 8)
            or (dangerous.predDist < 7)
            or (closing > 20 and dangerous.dist < 13)
    end
    if not attacking then return false end

    local safePt = findSafeTpPoint(fieldPart, threats, r.Position)
    if safePt then
        lastMobTpAt = now
        pcall(function()
            r.AssemblyLinearVelocity = Vector3.zero
            r.AssemblyAngularVelocity = Vector3.zero
        end)
        r.CFrame = CFrame.new(safePt.X, fieldPart.Position.Y + 3, safePt.Z)
        lastDodgeDir = nil
        return true
    end
    return false
end

local function findReadyMobQuestTarget()
    local mobTargets = {}
    for _, mt in ipairs(state.assessment.mobQuestTargets or {}) do
        if not isQuestSkipped(mt) then
            table.insert(mobTargets, mt)
        end
    end
    -- Main bears first, then the quest with the fewest kills left
    table.sort(mobTargets, function(a, b)
        if (a.berries == true) ~= (b.berries == true) then return not a.berries end
        local ma = npcPriorityMult(a.npc)
        local mb = npcPriorityMult(b.npc)
        if ma ~= mb then return ma > mb end
        return ((a.amount or 0) - (a.current or 0)) < ((b.amount or 0) - (b.current or 0))
    end)
    if #mobTargets == 0 then
        activeMobQuestLock = nil
        return nil
    end

    -- Не даём разным квестам на мобов перебивать друг друга: держимся за один квест, пока его готовые мобы не закончатся
    local chosenQuest = activeMobQuestLock
    local hasLocked = false
    if chosenQuest then
        for _, mt in ipairs(mobTargets) do
            if mt.questName == chosenQuest then
                hasLocked = true
                break
            end
        end
    end
    if not hasLocked then
        chosenQuest = mobTargets[1].questName
        activeMobQuestLock = chosenQuest
    end

    local function findForQuest(qFilter)
        local needed = {}
        for _, mt in ipairs(mobTargets) do
            if not qFilter or mt.questName == qFilter then
                needed[mt.monsterType] = mt
            end
        end

        local spawners = workspace:FindFirstChild("MonsterSpawners")
        if not spawners then return nil end

        local stats = getClientStats()
        local mtimes = (stats and type(stats.MonsterTimes) == "table") and stats.MonsterTimes or {}
        local srvNow = math.floor(workspace:GetServerTimeNow())
        local bees = state.assessment.beeCount

        for _, sp in ipairs(spawners:GetChildren()) do
            local mtObj = sp:FindFirstChild("MonsterType")
            local mtype = mtObj and tostring(mtObj.Value)
            local typeCd = mtype and mobTypeCooldownUntil[mtype]
            if mtype and needed[mtype] and not isDeadlyMob(mtype) and not (typeCd and os.clock() < typeCd)
                and not isSpawnerOnCooldown(sp, mtimes, srvNow)
            then
                local lastKill = tonumber(mtimes[sp.Name]) or 0
                local zoneObj = sp:FindFirstChild("Zone") or sp:FindFirstChild("Territory")
                local targetPart = zoneObj and zoneObj.Value
                local fieldName = nil
                if type(targetPart) == "string" then
                    if getFieldPart(targetPart) then
                        fieldName = targetPart
                    end
                elseif typeof(targetPart) == "Instance" or sp:IsA("BasePart") then
                    -- Territory can be a non-field part or a model (Werewolf: WerewolfPlateau);
                    -- then use the nearest field to it, or to the spawner itself
                    local refPos = nil
                    if typeof(targetPart) == "Instance" then
                        if targetPart:IsA("BasePart") then
                            refPos = targetPart.Position
                        elseif targetPart:IsA("Model") then
                            local okP, pv = pcall(function() return targetPart:GetPivot() end)
                            refPos = okP and pv.Position or nil
                        end
                    end
                    if not refPos and sp:IsA("BasePart") then
                        refPos = sp.Position
                    end
                    if typeof(targetPart) == "Instance" and getFieldPart(targetPart.Name) then
                        fieldName = targetPart.Name
                    elseif refPos then
                        local bestF, bestD = nil, 120
                        for _, f in ipairs(FIELDS) do
                            local fp = getFieldPart(f.name)
                            if fp then
                                local d = (fp.Position - refPos).Magnitude
                                if d < bestD then
                                    bestD = d
                                    bestF = f.name
                                end
                            end
                        end
                        fieldName = bestF
                    end
                end
                if fieldName and isFieldUnlocked(fieldName, bees) then
                    return {
                        spawnerName = sp.Name,
                        fieldName = fieldName,
                        monsterType = mtype,
                        quest = needed[mtype],
                        lastKill = lastKill,
                    }
                end
            end
        end
        return nil
    end

    local res = findForQuest(chosenQuest)
    if res then return res end
    -- Если по залоченному квесту все мобы на кд, проверяем остальные квесты на мобов
    res = findForQuest(nil)
    if res then
        activeMobQuestLock = res.quest.questName
        return res
    end
    activeMobQuestLock = nil
    return nil
end

-- Teleport to the hive (mobs never go there) and wait for health to regenerate
local function retreatToHive(reason)
    local hive = state.assessment.hive or findPlayerHive()
    local hiveCF = getHiveCFrame(hive)
    if not hiveCF then return end
    state.status = "Отступление к улью"
    state.reason = reason
    teleportTo(hiveCF)
    local deadline = os.clock() + 20
    while state.alive and state.running and os.clock() < deadline do
        local _, _, h = getCharacter()
        if not h or h.Health <= 0 then break end
        if h.Health >= h.MaxHealth * 0.9 then break end
        task.wait(0.5)
    end
end

-- Returns a reason string if the field must be abandoned right now
local function checkMustLeaveField(fieldName, threats, hum)
    local fp = getFieldPart(fieldName)
    local _, root, _ = getCharacter()
    local mob, _, mobName = nil, nil, nil
    if root then
        mob, _, mobName = findDeadlyMobNear(root.Position, 80)
    end
    if not mob and fp then
        mob, _, mobName = findDeadlyMobNear(fp.Position, math.max(fp.Size.X, fp.Size.Z) * 0.5 + 60)
    end
    if mob then
        fieldAvoidUntil[fieldName] = os.clock() + CONFIG.FieldAvoidSeconds
        local mr = mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart or mob:FindFirstChildWhichIsA("BasePart")
        table.insert(avoidLog, string.format("%s %s mob@%s me@%s", fieldName, tostring(mobName),
            mr and string.format("%.0f,%.0f,%.0f", mr.Position.X, mr.Position.Y, mr.Position.Z) or "?",
            root and string.format("%.0f,%.0f,%.0f", root.Position.X, root.Position.Y, root.Position.Z) or "?"))
        if #avoidLog > 50 then table.remove(avoidLog, 1) end
        return string.format("Рядом %s — уходим с %s на %d с", tostring(mobName), fieldName, CONFIG.FieldAvoidSeconds)
    end
    if hum and #threats > 0 and hum.Health > 0 and hum.Health < hum.MaxHealth * CONFIG.RetreatHealthFraction then
        return string.format("Мало HP (%d%%) рядом с %s — отходим лечиться", math.floor(hum.Health / hum.MaxHealth * 100), threats[1].name)
    end
    return nil
end

-- Drops (mob loot, planter harvest) land as a burst of new tokens where the mob died or the
-- planter stood. Picking "the nearest token on the field" took the bees' ability tokens and left
-- the drop behind, so: snapshot the tokens before, then teleport onto each new one within
-- `radius` of `center` until none are left (a short grace for late ones) or `maxSec` pass.
local collectDrops
local function snapshotTokens()
    local seen = setmetatable({}, { __mode = "k" })
    local tokens = workspace:FindFirstChild("Collectibles")
    for _, t in ipairs(tokens and instanceChildren(tokens) or {}) do seen[t] = true end
    return seen
end

collectDrops = function(center, radius, maxSec, before)
    local tEnd = os.clock() + (maxSec or 8)
    local tries = setmetatable({}, { __mode = "k" })
    local emptySince = nil
    local got = 0
    while os.clock() < tEnd and state.running and state.alive do
        local _, root = getCharacter()
        if not root then break end
        local tokens = workspace:FindFirstChild("Collectibles")
        local best, bestD = nil, math.huge
        for _, t in ipairs(tokens and instanceChildren(tokens) or {}) do
            if t:IsA("BasePart") and not (before and before[t]) and t.Transparency < 0.5 and (tries[t] or 0) < 3 then
                local fromCenter = Vector3.new(t.Position.X - center.X, 0, t.Position.Z - center.Z).Magnitude
                if fromCenter <= radius then
                    local d = (t.Position - root.Position).Magnitude
                    if d < bestD then best, bestD = t, d end
                end
            end
        end
        if not best then
            emptySince = emptySince or os.clock()
            if os.clock() - emptySince > 1.5 then break end
            task.wait(0.2)
        else
            emptySince = nil
            tries[best] = (tries[best] or 0) + 1
            if tries[best] == 1 then got += 1 end
            teleportTo(CFrame.new(best.Position + Vector3.new(0, 1, 0)))
            task.wait(0.2)
        end
    end
    return got
end

local function huntMobQuestStep(mobTarget)
    local fieldPart = getFieldPart(mobTarget.fieldName)
    if not fieldPart then return end

    local fieldCF = fieldPart.CFrame
    updateFieldOutline(fieldPart)
    teleportTo(fieldCF)
    task.wait(0.25)

    local startAt = os.clock()
    local prevMobPositions = setmetatable({}, { __mode = "k" })
    local lastDt = 0.016
    local patrolAngle = 0
    local sawThreat = false
    local clearSince = nil
    local tokensBefore = snapshotTokens()
    local lastMobPos = nil

    while state.alive and state.running do
        local elapsed = os.clock() - startAt
        if elapsed > 35 then break end

        local _, r, h = getCharacter()
        if not r or not h then break end
        if h.WalkSpeed ~= CONFIG.FieldWalkSpeed then
            h.WalkSpeed = CONFIG.FieldWalkSpeed
        end

        local threats = getFieldThreats(fieldPart, r.Position, prevMobPositions, lastDt)
        local leaveReason = checkMustLeaveField(mobTarget.fieldName, threats, h)
        if leaveReason then
            mobSpawnerCooldownUntil[mobTarget.spawnerName] = os.clock() + CONFIG.FieldAvoidSeconds
            -- This mob type hurts too much for the current hive: leave its quests alone for 10 min
            mobTypeCooldownUntil[mobTarget.monsterType] = os.clock() + 600
            retreatToHive(leaveReason)
            break
        end
        if #threats > 0 then
            sawThreat = true
            clearSince = nil
            local dangerous = hasDangerousThreat(threats, state.assessment.beeCount)
            local nt = threats[1]
            lastMobPos = nt.pos
            local hopping, hopFrom = hopDodgeStep(r, fieldPart, threats)
            if hopping then
                state.status = string.format("Прыжок над атакой (%s)", mobTarget.fieldName)
                state.reason = string.format("Атака %s — подскок вверх", (hopFrom or nt).name)
            elseif (dangerous and tryDodgeDangerousMobByTp(r, fieldPart, threats, dangerous, true))
                or tryDodgeDangerousMobByTp(r, fieldPart, threats, nt, false)
            then
                local who = (dangerous or nt).name
                state.status = string.format("ТП за спину: %s (%s)", who, mobTarget.fieldName)
                state.reason = string.format("Атака %s — телепорт в безопасную точку за спину", who)
            else
                state.status = string.format("Квест-моб: %s (%s)", mobTarget.monsterType, mobTarget.fieldName)
                state.reason = string.format("Квест %s (%s) — ждём пчёл и доджим",
                    mobTarget.quest.npc, mobTarget.quest.questName)
                if nt.dist < 26 or nt.predDist < 24 or (nt.closing or 0) > 10 then
                    h:MoveTo(computeDodgePoint(fieldPart, r.Position, threats))
                    if nt.dist < 14 then h.Jump = true end
                else
                    local radius = math.min(fieldPart.Size.X, fieldPart.Size.Z) * 0.25
                    local offset = Vector3.new(math.cos(patrolAngle) * radius, 0, math.sin(patrolAngle) * radius)
                    h:MoveTo(fieldCF.Position + offset)
                end
            end
        else
            if sawThreat then
                clearSince = clearSince or os.clock()
                if os.clock() - clearSince >= 1.5 then
                    -- Собираем лут с убитых мобов перед улетом
                    state.status = "Сбор лута: " .. mobTarget.fieldName
                    state.reason = "Собираем дроп с убитых мобов перед улётом"
                    task.wait(0.6)
                    collectDrops(lastMobPos or fieldCF.Position, 40, 8, tokensBefore)
                    break
                end
            elseif elapsed >= 4.5 then
                mobSpawnerCooldownUntil[mobTarget.spawnerName] = os.clock() + 45
                break
            end
            state.status = string.format("Ожидание моба: %s (%s)", mobTarget.monsterType, mobTarget.fieldName)
            state.reason = string.format("Квест %s (%s)", mobTarget.quest.npc, mobTarget.quest.questName)
            local radius = math.min(fieldPart.Size.X, fieldPart.Size.Z) * 0.2
            local offset = Vector3.new(math.cos(patrolAngle) * radius, 0, math.sin(patrolAngle) * radius)
            h:MoveTo(fieldCF.Position + offset)
        end

        lastDt = RunService.Heartbeat:Wait()
        patrolAngle += lastDt * 1.6
    end
end

-- How many sprinklers each type puts down (Supreme Saturator is a single big one)
local SPRINKLER_COUNT = {
    ["Basic Sprinkler"] = 1, ["Silver Soakers"] = 2, ["Golden Gushers"] = 3,
    ["Diamond Drenchers"] = 4, ["The Supreme Saturator"] = 1,
}
local sprinklerField = nil

-- Sprinklers stay where they were put, so they are placed once per field change,
-- spread in a small ring around the field centre like a player would.
-- Each placement is checked: the character must be inside the field when the call goes out,
-- and a gadget of that type must appear in workspace.Gadgets near it afterwards. Seen live:
-- a teleport by another script at the same moment put the Saturator on Pepper Patch while the
-- bot farmed Strawberry, and the bot then believed Strawberry was done.
-- PlayerActivesCommand {Name = "Sprinkler Builder"} is the game's placement call.
local sprinklerRetryAt = 0

local function sprinklerNear(name, pos, radius)
    local gadgets = workspace:FindFirstChild("Gadgets")
    if not gadgets then return false end
    for _, g in ipairs(instanceChildren(gadgets)) do
        if g.Name == name then
            local part = g:FindFirstChildWhichIsA("BasePart", true)
            if part and (Vector3.new(part.Position.X, 0, part.Position.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude < radius then
                return true
            end
        end
    end
    return false
end

-- Flat check that a point stands over the field (the character is a few studs above the flowers)
local function isPointInField(pos, fieldPart)
    local rel = fieldPart.CFrame:PointToObjectSpace(pos)
    return math.abs(rel.X) <= fieldPart.Size.X * 0.5
        and math.abs(rel.Z) <= fieldPart.Size.Z * 0.5
        and rel.Y >= -3 and rel.Y <= 15
end

local function placeSprinklers(fieldName, fieldCF)
    if os.clock() < sprinklerRetryAt then return end
    local stats = getClientStats()
    local eq = stats and tostring(stats.EquippedSprinkler or "")
    local n = SPRINKLER_COUNT[eq]
    local events = getEventsFolder()
    local ev = events and events:FindFirstChild("PlayerActivesCommand")
    local fieldPart = getFieldPart(fieldName)
    if not n or not ev or not fieldPart then return end
    -- Remembering the field alone was not enough: after an Ant Challenge the bot came back to
    -- its field and put nothing down, believing the sprinkler was still there. So a gadget of
    -- the equipped type has to be standing on the field as well.
    if sprinklerField == fieldName
        and sprinklerNear(eq, fieldCF.Position, math.max(fieldPart.Size.X, fieldPart.Size.Z) * 0.5) then
        return
    end
    state.status = "Спринклеры: " .. fieldName
    state.reason = string.format("Ставим %s (%d шт.)", eq, n)
    local placed = 0
    for i = 1, n do
        if not state.running or not state.alive then break end
        local ang = (i - 1) / n * math.pi * 2
        local off = (n > 1) and Vector3.new(math.cos(ang) * 10, 0, math.sin(ang) * 10) or Vector3.zero
        local spot = fieldCF + off
        teleportTo(spot)
        -- The server places a gadget where it last saw the character; right after a teleport
        -- that can still be the previous field (seen with planters)
        task.wait(1.5)
        local _, r = getCharacter()
        if r and isPointInField(r.Position, fieldPart) then
            pcall(function() ev:FireServer({ Name = "Sprinkler Builder" }) end)
            task.wait(1.1)
            if sprinklerNear(eq, spot.Position, 20) then placed += 1 end
        end
    end
    teleportTo(fieldCF)
    if placed > 0 then
        sprinklerField = fieldName
    else
        -- Nothing appeared where we stood: try again on this field in 30 s
        sprinklerRetryAt = os.clock() + 30
        state.reason = "Спринклер не появился на " .. fieldName .. " — повтор через 30 с"
    end
end

-- Planters. Up to three of the account's own planters stand on fields whose items the account
-- needs (Dark Scythe recipes: strawberries, pineapples, sunflower seeds, blueberries, coconuts),
-- the best reusable ones first, and are harvested once grown and planted again.
-- Measured: PlayerActivesCommand {Name = "<X> Planter"} places one where the server sees the
-- character, so the bot waits after a teleport (one placed right after a teleport landed on the
-- field it had just left); standing next to an own planter shows "Harvest the <X> Planter",
-- with "(It's still growing)" before it is ready, and E then asks to harvest early, so E is only
-- pressed without that suffix. Other players' planters show no prompt of their own.
-- Placed planters are remembered in bss_planters_<UserId>.json, since nothing in the world
-- says whose a planter is.
local managePlanters
do
    local MAX_PLANTERS = 3
    local PLANTER_FIELDS = {
        Red   = { "Strawberry Field", "Pineapple Patch", "Sunflower Field", "Blue Flower Field", "Coconut Field" },
        Blue  = { "Blue Flower Field", "Pineapple Patch", "Strawberry Field", "Sunflower Field", "Coconut Field" },
        White = { "Pineapple Patch", "Sunflower Field", "Coconut Field", "Strawberry Field", "Blue Flower Field" },
    }
    local HttpService = game:GetService("HttpService")
    local file = "bss_planters_" .. tostring(player.UserId) .. ".json"
    local records = nil          -- { {name=, field=, x=, y=, z=, readyAt=} }
    local lastRun = 0
    local planterBackoff = {}

    local function load()
        if records then return end
        records = {}
        if isfile and readfile and isfile(file) then
            local ok, data = pcall(function() return HttpService:JSONDecode(readfile(file)) end)
            if ok and type(data) == "table" then records = data end
        end
    end
    local function save()
        if writefile then pcall(writefile, file, HttpService:JSONEncode(records)) end
    end

    local function planterTypes()
        local mod = ReplicatedStorage:FindFirstChild("PlanterTypes")
        local ok, PT = pcall(require, mod)
        if not ok or type(PT) ~= "table" then return nil end
        return PT
    end

    local function promptText()
        local pg = player:FindFirstChild("PlayerGui")
        local sg = pg and pg:FindFirstChild("ScreenGui")
        local btn = sg and sg:FindFirstChild("ActivateButton", true)
        if not btn or not btn.Visible then return "" end
        local lbl = btn:FindFirstChild("TextBox", true) or btn:FindFirstChildWhichIsA("TextLabel", true)
        return lbl and lbl.Text or ""
    end

    local function invKey(def)
        return string.gsub(def.Name, "[%s%-]", "") .. "Planter"
    end
    local function invCount(displayName)
        local PT = planterTypes()
        local stats = getQuestStats(0)
        if not PT or not stats or type(stats.Eggs) ~= "table" then return nil end
        for typeName, t in pairs(PT.GetTypes() or {}) do
            local def = type(t) == "table" and t or PT.Get(typeName)
            if type(def) == "table" and def.DisplayName == displayName then
                return tonumber(stats.Eggs[invKey(def)]) or 0
            end
        end
        return nil
    end

    local function planterModelNear(displayName, pos, radius)
        local folder = workspace:FindFirstChild("Planters")
        if not folder then return nil end
        for _, m in ipairs(instanceChildren(folder)) do
            if m.Name == displayName and m:IsA("Model") and (m:GetPivot().Position - pos).Magnitude <= radius then
                return m
            end
        end
        return nil
    end

    -- A reusable planter that is out of the inventory, was placed recently (PlayerActiveTimes) and
    -- has no record is ours and lost: seen, a Tacky Planter grown on Sunflower Field for hours with
    -- no record. Its model is the one of that name on a wanted field not already recorded.
    local function adoptLost()
        local PT = planterTypes()
        local stats = getQuestStats(0)
        if not PT or not stats or type(stats.Eggs) ~= "table" or type(stats.PlayerActiveTimes) ~= "table" then return end
        local recorded = {}
        for _, rec in ipairs(records) do recorded[rec.name] = true end
        local folder = workspace:FindFirstChild("Planters")
        local fields = PLANTER_FIELDS[CONFIG.HiveColor] or PLANTER_FIELDS.Red
        local now = os.time()
        for typeName, t in pairs(PT.GetTypes() or {}) do
            local def = type(t) == "table" and t or PT.Get(typeName)
            if type(def) == "table" and def.Reusable and def.DisplayName and def.MaxGrowth
                and not recorded[def.DisplayName] and (tonumber(stats.Eggs[invKey(def)]) or 0) == 0 then
                local placedAt = tonumber(stats.PlayerActiveTimes[def.DisplayName])
                if placedAt and now - placedAt < def.MaxGrowth * 3 then
                    for _, m in ipairs(folder and instanceChildren(folder) or {}) do
                        if m.Name == def.DisplayName and m:IsA("Model") then
                            local pos = m:GetPivot().Position
                            for _, field in ipairs(fields) do
                                local fp = getFieldPart(field)
                                if fp and isPointInField(pos + Vector3.new(0, 2, 0), fp) then
                                    local zones = type(def.GrowthMultipliers) == "table" and def.GrowthMultipliers.Zones
                                    local bonus = (type(zones) == "table" and tonumber(zones[field])) or 1
                                    table.insert(records, {
                                        name = def.DisplayName, field = field, x = pos.X, y = pos.Y, z = pos.Z,
                                        readyAt = math.floor(placedAt + def.MaxGrowth / bonus) + 60,
                                    })
                                    recorded[def.DisplayName] = true
                                    save()
                                    break
                                end
                            end
                        end
                        if recorded[def.DisplayName] then break end
                    end
                end
            end
        end
    end

    local function harvestReady()
        local now = os.time()
        for i = #records, 1, -1 do
            local rec = records[i]
            if not state.running or not state.alive then return end
            if now >= (rec.readyAt or 0) then
                local pos = Vector3.new(rec.x, rec.y, rec.z)
                state.status = "Плантер: сбор " .. rec.name
                state.reason = "Плантер на " .. tostring(rec.field) .. " вырос"
                teleportTo(CFrame.new(pos + Vector3.new(4, 3, 0)))
                task.wait(1.5)
                local txt = promptText()
                if string.find(txt, "Harvest", 1, true) and not string.find(txt, "growing", 1, true) then
                    -- Checked by the planter coming back into the inventory (and the model going),
                    -- not by the model alone
                    local before = invCount(rec.name)
                    local tokensBefore = snapshotTokens()
                    pressKeyE()
                    task.wait(3)
                    local after = invCount(rec.name)
                    if (before and after and after > before) or not planterModelNear(rec.name, pos, 15) then
                        table.remove(records, i)
                        save()
                        -- The harvest scatters its tokens around the planter: pick them up
                        state.status = "Плантер: сбор наград " .. rec.name
                        collectDrops(pos, 35, 12, tokensBefore)
                    else
                        rec.readyAt = now + 60 -- the press did not take: try again in a minute
                        save()
                    end
                elseif string.find(txt, "growing", 1, true) then
                    rec.readyAt = now + 900 -- grows slower than its nominal time; look again later
                    save()
                elseif not planterModelNear(rec.name, pos, 15) then
                    table.remove(records, i) -- harvested by hand or gone
                    save()
                end
            end
        end
    end

    local function plantMissing()
        local free = MAX_PLANTERS - #records
        if free <= 0 then return end
        local PT = planterTypes()
        local stats = getQuestStats(0)
        if not PT or not stats or type(stats.Eggs) ~= "table" then return end
        local fields = PLANTER_FIELDS[CONFIG.HiveColor] or PLANTER_FIELDS.Red
        local used = {}
        for _, rec in ipairs(records) do used[rec.field] = true; used[rec.name] = true end

        -- Every (reusable planter we hold, wanted field) pair, scored by rewards per hour with the
        -- planter's own growth bonus on that field, and the field's place in the wanted list
        local pairs_ = {}
        for typeName, t in pairs(PT.GetTypes() or {}) do
            local def = type(t) == "table" and t or PT.Get(typeName)
            if type(def) == "table" and def.Reusable and def.DisplayName and def.MaxGrowth then
                local key = string.gsub(def.Name, "[%s%-]", "") .. "Planter"
                local have = tonumber(stats.Eggs[key]) or 0
                if have > 0 and not used[def.DisplayName]
                    and not (planterBackoff[def.DisplayName] and os.clock() < planterBackoff[def.DisplayName]) then
                    for fi, field in ipairs(fields) do
                        if not used[field] and isFieldUnlocked(field, state.assessment.beeCount) then
                            local zones = type(def.GrowthMultipliers) == "table" and def.GrowthMultipliers.Zones
                            local bonus = (type(zones) == "table" and tonumber(zones[field])) or 1
                            local score = (tonumber(def.RewardCapacity) or 1) * bonus * (1 - 0.12 * (fi - 1))
                            table.insert(pairs_, { def = def, field = field, bonus = bonus, score = score })
                        end
                    end
                end
            end
        end
        table.sort(pairs_, function(a, b) return a.score > b.score end)

        for _, p in ipairs(pairs_) do
            if free <= 0 or not state.running or not state.alive then break end
            if not used[p.field] and not used[p.def.DisplayName] then
                local fp = getFieldPart(p.field)
                if fp then
                    state.status = string.format("Плантер: %s -> %s", p.def.DisplayName, p.field)
                    state.reason = "Ставим лучший плантер на поле с нужными ресурсами"
                    teleportTo(CFrame.new(fp.Position + Vector3.new(0, 4, 0)))
                    task.wait(3) -- the server must see the character on this field first
                    -- Placement is confirmed by the inventory count dropping or a new model of this
                    -- name by the character. Waiting 8 s for any model of the name on the field
                    -- missed one placement, which then went unrecorded and was never harvested.
                    local existing = {}
                    local folder = workspace:FindFirstChild("Planters")
                    for _, m in ipairs(folder and instanceChildren(folder) or {}) do existing[m] = true end
                    local before = invCount(p.def.DisplayName)
                    fireEvent("PlayerActivesCommand", { Name = p.def.DisplayName })
                    local model, placed, t0 = nil, false, os.clock()
                    repeat
                        task.wait(0.5)
                        for _, m in ipairs(folder and instanceChildren(folder) or {}) do
                            if not existing[m] and m.Name == p.def.DisplayName and m:IsA("Model")
                                and (m:GetPivot().Position - fp.Position).Magnitude <= math.max(fp.Size.X, fp.Size.Z) then
                                model = m
                            end
                        end
                        if not model and os.clock() - t0 > 2 then
                            local now = invCount(p.def.DisplayName)
                            placed = before and now and now < before
                        end
                    until model or os.clock() - t0 > 15
                    if model or placed then
                        local _, cr = getCharacter()
                        local pos = model and model:GetPivot().Position or (cr and cr.Position) or fp.Position
                        table.insert(records, {
                            name = p.def.DisplayName, field = p.field, x = pos.X, y = pos.Y, z = pos.Z,
                            readyAt = os.time() + math.floor(p.def.MaxGrowth / p.bonus) + 60,
                        })
                        save()
                        used[p.field] = true; used[p.def.DisplayName] = true
                        free -= 1
                    else
                        planterBackoff[p.def.DisplayName] = os.clock() + 1800
                    end
                end
            end
        end
    end

    managePlanters = function()
        if os.clock() - lastRun < 60 then return false end
        lastRun = os.clock()
        load()
        local _, root = getCharacter()
        local back = root and root.CFrame
        local before = #records
        adoptLost()
        local readyAny = false
        for _, rec in ipairs(records) do if os.time() >= (rec.readyAt or 0) then readyAny = true end end
        if not readyAny and #records >= MAX_PLANTERS then return false end
        harvestReady()
        plantMissing()
        if back then teleportTo(back) end
        state.planters = records
        return true
    end
end

-- Bosses on their respawn timers. A spawner whose TimerLabel is hidden is ready (shown, it
-- counts down). Standing in the boss's territory spawns it. Seen on the main account (48 bees):
-- King Beetle, 2500 HP, died in 22 s with the player standing still, health down to 78. Standing
-- still is not safe against the harder ones, so the player circles the boss at a distance and
-- widens the circle when hurt, then picks up the loot where it died.
local runBosses
do
    local BOSSES = {
        { spawner = "King Beetle Cave", name = "King Beetle",    radius = 28, maxSec = 180 },
        -- Its lair is a corridor 690 x 32 studs: circling walked into the walls and the bear killed
        -- the player at full health, so it is kept at a distance along the corridor instead
        { spawner = "TunnelBear",       name = "Tunnel Bear",    radius = 50, maxSec = 180, corridor = true },
        -- Fought from the field, in front of it only: its territory centre is in the shop, 12 studs
        -- in front took 100 -> 19 in one claw, the field centre 100 -> 29 in a second from
        -- coconuts. Each coconut is marked by a Spotlight part ~0.2 s before it lands.
        -- Off until its coconut marks can be read: four fights on the main account (48 bees) all
        -- ended with the player dead within 20 s and the crab at 245K+ of 250K
        { spawner = "CoconutCrab",      name = "Coconut Crab",   radius = 50, maxSec = 600, front = true, off = true },
        -- ~415K HP, ~1K a second from the main hive (48 bees): about 7 minutes.
        -- Only while a quest wants Rage tokens (Riley's "Rampage": 191 of them came at ~1 a
        -- minute from farming). Its MonsterLevel is a ModuleScript (a function of the player),
        -- not a number, so the level check is skipped for it.
        { spawner = "Commando Chick",   name = "Commando Chick", radius = 32, maxSec = 600, needTokens = "Rage", anyLevel = true },
    }
    local retryAt = {}
    local lastCheck = 0

    local function tokensWanted(tag)
        for _, t in ipairs(state.assessment.tokenTargets or {}) do
            if t.tag == tag and (t.current or 0) < (t.amount or 0) and not isQuestSkipped(t) then return true end
        end
        return false
    end

    -- Average level of the bees in the hive (stats.Honeycomb[x][y].Lvl)
    local function avgBeeLevel()
        local stats = getClientStats()
        local comb = stats and stats.Honeycomb
        if type(comb) ~= "table" then return nil end
        local sum, n = 0, 0
        for _, col in pairs(comb) do
            if type(col) == "table" then
                for _, cell in pairs(col) do
                    if type(cell) == "table" and tonumber(cell.Lvl) then
                        sum += tonumber(cell.Lvl)
                        n += 1
                    end
                end
            end
        end
        return n > 0 and sum / n or nil
    end

    local function spawnerReady(sp)
        local lbl = sp:FindFirstChild("TimerLabel", true)
        local gui = sp:FindFirstChild("TimerGui", true)
        if not lbl then return false end
        return not (lbl.Visible and (not gui or gui.Enabled))
    end

    local function findBoss(name, near)
        local monsters = workspace:FindFirstChild("Monsters")
        local best, bestD = nil, 250
        for _, m in ipairs(monsters and instanceChildren(monsters) or {}) do
            if m:IsA("Model") and string.sub(m.Name, 1, #name) == name then
                local ok, pv = pcall(function() return m:GetPivot().Position end)
                if ok then
                    local d = (pv - near).Magnitude
                    if d < bestD then best, bestD = m, d end
                end
            end
        end
        return best
    end

    local function territoryCenter(sp, b)
        local zone = sp:FindFirstChild("Zone")
        local zfp = zone and zone:IsA("StringValue") and getFieldPart(zone.Value)
        if b and b.front and zfp then return zfp.Position + Vector3.new(0, 3, 0) end
        local terr = sp:FindFirstChild("Territory")
        local t = terr and terr:IsA("ObjectValue") and terr.Value
        if t and t:IsA("BasePart") then return t.Position end
        local zone = sp:FindFirstChild("Zone")
        local fp = zone and zone:IsA("StringValue") and getFieldPart(zone.Value)
        if fp then return fp.Position + Vector3.new(0, 3, 0) end
        return sp:IsA("BasePart") and sp.Position or nil
    end

    local function fight(b, sp)
        local center = territoryCenter(sp, b)
        if not center then return false end
        state.status = "Босс: " .. b.name
        state.reason = "Таймер босса готов, идём в его логово"
        teleportTo(CFrame.new(center + Vector3.new(0, 3, 0)))
        local t0 = os.clock()
        local boss
        while os.clock() - t0 < 20 and state.running do
            boss = findBoss(b.name, center)
            if boss then break end
            task.wait(0.5)
        end
        if not boss then return false end
        local angle, lastPos = 0, nil
        local lastHp, strafeDir = nil, 1
        state.crabLog = {}
        local lastT = os.clock()
        while state.running and state.alive and boss.Parent and os.clock() - t0 < b.maxSec do
            local _, root, hum = getCharacter()
            if not root or not hum or hum.Health <= 0 then break end
            if hum.WalkSpeed ~= CONFIG.FieldWalkSpeed then hum.WalkSpeed = CONFIG.FieldWalkSpeed end
            local ok, bpos = pcall(function() return boss:GetPivot().Position end)
            if not ok then break end
            lastPos = bpos
            local bh = boss:FindFirstChildOfClass("Humanoid")
            if bh and bh.Health <= 0 then break end
            local hurt = hum.MaxHealth > 0 and hum.Health / hum.MaxHealth < 0.5
            local radius = hurt and b.radius * 1.6 or b.radius
            if b.front then
                -- Measured: standing still anywhere on the field was hit ~4.8 s after arriving, two
                -- coconuts of 36 each even 62 studs away; strafing sideways along the far edge in
                -- front of it took no hit in 14 s. So: the far edge of the field, in front (the
                -- crab's LookVector is 90 degrees off its claws, so the front is taken as the
                -- direction from the crab into the field), running side to side without stopping.
                -- Never behind it.
                local zone = sp:FindFirstChild("Zone")
                local fpz = zone and getFieldPart(zone.Value)
                if fpz then
                    local toField = Vector3.new(fpz.Position.X - bpos.X, 0, fpz.Position.Z - bpos.Z)
                    local front = toField.Magnitude > 1 and toField.Unit or Vector3.new(0, 0, -1)
                    local relFront = fpz.CFrame:VectorToObjectSpace(front)
                    -- Pick the field axis closest to "front" and stand 6 studs in from that edge
                    local useX = math.abs(relFront.X) > math.abs(relFront.Z)
                    local depth = useX and (fpz.Size.X * 0.5 - 6) * (relFront.X >= 0 and 1 or -1)
                        or (fpz.Size.Z * 0.5 - 6) * (relFront.Z >= 0 and 1 or -1)
                    local width = (useX and fpz.Size.Z or fpz.Size.X) * 0.5 - 8
                    local span = math.min(40, width)
                    local myRel = fpz.CFrame:PointToObjectSpace(root.Position)
                    local myLat = useX and myRel.Z or myRel.X
                    local dodging = false
                    if math.abs(myLat - strafeDir * span) < 4 then strafeDir = -strafeDir end
                    -- Its attacks are telegraphed ~0.8 s ahead by zero-thickness Parts in Particles
                    -- (0 x 0 x 27..68, white for the claw sweep across the field, red for coconuts),
                    -- a line from the crab towards where it will land. Seen: hits 0.8 s after a
                    -- 68-stud line reached the player. Step across any line passing within 10 studs.
                    local particles = workspace:FindFirstChild("Particles")
                    for _, x in ipairs(particles and instanceChildren(particles) or {}) do
                        if x:IsA("BasePart") and x.Size.X < 0.6 and x.Size.Y < 0.6 and x.Size.Z > 5 then
                            local cf = x.CFrame
                            local half = x.Size.Z * 0.5
                            local rel = cf:PointToObjectSpace(root.Position)
                            local along = math.clamp(rel.Z, -half, half)
                            local nearest = cf:PointToWorldSpace(Vector3.new(0, 0, along))
                            local off = Vector3.new(root.Position.X - nearest.X, 0, root.Position.Z - nearest.Z)
                            if off.Magnitude < 10 then
                                local xr = fpz.CFrame:PointToObjectSpace(nearest)
                                local xLat = useX and xr.Z or xr.X
                                strafeDir = (myLat >= xLat) and 1 or -1
                                dodging = true
                            end
                        elseif x.Name == "Spotlight" and x:IsA("BasePart") then
                            local xr = fpz.CFrame:PointToObjectSpace(x.Position)
                            local xLat = useX and xr.Z or xr.X
                            if math.abs(xLat - myLat) < x.Size.X * 0.5 + 8 then
                                strafeDir = (myLat >= xLat) and 1 or -1
                            end
                        end
                    end
                    -- Dodging: a short hop across the line rather than the whole run to the far side
                    local latGoal = dodging and math.clamp(myLat + strafeDir * 22, -span, span) or strafeDir * span
                    local goalRel = useX and Vector3.new(depth, 0, latGoal) or Vector3.new(latGoal, 0, depth)
                    local goal = fpz.CFrame:PointToWorldSpace(goalRel)
                    goal = Vector3.new(goal.X, root.Position.Y, goal.Z)
                    local behind = Vector3.new(root.Position.X - bpos.X, 0, root.Position.Z - bpos.Z):Dot(front) < 0
                    if behind or not isPointInField(root.Position, fpz) then
                        teleportTo(CFrame.new(goal + Vector3.new(0, 3, 0)))
                    else
                        hum:MoveTo(goal)
                    end
                end
                state.status = "Босс: " .. b.name
                state.reason = string.format("HP босса %s, у нас %d%%", bh and formatNumber(math.floor(bh.Health)) or "?",
                    hum.MaxHealth > 0 and math.floor(hum.Health / hum.MaxHealth * 100) or 0)
                if lastHp and hum.Health < lastHp - 4 then
                    state.crabLog = state.crabLog or {}
                    table.insert(state.crabLog, string.format("%.1f HIT %.0f->%.0f", os.clock() - t0, lastHp, hum.Health))
                end
                lastHp = hum.Health
                task.wait(0.05)
                continue
            end
            local terrObj = sp:FindFirstChild("Territory")
            local terr = terrObj and terrObj:IsA("ObjectValue") and terrObj.Value
            if b.corridor and terr and terr:IsA("BasePart") then
                -- Along the corridor's long axis (X of the part): stay `radius` from the bear on the
                -- side with more room; when it gets within 30, teleport to the other side of it
                local half = terr.Size.X * 0.5 - 8
                local bx = terr.CFrame:PointToObjectSpace(bpos).X
                local my = terr.CFrame:PointToObjectSpace(root.Position)
                local side = (my.X >= bx) and 1 or -1
                if math.abs(bx + side * radius) > half then side = -side end
                local gx = math.clamp(bx + side * radius, -half, half)
                local goal = terr.CFrame:PointToWorldSpace(Vector3.new(gx, my.Y, 0))
                if math.abs(my.X - bx) < 30 or math.abs(my.Z) > terr.Size.Z * 0.5 then
                    teleportTo(CFrame.new(goal + Vector3.new(0, 2, 0)))
                else
                    hum:MoveTo(goal)
                end
                state.status = "Босс: " .. b.name
                state.reason = string.format("HP босса %s, у нас %d%%", bh and formatNumber(math.floor(bh.Health)) or "?",
                    hum.MaxHealth > 0 and math.floor(hum.Health / hum.MaxHealth * 100) or 0)
                task.wait(0.1)
                continue
            end
            local now = os.clock()
            local dt = now - lastT
            lastT = now
            -- Walk round the boss: a charge or a lunge aimed at where the player stood misses
            angle += dt * (CONFIG.FieldWalkSpeed / radius)
            local goal = Vector3.new(bpos.X + math.cos(angle) * radius, root.Position.Y, bpos.Z + math.sin(angle) * radius)
            -- Too far (thrown off or the boss moved): teleport back to the circle
            if (Vector3.new(root.Position.X, 0, root.Position.Z) - Vector3.new(bpos.X, 0, bpos.Z)).Magnitude > radius * 2.5 then
                teleportTo(CFrame.new(goal + Vector3.new(0, 3, 0)))
            else
                hum:MoveTo(goal)
            end
            state.status = "Босс: " .. b.name
            state.reason = string.format("HP босса %s, у нас %d%%", bh and formatNumber(math.floor(bh.Health)) or "?",
                hum.MaxHealth > 0 and math.floor(hum.Health / hum.MaxHealth * 100) or 0)
            task.wait(0.1)
        end
        -- A boss also vanishes when the player dies or leaves, so only the spawner's timer
        -- showing up again counts as a kill (seen: the crab "killed" while the player nearly died)
        local killed = false
        if not boss.Parent or (boss:FindFirstChildOfClass("Humanoid") and boss:FindFirstChildOfClass("Humanoid").Health <= 0) then
            local tk = os.clock()
            while os.clock() - tk < 5 and not killed do
                killed = not spawnerReady(sp)
                if not killed then task.wait(0.5) end
            end
        end
        if killed and lastPos then
            -- Loot falls where it died, or along the lair (Tunnel Bear drops a line of tokens down
            -- the corridor; a 70-stud radius around the body left most of it behind). Search the
            -- whole territory, revisit a token that is still there, until none are left or 30 s.
            state.status = "Босс: " .. b.name .. " — лут"
            state.reason = "Собираем дроп босса"
            task.wait(1.5)
            local terrObj = sp:FindFirstChild("Territory")
            local terr = terrObj and terrObj:IsA("ObjectValue") and terrObj.Value
            local function inLair(pos)
                if (pos - lastPos).Magnitude < 90 then return true end
                if terr and terr:IsA("BasePart") then
                    local rel = terr.CFrame:PointToObjectSpace(pos)
                    return math.abs(rel.X) <= terr.Size.X * 0.5 + 10 and math.abs(rel.Z) <= terr.Size.Z * 0.5 + 10
                        and math.abs(rel.Y) <= terr.Size.Y * 0.5 + 15
                end
                return false
            end
            local tEnd = os.clock() + 30
            local tries = {}
            local emptySince = nil
            while os.clock() < tEnd and state.running do
                local _, root = getCharacter()
                if not root then break end
                local tokens = workspace:FindFirstChild("Collectibles")
                local best, bestD = nil, math.huge
                for _, t in ipairs(tokens and instanceChildren(tokens) or {}) do
                    if t:IsA("BasePart") and t.Transparency < 0.3 and (tries[t] or 0) < 4 and inLair(t.Position) then
                        local d = (t.Position - root.Position).Magnitude
                        if d < bestD then best, bestD = t, d end
                    end
                end
                if not best then
                    -- Tokens of a line drop keep landing for a moment after the kill
                    emptySince = emptySince or os.clock()
                    if os.clock() - emptySince > 3 then break end
                    task.wait(0.3)
                else
                    emptySince = nil
                    tries[best] = (tries[best] or 0) + 1
                    teleportTo(CFrame.new(best.Position + Vector3.new(0, 1, 0)))
                    task.wait(0.25)
                end
            end
        end
        return killed
    end

    runBosses = function()
        if not CONFIG.FarmBosses or os.clock() - lastCheck < 60 then return false end
        lastCheck = os.clock()
        local spawners = workspace:FindFirstChild("MonsterSpawners")
        if not spawners then return false end
        -- Fought only when the hive's average bee level is at least the boss's level + 2
        -- (MonsterLevel on the spawner: King Beetle 7, Tunnel Bear 9, Coconut Crab 12)
        local avg = avgBeeLevel()
        for _, b in ipairs(BOSSES) do
            local sp = spawners:FindFirstChild(b.spawner)
            local lvlObj = sp and sp:FindFirstChild("MonsterLevel")
            local bossLvl = lvlObj and lvlObj:IsA("ValueBase") and tonumber(lvlObj.Value)
            local lvlOk = (b.anyLevel and (not b.needTokens or tokensWanted(b.needTokens)))
                or (not b.needTokens and bossLvl and avg and avg >= bossLvl + 2)
            if sp and not b.off and lvlOk and os.clock() >= (retryAt[b.name] or 0) and spawnerReady(sp) then
                local killed = fight(b, sp)
                -- Not killed (no spawn, timed out, died): leave it for 15 min
                retryAt[b.name] = os.clock() + (killed and 120 or 900)
                state.bossLog = state.bossLog or {}
                table.insert(state.bossLog, string.format("%s %s %s", os.date("%H:%M"), b.name, killed and "убит" or "не убит"))
                if #state.bossLog > 30 then table.remove(state.bossLog, 1) end
                refreshStatsNow()
                return true
            end
        end
        return false
    end
end

-- Ant Challenge for "Defeat N <...> Ants" quest tasks (Fire, Flying, Army and Giant Ants only
-- live there). ToyEvent "Ant Challenge" at the toy uses one Ant Pass and moves the player onto
-- Ant Field by itself; seen on the main account (48 bees), standing still for 60 s: 5 Fire Ants
-- and ~70 other ants killed, health dipped to 66 once and came back. The challenge ends when
-- the player leaves the field or dies, so the bot stands there until the ants stop coming,
-- the quests are done or MAX_SECONDS pass.
local runAntChallenge
do
    local MAX_SECONDS = 360
    local lastTry = 0

    local function antTasksLeft()
        local n = 0
        for _, mt in ipairs(state.assessment.mobQuestTargets or {}) do
            local t = string.lower(tostring(mt.monsterType or ""))
            if string.find(t, "ant$") and (mt.current or 0) < (mt.amount or 0) and not isQuestSkipped(mt)
                and not (state.assessment.endgame and ENDGAME_LOW_PRIORITY_NPC[mt.npc]) then
                n += (mt.amount or 0) - (mt.current or 0)
            end
        end
        return n
    end

    -- Standing still is the safe default: in the first run the player stood the whole minute
    -- and health dipped once, to 66; a version that chased tokens and stepped away from ants
    -- walked into them and the Fire Ants' flames and dropped to 8. So a token is fetched only
    -- when no ant is within 25 studs of the player or of the token, and the step stays inside
    -- the field, because leaving it ends the challenge.
    local function antStep(fp, root, hum)
        local monsters = workspace:FindFirstChild("Monsters")
        local ants = {}
        for _, m in ipairs(monsters and instanceChildren(monsters) or {}) do
            if string.find(m.Name, "Ant", 1, true) and m:IsA("Model") then
                local ok, pos = pcall(function() return m:GetPivot().Position end)
                if ok then table.insert(ants, pos) end
            end
        end
        local function clear(p)
            for _, a in ipairs(ants) do
                if (Vector3.new(a.X, 0, a.Z) - Vector3.new(p.X, 0, p.Z)).Magnitude < 25 then return false end
            end
            return true
        end
        local here = root.Position
        if not clear(here) then hum:MoveTo(here) return end
        local tokens = workspace:FindFirstChild("Collectibles")
        local best, bestD = nil, 30
        for _, t in ipairs(tokens and instanceChildren(tokens) or {}) do
            if t:IsA("BasePart") and t.Transparency < 0.3 and isPointInField(t.Position, fp) and clear(t.Position) then
                local dist = (t.Position - here).Magnitude
                if dist < bestD then best, bestD = t, dist end
            end
        end
        if not best then return end
        local rel = fp.CFrame:PointToObjectSpace(best.Position)
        local hx, hz = fp.Size.X / 2 - 4, fp.Size.Z / 2 - 4
        rel = Vector3.new(math.clamp(rel.X, -hx, hx), 0, math.clamp(rel.Z, -hz, hz))
        hum:MoveTo(fp.CFrame:PointToWorldSpace(rel))
    end

    -- The reward window offers the challenge's amulet; the old one is kept. "Keep Old" is
    -- RewardsPopUp.NoButton, clicked at its screen position (seen: IncomingAmulets emptied,
    -- old amulet kept).
    local function keepOldAmulet()
        local pg = player:FindFirstChild("PlayerGui")
        if not pg or not VirtualInputManager then return false end
        local t0 = os.clock()
        while os.clock() - t0 < 20 do
            for _, g in ipairs(pg:GetDescendants()) do
                if typeof(g) == "Instance" and g:IsA("GuiButton") and g.Visible then
                    local txt = g:IsA("TextButton") and g.Text or ""
                    local lbl = g:FindFirstChildWhichIsA("TextLabel", true)
                    if lbl then txt = txt .. " " .. lbl.Text end
                    if string.find(txt, "Keep Old", 1, true) then
                        local inset = game:GetService("GuiService"):GetGuiInset()
                        local p = g.AbsolutePosition + g.AbsoluteSize / 2 + inset
                        clickAt(p.X, p.Y)
                        return true
                    end
                end
            end
            task.wait(1)
        end
        return false
    end

    local function antsOnField(fp)
        local monsters = workspace:FindFirstChild("Monsters")
        if not monsters then return 0 end
        local n = 0
        for _, m in ipairs(instanceChildren(monsters)) do
            if string.find(m.Name, "Ant", 1, true) and m:IsA("Model") then
                local ok, pos = pcall(function() return m:GetPivot().Position end)
                if ok and isPointInField(pos, fp) then n += 1 end
            end
        end
        return n
    end

    local lastRun = -math.huge
    runAntChallenge = function()
        local every = (CONFIG.AntChallengeEveryMinutes or 0) * 60
        if every <= 0 or os.clock() - lastRun < every then return false end
        if os.clock() - lastTry < 30 then return false end
        lastTry = os.clock()
        if antTasksLeft() <= 0 then return false end
        -- A finished quest is handed in first (at the hive trip), not after a minute of ants
        for _, qt in ipairs(state.assessment.questTargets or {}) do
            if qt.canComplete and not isIgnoredQuestNpc(qt.npc) then return false end
        end
        local stats = getQuestStats(0)
        local passes = stats and type(stats.Eggs) == "table" and tonumber(stats.Eggs.AntPass) or 0
        if passes <= 0 then return false end
        local toy = workspace:FindFirstChild("Toys") and workspace.Toys:FindFirstChild("Ant Challenge")
        local tp = toy and (toy:FindFirstChild("Platform") or toy:FindFirstChildWhichIsA("BasePart", true))
        local fp = getFieldPart("Ant Field")
        if not tp or not fp then return false end

        lastRun = os.clock()
        state.status = "Ant Challenge"
        state.reason = string.format("Квесты на муравьёв: осталось %d, пропусков %d", antTasksLeft(), passes)
        teleportTo(tp.CFrame + Vector3.new(0, 4, 0))
        task.wait(2)
        fireEvent("ToyEvent", "Ant Challenge")
        task.wait(4)
        local _, root = getCharacter()
        if not root or not isPointInField(root.Position, fp) then
            lastRun = -math.huge
            lastTry = os.clock() + 1800 -- not started (cooldown or no pass): try again much later
            return true
        end
        local t0, quietSince = os.clock(), nil
        local lastCheck = 0
        while state.running and state.alive and os.clock() - t0 < MAX_SECONDS do
            task.wait(0.3)
            local _, r, hum = getCharacter()
            root = r
            if not root or not hum or not isPointInField(root.Position, fp) then break end -- died or moved off
            antStep(fp, root, hum)
            if os.clock() - lastCheck < 2 then continue end
            lastCheck = os.clock()
            if antsOnField(fp) == 0 then
                quietSince = quietSince or os.clock()
                if os.clock() - quietSince > 12 then break end
            else
                quietSince = nil
            end
            state.status = "Ant Challenge"
            state.reason = string.format("Стоим на Ant Field, %d с", math.floor(os.clock() - t0))
        end
        state.status = "Ant Challenge: амулет"
        state.reason = "Оставляем старый амулет"
        keepOldAmulet()
        refreshStatsNow()
        return true
    end
end

-- Bloom petals (Riley/Bucko "Petals" quests). Blooms live in workspace.Happenings.PoppablePlants as
-- Models whose Petal parts carry the colour. Seen live: standing next to a red bloom while swinging
-- the tool broke it in 0.3 s, three workspace.Particles.PetalPart flew out, and touching each one
-- moved "Catch Red Bloom Petals" from 3 to 6.
local huntBlooms
do
    -- Red is measured; the blue and white petal colours are INFERRED from blooms seen on blue/white fields
    local PETAL_COLORS = {
        Red = { ["Bright red"] = true, ["Really red"] = true },
        Blue = { ["Lapis"] = true, ["Cyan"] = true, ["Bright blue"] = true },
        White = { ["Institutional white"] = true },
    }
    local lastHunt = 0
    local badBloom = setmetatable({}, { __mode = "k" })

    -- Petals per colour on one bloom. Blooms can be mixed (seen: Lime green + Cyan + Bright yellow),
    -- and each Petal part flies out as one petal, so a mixed bloom still gives some of a colour.
    local function bloomPetals(b)
        local counts, names = {}, {}
        for _, c in ipairs(instanceChildren(b)) do
            if c.Name == "Petal" and c:IsA("BasePart") then
                local bc = c.BrickColor.Name
                table.insert(names, bc)
                for name, set in pairs(PETAL_COLORS) do
                    if set[bc] then counts[name] = (counts[name] or 0) + 1 end
                end
            end
        end
        return counts, table.concat(names, ",")
    end

    local function bloomField(pos)
        local zones = workspace:FindFirstChild("FlowerZones")
        if not zones then return nil end
        for _, f in ipairs(instanceChildren(zones)) do
            if f:IsA("BasePart") then
                local rel = f.CFrame:PointToObjectSpace(pos)
                if math.abs(rel.X) <= f.Size.X / 2 and math.abs(rel.Z) <= f.Size.Z / 2 and math.abs(rel.Y) < 25 then
                    return f.Name
                end
            end
        end
        return nil
    end

    -- A bloom that some active petal task can use, closest first
    local function findBloom(pos)
        local plants = workspace:FindFirstChild("Happenings") and workspace.Happenings:FindFirstChild("PoppablePlants")
        if not plants then return nil end
        local tasks = {}
        for _, pt in ipairs(state.assessment.petalTargets or {}) do
            if (pt.current or 0) < (pt.amount or 0) and not isQuestSkipped(pt) then
                table.insert(tasks, pt)
            end
        end
        if #tasks == 0 then return nil end
        local best, bestD, bestTask = nil, math.huge, nil
        for _, b in ipairs(instanceChildren(plants)) do
            if b:IsA("Model") and not badBloom[b] then
                local counts = bloomPetals(b)
                local p = b:GetPivot().Position
                local field = next(counts) and bloomField(p)
                if field and isFieldUnlocked(field, state.assessment.beeCount) then
                    for _, pt in ipairs(tasks) do
                        local n = counts[pt.color] or 0
                        if n > 0 and (not pt.field or pt.field == field) then
                            local d = (p - pos).Magnitude - n * 150
                            -- Field-specific tasks first: their blooms are the rare ones
                            if pt.field then d = d - 10000 end
                            if d < bestD then best, bestD, bestTask = b, d, pt end
                        end
                    end
                end
            end
        end
        return best, bestTask
    end

    huntBlooms = function()
        if os.clock() - lastHunt < 8 then return false end
        lastHunt = os.clock()
        local char, r = getCharacter()
        if not r then return false end
        local bloom, petalTask = findBloom(r.Position)
        if not bloom then return false end
        local core = bloom:FindFirstChild("CorePart") or bloom:FindFirstChildWhichIsA("BasePart")
        if not core then return false end
        state.status = "Цветок: " .. tostring(petalTask.field or petalTask.color)
        state.reason = string.format("Квест %s: лепестки %s %d/%d", petalTask.npc, petalTask.color, petalTask.current or 0, petalTask.amount or 0)

        local _, petalNames = bloomPetals(bloom)
        local before = petalTask.current or 0
        local petals = {}
        local particles = workspace:FindFirstChild("Particles")
        local conn = particles and particles.ChildAdded:Connect(function(c)
            if typeof(c) == "Instance" and c.Name == "PetalPart" then table.insert(petals, c) end
        end)
        teleportTo(CFrame.new(core.Position + Vector3.new(2, 2, 0)))
        task.wait(0.25)
        local tool = char and char:FindFirstChildOfClass("Tool")
        local t0 = os.clock()
        while bloom.Parent and os.clock() - t0 < 5 and state.running do
            if tool then pcall(function() tool:Activate() end) end
            fireEvent("ToolCollect")
            task.wait(0.12)
        end
        if bloom.Parent then badBloom[bloom] = true end
        -- Catch the petals by touching each one
        local t1 = os.clock()
        while os.clock() - t1 < 6 and state.running do
            local any = false
            for _, pp in ipairs(petals) do
                if pp.Parent and pp:IsA("BasePart") then
                    any = true
                    teleportTo(CFrame.new(pp.Position + Vector3.new(0, 1, 0)))
                    task.wait(0.15)
                end
            end
            if not any then break end
            task.wait(0.1)
        end
        if conn then conn:Disconnect() end
        -- Journal for checking which blooms actually count: State.bloomLog
        state.bloomLog = state.bloomLog or {}
        local logEntry = { t = os.date("%H:%M:%S"), field = bloomField(core.Position), petals = petalNames,
            want = petalTask.color, task = petalTask.field or "total", before = before,
            broken = bloom.Parent == nil, flew = #petals }
        table.insert(state.bloomLog, logEntry)
        if #state.bloomLog > 30 then table.remove(state.bloomLog, 1) end
        task.delay(3, function()
            local st = getQuestStats(0)
            local qmod = getQuestsModule()
            local ok, pr = pcall(function() return qmod and qmod:Progress(petalTask.questName, st) end)
            if ok and type(pr) == "table" then
                local parts = {}
                for _, v in ipairs(pr) do table.insert(parts, tostring(v[2])) end
                logEntry.after = table.concat(parts, "/")
            end
        end)
        task.delay(0.6, refreshStatsNow)
        return true
    end
end

-- Precise Bee "sniper" crosshairs: workspace.Particles.Crosshair, a flat 5x5 MeshPart that lives
-- about 2.7 s and comes in threes, 0.2 s apart (seen live on a 48-bee red hive; Red flip/flop
-- for the normal bee, Alder for the gifted one). Each of the three has to be walked through in
-- the order they appeared, and the player then stays on the last one until it fires.
local crossSeenAt = setmetatable({}, { __mode = "k" })
local crossVisited = setmetatable({}, { __mode = "k" })

local function liveCrosshairs(fieldPart, threats)
    local particles = workspace:FindFirstChild("Particles")
    local list = {}
    if not particles then return list end
    local now = os.clock()
    for _, c in ipairs(instanceChildren(particles)) do
        if c.Name == "Crosshair" and c:IsA("BasePart") and isPointInField(c.Position + Vector3.new(0, 3, 0), fieldPart)
            and not isNearThreat(c.Position, threats, 16)
        then
            crossSeenAt[c] = crossSeenAt[c] or now
            table.insert(list, c)
        end
    end
    table.sort(list, function(x, y) return crossSeenAt[x] < crossSeenAt[y] end)
    return list
end

-- Next crosshair to walk into, and whether it is the last of the group (stand on it)
local function pickCrosshair(fieldPart, pos, threats)
    local list = liveCrosshairs(fieldPart, threats)
    local lastVisited = nil
    for _, c in ipairs(list) do
        if not crossVisited[c] then
            return c, false
        end
        lastVisited = c
    end
    return lastVisited, true
end

local lastReadyHandIn, readyHandInTried = 0, {}
local function farmFieldStep()
    -- Bosses and the Ant Challenge come before mob hunting: they were only checked inside the
    -- field loop, which a steady round of berry and quest mobs kept the bot out of, so an ant
    -- quest (Riley's Fire Ants) waited with passes in hand. Both rate-limit themselves.
    -- The blender too (rate-limited to one server check per 20 s): it was only checked in the
    -- field loop and at the hive, so a finished Glitter order sat uncollected during hunting.
    manageBlender()
    -- A finished quest is handed in right away: it used to wait for the hive trip, which with a
    -- big hive and mob hunting could be a long time (a Riley quest sat ready while the bot left
    -- for ants). Each quest is tried once per 10 min, so one the NPC will not take (Bee Bear's
    -- BeeBear21_9 stays "ready") does not pull the bot to the hive every minute.
    if os.clock() - lastReadyHandIn > 20 then
        for _, qt in ipairs(state.assessment.questTargets or {}) do
            local k = tostring(qt.npc) .. "/" .. tostring(qt.questName)
            if qt.canComplete and not isIgnoredQuestNpc(qt.npc)
                and os.clock() - (readyHandInTried[k] or -math.huge) > 600 then
                readyHandInTried[k] = os.clock()
                lastReadyHandIn = os.clock()
                interactWithQuestNPCs()
                assessAccount()
                return
            end
        end
    end
    if runBosses() or runAntChallenge() then
        assessAccount()
        return
    end
    -- Прерываемся на квестовых мобов, если их спавнеры не на кд
    local mobTarget = findReadyMobQuestTarget()
    if mobTarget then
        local huntStart = os.clock()
        huntMobQuestStep(mobTarget)
        -- Time spent hunting is not time spent on the pollen quest: do not let it count as a stall
        pauseQuestStallClock(os.clock() - huntStart)
        assessAccount()
        return
    end
    local fieldName, fieldReason = chooseBestField()
    state.targetField = fieldName
    local fieldPart = getFieldPart(fieldName)
    if not fieldPart then
        state.status = "Поле не найдено: " .. tostring(fieldName)
        state.reason = "Ожидание загрузки FlowerZones"
        task.wait(1)
        return
    end

    local fieldCF = fieldPart.CFrame
    updateFieldOutline(fieldPart)
    local _, root, hum = getCharacter()
    if not root or not hum then
        state.status = "Ожидание персонажа..."
        state.reason = "Персонаж еще не заспавнился"
        task.wait(0.5)
        return
    end

    -- Телепорт на поле, если мы далеко от него
    if (root.Position - fieldCF.Position).Magnitude > 65 then
        state.status = "Телепорт на поле: " .. fieldName
        state.reason = fieldReason
        teleportTo(fieldCF)
        task.wait(0.15)
    end
    placeSprinklers(fieldName, fieldCF)

    local patrolAngle = 0
    local lastQuestCheck = os.clock()
    local lastToolAt = 0
    local currentToken = nil
    local tokenPickedAt = 0
    -- Weak keys and pruning: with instant conversion the bag never fills, so this loop can run
    -- for hours on one field, and every token picked up used to stay in ignoredTokens for good,
    -- holding thousands of destroyed token instances alive over a long session.
    local ignoredTokens = setmetatable({}, { __mode = "k" })
    local lastTokenPrune = os.clock()
    local lastProgressPos = root.Position
    local lastProgressAt = os.clock()
    local prevMobPositions = setmetatable({}, { __mode = "k" })
    local crossTarget, crossHold = nil, false
    local lastDt = 0.016
    local readyMobs, _, readyMobNames = getFieldMonsterTimers(fieldPart)
    local arrivedAt = os.clock()
    for name in string.gmatch(readyMobNames or "", "[^,]+") do
        if isDeadlyMob(name) then
            -- Deadly mob is about to spawn here: do not even start farming this field
            fieldAvoidUntil[fieldName] = os.clock() + CONFIG.FieldAvoidSeconds
            state.status = "Пропуск поля: " .. fieldName
            state.reason = string.format("Готов спавн %s — выбираем другое поле", name)
            return
        end
    end

    while state.alive and state.running do
        local honey, pollen, capacity = readStats()
        state.assessment.honey = honey
        state.assessment.pollen = pollen
        state.assessment.capacity = capacity

        if (capacity > 0 and pollen >= capacity * CONFIG.BackpackFillThreshold) or balloonTripDue() then
            local convertStart = os.clock()
            convertPollenAtHive()
            autoBuyEquipment()
            autoBuyHiveSlot()
            autoBuyAndHatchBees()
            claimDispensersAndClock()
            feedBeesForQuests()
            claimReadyBadges()
            manageBlender()
            assessAccount()
            -- Если какой-то квест уже готов к сдаче или прошло 90 с — идем к NPC
            local hasReadyQuest = false
            for _, qt in ipairs(state.assessment.questTargets or {}) do
                if qt.canComplete and not isIgnoredQuestNpc(qt.npc) then
                    hasReadyQuest = true
                    break
                end
            end
            if hasReadyQuest or (os.clock() - lastQuestCheck > 90) then
                lastQuestCheck = os.clock()
                interactWithQuestNPCs()
                assessAccount()
            end
            pauseQuestStallClock(os.clock() - convertStart)
            break
        end

        local _, r, h = getCharacter()
        if not r or not h then break end

        -- Увеличенный мувспид принудительно каждый кадр, чтобы игра не сбрасывала
        if h.WalkSpeed ~= CONFIG.FieldWalkSpeed then
            h.WalkSpeed = CONFIG.FieldWalkSpeed
        end

        local now = os.clock()
        if now - lastTokenPrune >= 30 then
            lastTokenPrune = now
            for tok, untilTime in pairs(ignoredTokens) do
                if untilTime < now or not tok.Parent then ignoredTokens[tok] = nil end
            end
        end
        if now - lastQuestCheck >= 5 then
            lastQuestCheck = now
            manageBlender() -- rate-limited to one server check per 20 s
            -- Dispensers and boosters on their cooldowns while farming, not only after a full
            -- bag: with instant conversion the bag of a big hive almost never fills
            if os.clock() - lastToyCheck >= 30 then
                claimDispensersAndClock()
            end
            if runBosses() then
                assessAccount()
                break
            end
            if runAntChallenge() then
                assessAccount()
                break
            end
            if managePlanters() then
                assessAccount()
                break -- back to the field from the top after flying to planters
            end
            if huntBlooms() then
                assessAccount()
                break -- re-enter the field from the top after flying to a bloom
            end
            local stats = getQuestStats()
            local qmod = getQuestsModule()
            if stats and qmod then
                local readyToTurnIn = false
                for _, aq in ipairs((stats.Quests and stats.Quests.Active) or {}) do
                    -- Not for ignored NPCs: Bee Bear is not in the game, and its "ready"
                    -- BeeBear21_9 made this hand in every 5 s
                    local okDef, qdef = pcall(function() return qmod:Get(aq.Name) end)
                    local npc = okDef and qdef and qdef.NPC or nil
                    if not isIgnoredQuestNpc(npc) and isQuestReady(qmod, aq.Name, stats) then
                        readyToTurnIn = true
                        break
                    end
                end
                if readyToTurnIn then
                    interactWithQuestNPCs()
                    claimReadyBadges()
                    assessAccount()
                    break
                end
            end
            assessAccount()
            -- Feed quests do not need the hive: handle them right away (throttled)
            if #(state.assessment.feedTargets or {}) > 0 and now - lastFeedAt >= 20 then
                feedBeesForQuests()
            end
            local nextBestField = chooseBestField()
            if nextBestField and nextBestField ~= fieldName then
                break
            end
            if findReadyMobQuestTarget() then
                break
            end
        end

        tryTeleportRareTokens(fieldPart, ignoredTokens, now)

        if now - lastToolAt >= 0.12 then
            lastToolAt = now
            activateTool()
        end

        if (r.Position - lastProgressPos).Magnitude >= 1.2 then
            lastProgressPos = r.Position
            lastProgressAt = now
        elseif now - lastProgressAt >= 0.65 then
            -- Застряли (бамбук/стенка/недостижимый токен): пропускаем текущий токен и пробуем перепрыгнуть
            if currentToken then
                ignoredTokens[currentToken] = now + 8
                currentToken = nil
            end
            h.Jump = true
            lastProgressPos = r.Position
            lastProgressAt = now
        end

        local threats = getFieldThreats(fieldPart, r.Position, prevMobPositions, lastDt)
        local leaveReason = checkMustLeaveField(fieldName, threats, h)
        if leaveReason then
            retreatToHive(leaveReason)
            break
        end
        local dangerous = hasDangerousThreat(threats, state.assessment.beeCount)
        local nearestThreat = threats[1]
        local inDanger = nearestThreat and (nearestThreat.dist < 26
            or nearestThreat.predDist < 24
            or ((nearestThreat.closing or 0) > 10 and nearestThreat.dist < 40))

        -- Если на поле по таймеру готовы мобы и мы только что телепортировались, двигаемся по кругу пока пчёлы долетят
        local waitingForBees = (readyMobs > 0) and (#threats == 0) and ((now - arrivedAt) < 3.5)

        if currentToken then
            local flatDist = (Vector3.new(currentToken.Position.X, 0, currentToken.Position.Z)
                - Vector3.new(r.Position.X, 0, r.Position.Z)).Magnitude
            if flatDist <= 5.5 then
                -- Пробежали через токен один раз — помечаем собранным, чтобы не тыкаться повторно
                ignoredTokens[currentToken] = now + 12
                currentToken = nil
            end
        end

        if currentToken and (now - tokenPickedAt) > 2.5 then
            ignoredTokens[currentToken] = now + 6
            currentToken = nil
        end

        -- Быстрая проверка текущего токена: если собран/исчез или рядом моб — ищем безопасный следующий
        if not isTokenValid(currentToken, fieldPart, ignoredTokens, now)
            or isNearThreat(currentToken.Position, threats, 16)
            or not isPathSafe(r.Position, currentToken.Position, threats, 9)
        then
            currentToken = findNearestToken(fieldPart, ignoredTokens, threats)
            tokenPickedAt = now
        end

        local tpFrom = nil
        local hopping, hopFrom = hopDodgeStep(r, fieldPart, threats)
        if hopping then
            tpFrom = nil
        elseif dangerous and tryDodgeDangerousMobByTp(r, fieldPart, threats, dangerous, true) then
            tpFrom = dangerous
        elseif nearestThreat and tryDodgeDangerousMobByTp(r, fieldPart, threats, nearestThreat, false) then
            tpFrom = nearestThreat
        end
        if hopping then
            currentToken = nil
            state.status = "Прыжок над атакой: " .. fieldName
            state.reason = string.format("Атака %s — подскок вверх", (hopFrom or nearestThreat or { name = "моба" }).name)
        elseif tpFrom then
            currentToken = nil
            state.status = "ТП за спину: " .. fieldName
            state.reason = string.format("Атака %s — телепорт в безопасную точку за спину", tpFrom.name)
        elseif (function()
            crossTarget, crossHold = pickCrosshair(fieldPart, r.Position, threats)
            return crossTarget ~= nil and not inDanger
        end)() then
            currentToken = nil
            local cp = crossTarget.Position
            local cd = (Vector3.new(cp.X, 0, cp.Z) - Vector3.new(r.Position.X, 0, r.Position.Z)).Magnitude
            if cd <= 3 then
                crossVisited[crossTarget] = true
            end
            state.status = "Прицел Precise Bee: " .. fieldName
            state.reason = crossHold and "Стоим на последнем прицеле до выстрела"
                or string.format("Проходим через прицел (%.0f st)", cd)
            if cd > 6 then
                teleportTo(CFrame.new(cp + Vector3.new(0, 3, 0)))
            else
                h:MoveTo(cp)
            end
        elseif inDanger then
            state.status = "Додж мобов: " .. fieldName
            state.reason = string.format("Моб %s (%.0f st) — уклонение, пока пчёлы бьют",
                nearestThreat.name, nearestThreat.dist)
            local dodgePt = computeDodgePoint(fieldPart, r.Position, threats)
            h:MoveTo(dodgePt)
            if nearestThreat.dist < 14 then
                h.Jump = true
            end
        elseif currentToken then
            state.status = (#threats > 0) and ("Кайт + токены: " .. fieldName) or ("Сбор токенов: " .. fieldName)
            state.reason = (#threats > 0)
                and string.format("На поле моб %s (%.0f st) | %s", nearestThreat.name, nearestThreat.dist, fieldReason)
                or fieldReason
            local tp = currentToken.Position
            h:MoveTo(Vector3.new(tp.X, math.min(tp.Y, fieldCF.Position.Y + 4), tp.Z))
        else
            if waitingForBees then
                state.status = "Ждём пчёл (мобы): " .. fieldName
                state.reason = string.format("Таймер мобов готов (%s) — кайтим до прилёта пчёл", readyMobNames)
            else
                state.status = "Фарм пыльцы: " .. fieldName
                state.reason = fieldReason
            end
            local radius = math.min(fieldPart.Size.X, fieldPart.Size.Z) * 0.3
            local offset = Vector3.new(math.cos(patrolAngle) * radius, 0, math.sin(patrolAngle) * radius)
            h:MoveTo(fieldCF.Position + offset)
        end

        -- Если улетели за пределы поля — телепорт обратно в центр поля
        if (r.Position - fieldCF.Position).Magnitude > CONFIG.TokenSearchRadius + 15 then
            teleportTo(fieldCF)
        end

        lastDt = RunService.Heartbeat:Wait()
        patrolAngle += lastDt * 1.4
    end

    -- Возвращаем нормальную скорость при остановке
    local _, _, h2 = getCharacter()
    if h2 then h2.WalkSpeed = CONFIG.NormalWalkSpeed end
end

--------------------------------------------------------------------------------
-- ПРОСТОЙ GUI (СТАТУС ОЦЕНКИ + ПЕРЕКЛЮЧАТЕЛЬ РАЗВИТИЯ)
--------------------------------------------------------------------------------
local pgui = player:WaitForChild("PlayerGui")
local oldGui = pgui:FindFirstChild("BSS_FuzzyAlt_Gui")
if oldGui then oldGui:Destroy() end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "BSS_FuzzyAlt_Gui"
screenGui.ResetOnSpawn = false
screenGui.Parent = pgui

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(360, 410)
frame.Position = UDim2.new(0, 20, 0.5, -205)
frame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
frame.BorderSizePixel = 0
frame.Active = true
frame.Draggable = true
frame.Parent = screenGui

local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 10)
corner.Parent = frame

local stroke = Instance.new("UIStroke")
stroke.Color = Color3.fromRGB(70, 130, 220)
stroke.Thickness = 1.5
stroke.Parent = frame

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -40, 0, 32)
title.Position = UDim2.fromOffset(12, 6)
title.BackgroundTransparency = 1
title.Text = "BSS Fuzzy Alt — Автопрокачка"
title.TextColor3 = Color3.fromRGB(235, 240, 255)
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = frame

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.fromOffset(26, 26)
closeBtn.Position = UDim2.new(1, -32, 0, 8)
closeBtn.BackgroundColor3 = Color3.fromRGB(45, 48, 58)
closeBtn.Text = "X"
closeBtn.TextColor3 = Color3.fromRGB(220, 220, 230)
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 13
closeBtn.Parent = frame
Instance.new("UICorner", closeBtn).CornerRadius = UDim.new(0, 6)

local infoLabel = Instance.new("TextLabel")
infoLabel.Size = UDim2.new(1, -24, 0, 198)
infoLabel.Position = UDim2.fromOffset(12, 42)
infoLabel.BackgroundColor3 = Color3.fromRGB(30, 33, 42)
infoLabel.TextColor3 = Color3.fromRGB(215, 222, 240)
infoLabel.Font = Enum.Font.Code
infoLabel.TextSize = 12
infoLabel.TextWrapped = true
infoLabel.TextYAlignment = Enum.TextYAlignment.Top
infoLabel.TextXAlignment = Enum.TextXAlignment.Left
infoLabel.Text = "Сканирование..."
infoLabel.Parent = frame
Instance.new("UICorner", infoLabel).CornerRadius = UDim.new(0, 8)

local pad = Instance.new("UIPadding")
pad.PaddingLeft = UDim.new(0, 8)
pad.PaddingRight = UDim.new(0, 8)
pad.PaddingTop = UDim.new(0, 6)
pad.Parent = infoLabel

local toggleBtn = Instance.new("TextButton")
toggleBtn.Size = UDim2.new(1, -24, 0, 38)
toggleBtn.Position = UDim2.fromOffset(12, 250)
toggleBtn.BackgroundColor3 = Color3.fromRGB(46, 160, 82)
toggleBtn.Text = "Развитие: ВЫКЛ (Нажми для старта)"
toggleBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
toggleBtn.Font = Enum.Font.GothamBold
toggleBtn.TextSize = 14
toggleBtn.Parent = frame
Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 8)

local rescanBtn = Instance.new("TextButton")
rescanBtn.Size = UDim2.new(0.5, -16, 0, 32)
rescanBtn.Position = UDim2.fromOffset(12, 298)
rescanBtn.BackgroundColor3 = Color3.fromRGB(52, 58, 74)
rescanBtn.Text = "Пересканировать"
rescanBtn.TextColor3 = Color3.fromRGB(230, 235, 250)
rescanBtn.Font = Enum.Font.GothamSemibold
rescanBtn.TextSize = 12
rescanBtn.Parent = frame
Instance.new("UICorner", rescanBtn).CornerRadius = UDim.new(0, 6)

local speedBtn = Instance.new("TextButton")
speedBtn.Size = UDim2.new(0.5, -16, 0, 32)
speedBtn.Position = UDim2.new(0.5, 4, 0, 298)
speedBtn.BackgroundColor3 = Color3.fromRGB(52, 58, 74)
speedBtn.Text = "Скорость: " .. CONFIG.FieldWalkSpeed
speedBtn.TextColor3 = Color3.fromRGB(230, 235, 250)
speedBtn.Font = Enum.Font.GothamSemibold
speedBtn.TextSize = 12
speedBtn.Parent = frame
Instance.new("UICorner", speedBtn).CornerRadius = UDim.new(0, 6)

local colorLabel = Instance.new("TextLabel")
colorLabel.Size = UDim2.new(1, -24, 0, 18)
colorLabel.Position = UDim2.fromOffset(12, 338)
colorLabel.BackgroundTransparency = 1
colorLabel.Text = "Качать аккаунт в пыльцу:"
colorLabel.TextColor3 = Color3.fromRGB(170, 180, 200)
colorLabel.Font = Enum.Font.GothamSemibold
colorLabel.TextSize = 12
colorLabel.TextXAlignment = Enum.TextXAlignment.Left
colorLabel.Parent = frame

local COLOR_BUTTONS = {
    { key = "Red",   text = "Красная", on = Color3.fromRGB(200, 60, 60) },
    { key = "Blue",  text = "Синяя",   on = Color3.fromRGB(60, 110, 210) },
    { key = "White", text = "Белая",   on = Color3.fromRGB(200, 200, 210) },
}
local colorBtns = {}
for i, cb in ipairs(COLOR_BUTTONS) do
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1 / 3, -12, 0, 32)
    b.Position = UDim2.new((i - 1) / 3, (i == 1) and 12 or 4, 0, 360)
    b.Text = cb.text
    b.Font = Enum.Font.GothamBold
    b.TextSize = 13
    b.Parent = frame
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
    colorBtns[cb.key] = { btn = b, def = cb }
end

local function refreshGui()
    local a = state.assessment
    infoLabel.Text = string.format(
        "Статус: %s\nПричина: %s\nФаза: %s\nПчелы: %d/%d (Gifted:%d Fuzzy:%d)\nМед: %s | Пыльца: %s/%s\nЭкип: %s | %s | %s\nКвесты: %s\nЦель: %s",
        state.status,
        state.reason,
        state.phase,
        a.beeCount, a.maxSlots, a.giftedCount, a.fuzzyCount,
        formatNumber(a.honey), formatNumber(a.pollen), formatNumber(a.capacity),
        a.tool, a.bag, a.mask,
        a.questSummary,
        a.nextGoal
    )

    if state.running then
        toggleBtn.BackgroundColor3 = Color3.fromRGB(205, 65, 65)
        toggleBtn.Text = "Развитие: ВКЛ (Нажми для паузы)"
    else
        toggleBtn.BackgroundColor3 = Color3.fromRGB(46, 160, 82)
        toggleBtn.Text = "Развитие: ВЫКЛ (Нажми для старта)"
    end
    speedBtn.Text = "Скорость: " .. CONFIG.FieldWalkSpeed
    for key, cb in pairs(colorBtns) do
        local selected = CONFIG.HiveColor == key
        cb.btn.BackgroundColor3 = selected and cb.def.on or Color3.fromRGB(52, 58, 74)
        cb.btn.TextColor3 = (selected and key == "White") and Color3.fromRGB(20, 22, 28)
            or Color3.fromRGB(235, 240, 255)
        cb.btn.Text = selected and ("✓ " .. cb.def.text) or cb.def.text
    end
end

toggleBtn.MouseButton1Click:Connect(function()
    state.running = not state.running
    if not state.running then
        state.status = "На паузе"
        local _, _, h = getCharacter()
        if h then h.WalkSpeed = CONFIG.NormalWalkSpeed end
    else
        state.status = "Запуск развития..."
    end
    refreshGui()
end)

rescanBtn.MouseButton1Click:Connect(function()
    task.spawn(function()
        assessAccount()
        refreshGui()
    end)
end)

speedBtn.MouseButton1Click:Connect(function()
    local speeds = { 55, 70, 85, 100 }
    local idx = 1
    for i, s in ipairs(speeds) do
        if s == CONFIG.FieldWalkSpeed then
            idx = (i % #speeds) + 1
            break
        end
    end
    CONFIG.FieldWalkSpeed = speeds[idx]
    refreshGui()
end)

for key, cb in pairs(colorBtns) do
    cb.btn.MouseButton1Click:Connect(function()
        CONFIG.HiveColor = key
        saveSettings()
        lockedQuestKey = nil
        task.spawn(function()
            assessAccount()
            refreshGui()
        end)
        refreshGui()
    end)
end

closeBtn.MouseButton1Click:Connect(function()
    if _G.BSS_FuzzyAlt and _G.BSS_FuzzyAlt.Destroy then
        _G.BSS_FuzzyAlt.Destroy()
    end
end)

--------------------------------------------------------------------------------
-- ANTI-AFK (left mouse click via VirtualUser on Idled + every 15 minutes)
--------------------------------------------------------------------------------
local VirtualUser = game:GetService("VirtualUser")

-- Click point: screen center, away from the script GUI on the left
local function getScreenCenter()
    local cam = workspace.CurrentCamera
    if cam then
        local vp = cam.ViewportSize
        return vp.X * 0.5, vp.Y * 0.5
    end
    return 500, 400
end

local function antiAfkPing()
    local x, y = getScreenCenter()
    -- Left click via VirtualUser (works even without VirtualInputManager)
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton1(Vector2.new(x, y))
    end)
    -- Left click via VirtualInputManager
    clickAt(x, y)
end

-- 1) React to Roblox's own idle detection
local antiAfkConn = player.Idled:Connect(function()
    if state.alive then
        antiAfkPing()
    end
end)

-- 2) Periodic click every CONFIG.AntiAfkInterval seconds
task.spawn(function()
    local nextClick = os.clock() + CONFIG.AntiAfkInterval
    while state.alive do
        if os.clock() >= nextClick then
            antiAfkPing()
            nextClick = os.clock() + CONFIG.AntiAfkInterval
        end
        task.wait(5)
    end
end)

--------------------------------------------------------------------------------
-- ЗАПУСК: ОЦЕНКА + ОСНОВНОЙ ЦИКЛ
--------------------------------------------------------------------------------
-- Web panel (panel/ in the repo): the bot's state in bss_panel_<UserId>.json every 3 s, read by
-- bss-panel. Status changes are kept as an action log; item icons come from EggTypes (asset ids,
-- the panel server fetches the images). Inside a function: the main chunk is at its 200 locals.
if writefile then (function()
    _G.BSS_PanelGen = (_G.BSS_PanelGen or 0) + 1
    local gen = _G.BSS_PanelGen
    local http = game:GetService("HttpService")
    local file = "bss_panel_" .. tostring(player.UserId) .. ".json"
    local actions, lastStatus = {}, nil
    local iconCache = {}
    local function icons(keys)
        local missing = {}
        for k in pairs(keys) do if iconCache[k] == nil then table.insert(missing, k) end end
        if #missing > 0 then
            runAsLocalScript(function()
                local et = require(ReplicatedStorage:WaitForChild("EggTypes"))
                for _, k in ipairs(missing) do
                    local ok, d = pcall(et.Get, k)
                    local id = ok and type(d) == "table" and tostring(d.Icon or "") or ""
                    iconCache[k] = string.match(id, "%d+") or false
                end
            end)
            for _, k in ipairs(missing) do if iconCache[k] == nil then iconCache[k] = false end end
        end
        local out = {}
        for k in pairs(keys) do if iconCache[k] then out[k] = iconCache[k] end end
        return out
    end
    local function snapshot()
        local stats = getClientStats() or {}
        local a = state.assessment or {}
        local honey, pollen, capacity = readStats()
        local eq = type(stats.EquippedAccessories) == "table" and stats.EquippedAccessories or {}
        local equipment = { Tool = tostring(stats.EquippedCollector or "") }
        for slot, name in pairs(eq) do equipment[tostring(slot)] = tostring(name) end
        if stats.EquippedSprinkler then equipment.Sprinkler = tostring(stats.EquippedSprinkler) end
        local lvlSum, lvlN = 0, 0
        if type(stats.Honeycomb) == "table" then
            for _, col in pairs(stats.Honeycomb) do
                if type(col) == "table" then
                    for _, cell in pairs(col) do
                        local l = type(cell) == "table" and tonumber(cell.Lvl)
                        if l then lvlSum += l lvlN += 1 end
                    end
                end
            end
        end
        local iconKeys, inventory = {}, {}
        for k, v in pairs(type(stats.Eggs) == "table" and stats.Eggs or {}) do
            local n = tonumber(v)
            if n and n > 0 then
                table.insert(inventory, { key = tostring(k), count = n })
                iconKeys[tostring(k)] = true
            end
        end
        table.sort(inventory, function(x, y) return x.key < y.key end)
        -- Bought gear (no icons in the game's modules, names only)
        local gear = {}
        for _, kind in ipairs({ "Collectors", "Accessories", "Sprinklers" }) do
            local list, seen = {}, {}
            for k, v in pairs(type(stats[kind]) == "table" and stats[kind] or {}) do
                local nm = type(v) == "string" and v or (v and tostring(k)) or nil
                if nm and not seen[nm] then seen[nm] = true table.insert(list, nm) end
            end
            table.sort(list)
            gear[kind] = list
        end
        local blender = blenderPanelInfo and blenderPanelInfo(stats) or {}
        if blender.order then iconKeys[blender.order.recipe] = true end
        if blender.goal then for _, it in ipairs(blender.goal.items) do iconKeys[it.key] = true end end
        local saving = {}
        if blender.goal then
            table.insert(saving, { label = blender.goal.name, have = honey, need = blender.goal.honeyNeed })
        end
        for _, gp in ipairs(state.gearPlan or {}) do
            for _, ing in ipairs(gp.ingredients) do
                iconKeys[ing.key] = true
                ing.have = tonumber(type(stats.Eggs) == "table" and stats.Eggs[ing.key]) or ing.have
            end
        end
        local slotCost, cells = getHiveSlotNeed(stats)
        if gearWantCost then
            table.insert(saving, { label = "Gear: " .. tostring(gearWantName), have = honey, need = gearWantCost })
        end
        if slotCost then
            table.insert(saving, { label = string.format("Hive slot %d", (cells or 0) + 1), have = honey,
                need = slotCost + (gearWantCost or 0) })
        end
        local quests = {}
        for _, q in ipairs(a.questTargets or {}) do
            table.insert(quests, { npc = q.npc, name = q.questName, what = q.zone or q.color or "Pollen",
                have = q.current, need = q.amount, ready = q.canComplete == true, skipped = isQuestSkipped(q) })
        end
        for _, m in ipairs(a.mobQuestTargets or {}) do
            table.insert(quests, { npc = m.npc, name = m.questName, what = m.monsterType,
                have = m.current, need = m.amount, mob = true, skipped = isQuestSkipped(m) })
        end
        for _, t in ipairs(a.tokenTargets or {}) do
            table.insert(quests, { npc = t.npc, name = t.questName, what = t.tag .. " tokens",
                have = t.current, need = t.amount, skipped = isQuestSkipped(t) })
        end
        return {
            time = os.time(), name = player.Name, userId = player.UserId,
            running = state.running == true, status = state.status, reason = state.reason,
            nextGoal = a.nextGoal, phase = a.phase, color = a.hiveColor, endgame = a.endgame == true,
            bees = a.beeCount, cells = tonumber(stats.UnlockedCells), avgLevel = lvlN > 0 and lvlSum / lvlN or nil,
            honey = honey, pollen = pollen, capacity = capacity,
            equipment = equipment, saving = saving, blender = blender, quests = quests,
            inventory = inventory, gear = gear, gearPlan = state.gearPlan, icons = icons(iconKeys), actions = actions,
        }
    end
    task.spawn(function()
        local tick = 0
        while _G.BSS_PanelGen == gen and player.Parent and game.PlaceId == BSS_PLACE_ID do
            local st = tostring(state.status or "")
            if st ~= lastStatus then
                lastStatus = st
                table.insert(actions, 1, { t = os.time(), status = st, reason = tostring(state.reason or "") })
                if #actions > 60 then table.remove(actions) end
            end
            tick += 1
            if tick % 3 == 0 then
                local ok, data = pcall(snapshot)
                if ok then
                    local ok2, json = pcall(http.JSONEncode, http, data)
                    if ok2 then pcall(writefile, file, json) end
                end
            end
            task.wait(1)
        end
    end)
end)() end

_G.BSS_FuzzyAlt = {
    -- Why a field is or is not available, for debugging from the console
    AvoidLog = function() return table.concat(avoidLog, "\n") end,
    QuestDebug = function()
        local out = { "locked=" .. tostring(lockedQuestKey) }
        for k, v in pairs(questStallUntil) do
            table.insert(out, string.format("stall %s %.0fs", k, v - os.clock()))
        end
        for k, v in pairs(questProgressSeen) do
            table.insert(out, string.format("seen %s value=%s age=%.0fs", k, tostring(v.value), os.clock() - v.since))
        end
        return table.concat(out, "\n")
    end,
    FieldInfo = function(fieldName)
        local f = FIELD_BY_BEES[fieldName]
        return string.format("known=%s needBees=%s bees=%s part=%s avoided=%s threatened=%s",
            tostring(f ~= nil), tostring(f and f.bees), tostring(state.assessment.beeCount),
            tostring(getFieldPart(fieldName) ~= nil), tostring(isFieldAvoided(fieldName)),
            tostring(isFieldThreatened(fieldName)))
    end,
    State = state,
    Config = CONFIG,
    Assess = assessAccount,
    DumpPrices = dumpGearPrices,
    Destroy = function()
        state.alive = false
        state.running = false
        if antiAfkConn then
            antiAfkConn:Disconnect()
            antiAfkConn = nil
        end
        clearFieldOutline()
        local _, _, h = getCharacter()
        if h then h.WalkSpeed = CONFIG.NormalWalkSpeed end
        if screenGui and screenGui.Parent then
            screenGui:Destroy()
        end
    end,
}

-- 1. При заходе оцениваем аккаунт
task.spawn(function()
    -- Claim a hive even while paused: right after joining the Honeycombs and their Owner values
    -- may not have replicated yet, so one attempt at load can miss, and a paused bot never retried.
    for _ = 1, 40 do
        if findPlayerHive() or not state.alive then break end
        state.status = "Поиск свободного улья..."
        refreshGui()
        if claimFreeHiveIfNeeded() then break end
        task.wait(3)
    end
    claimReadyBadges()
    assessAccount()
    refreshGui()
end)

-- 2. Фоновое обновление GUI
task.spawn(function()
    while state.alive do
        local honey, pollen, capacity = readStats()
        state.assessment.honey = honey
        state.assessment.pollen = pollen
        state.assessment.capacity = capacity
        refreshGui()
        task.wait(0.4)
    end
end)

-- 3. Основной цикл развития (активен, когда переключатель ВКЛ)
local beesCheckedAtStart = false
task.spawn(function()
    while state.alive do
        if state.running then
            local okLoop, errLoop = xpcall(function()
                if not findPlayerHive() then
                    claimFreeHiveIfNeeded()
                    assessAccount()
                end
                redeemSafeStarterCodes()
                if #(state.assessment.feedTargets or {}) > 0 and os.clock() - lastFeedAt >= 20 then
                    feedBeesForQuests()
                end
                if not beesCheckedAtStart then
                    beesCheckedAtStart = true
                    autoBuyEquipment()
                    autoBuyHiveSlot()
                    autoBuyAndHatchBees()
                    claimDispensersAndClock()
                end
                farmFieldStep()
            end, debug.traceback)
            if not okLoop then
                state.status = "Ошибка цикла (повтор через 1с)"
                state.reason = tostring(errLoop)
                task.wait(1)
            end
        else
            task.wait(0.25)
        end
    end
end)

return "BSS Fuzzy Alt GUI loaded"
