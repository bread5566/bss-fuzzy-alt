-- Diagnostic v4: short price table for the gear the bot buys + hive cell layout.
-- Works without the bot. Prints to the console (F9), copies to the clipboard
-- and saves to bss_prices_dump.txt when the executor supports it.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local player = Players.LocalPlayer

local ITEMS = {
    "Rake", "Clippers", "Magnet", "Vacuum", "Super-Scooper", "Pulsar", "Electro-Magnet", "Scissors",
    "Honey Dipper", "Golden Rake", "Spark Staff", "Porcelain Dipper",
    "Jar", "Backpack", "Canister", "Mega-Jug", "Compressor", "Elite Barrel", "Port-O-Hive",
    "Porcelain Port-O-Hive", "Belt Bag", "Mondo Belt Bag", "Hiking Boots", "Beekeeper's Boots",
    "Helmet", "Propeller Hat", "Beekeeper's Mask", "Honey Mask",
}

local out = {}
local function log(line)
    print("[BSS dump] " .. line)
    table.insert(out, line)
end

local setIdentity = setthreadidentity or set_thread_identity or (syn and syn.set_thread_identity)

local function runSafe(fn)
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

local mods = {}
for _, name in ipairs({ "Accessories", "Collectors" }) do
    local m = ReplicatedStorage:FindFirstChild(name)
    local ok, mod = false, nil
    if m then ok, mod = runSafe(function() return require(m) end) end
    if ok and type(mod) == "table" then
        mods[name] = mod
        local fns = {}
        for k, v in pairs(mod) do
            if type(v) == "function" then table.insert(fns, tostring(k)) end
        end
        table.sort(fns)
        log(name .. " functions: " .. table.concat(fns, ", "))
    else
        log(name .. ": require failed")
    end
end

local function lookup(itemName)
    for modName, mod in pairs(mods) do
        local getter = rawget(mod, "Get")
        if type(getter) == "function" then
            local ok, def = runSafe(function() return getter(itemName) end)
            if not (ok and type(def) == "table") then
                ok, def = runSafe(function() return getter(mod, itemName) end)
            end
            if ok and type(def) == "table" then
                return def, modName
            end
        end
    end
    return nil
end

local function shopFor(itemName)
    local shops = workspace:FindFirstChild("Shops")
    if not shops then return "?" end
    for _, sh in ipairs(shops:GetChildren()) do
        local items = sh:FindFirstChild("Items")
        if items and items:FindFirstChild(itemName) then return sh.Name end
    end
    return "-"
end

log("")
log("--- Prices ---")
for _, name in ipairs(ITEMS) do
    local def, src = lookup(name)
    if def then
        local ing = {}
        if type(def.Ingredients) == "table" then
            for _, pair in ipairs(def.Ingredients) do
                if type(pair) == "table" then
                    table.insert(ing, tostring(pair[1] or pair.Type) .. " x" .. tostring(pair[2] or pair.Amount))
                end
            end
        end
        log(string.format("%-22s cost=%-12s shop=%-12s [%s] %s", name, tostring(def.Cost), shopFor(name), src,
            table.concat(ing, ", ")))
    else
        log(string.format("%-22s NOT FOUND  shop=%s", name, shopFor(name)))
    end
end

-- Hive cells: to see how locked / empty slots are marked
log("")
log("--- Hive cells ---")
local hive
local honeycombs = workspace:FindFirstChild("Honeycombs")
if honeycombs then
    for _, h in ipairs(honeycombs:GetChildren()) do
        local owner = h:FindFirstChild("Owner")
        if owner and owner.Value == player then hive = h break end
    end
end
local cells = hive and hive:FindFirstChild("Cells")
if cells then
    log("cells total: " .. #cells:GetChildren())
    local shown = 0
    for _, cell in ipairs(cells:GetChildren()) do
        local parts = {}
        for _, c in ipairs(cell:GetChildren()) do
            if c:IsA("ValueBase") then
                table.insert(parts, c.Name .. "=" .. tostring(c.Value))
            end
        end
        for an, av in pairs(cell:GetAttributes()) do
            table.insert(parts, "@" .. an .. "=" .. tostring(av))
        end
        log(cell.Name .. ": " .. table.concat(parts, " "))
        shown += 1
        if shown >= 60 then break end
    end
else
    log("own hive not found")
end

-- Basic egg count and hive-slot related stats
local okS, statMod = runSafe(function() return require(ReplicatedStorage.ClientStatCache) end)
if okS and statMod then
    local okG, st = runSafe(function() return statMod:Get() end)
    if okG and type(st) == "table" then
        log("")
        log("Eggs.Basic = " .. tostring(st.Eggs and st.Eggs.Basic) .. ", Eggs.RoyalJelly = " .. tostring(st.Eggs and st.Eggs.RoyalJelly))
        for k, v in pairs(st) do
            local low = string.lower(tostring(k))
            if string.find(low, "slot", 1, true) or string.find(low, "hive", 1, true) then
                log("stat " .. tostring(k) .. " = " .. (type(v) == "table" and "<table>" or tostring(v)))
            end
        end
    end
end

log("")
log("Done")
local text = table.concat(out, "\n")
if setclipboard then pcall(setclipboard, text) print("[BSS dump] Result copied to clipboard") end
if writefile then pcall(writefile, "bss_prices_dump.txt", text) print("[BSS dump] Saved to bss_prices_dump.txt") end
