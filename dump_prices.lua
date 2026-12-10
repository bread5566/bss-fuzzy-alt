-- Diagnostic v2: finds where the game stores shop item prices.
-- Prints to the console (F9) and, if supported, copies the result to the clipboard
-- and saves it to bss_prices_dump.txt in the executor's workspace folder.
--
-- v1 found only sticker definitions, and many modules failed with
-- "Cannot require a non-RobloxScript module from a RobloxScript".
-- v2: requires modules with a normal LocalScript thread identity, matches item names
-- loosely (PorcelainDipper, porcelain_dipper...), scans the Lua heap (getgc) and workspace.Shops.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TARGETS = { "Magnet", "Porcelain Dipper", "Port-O-Hive", "Canister", "Beekeeper's Mask", "Super-Scooper" }
local MAX_DEPTH = 7
local MAX_HITS = 40

local out = {}
local function log(line)
    print("[BSS dump] " .. line)
    table.insert(out, line)
end

local function norm(s)
    return string.lower((string.gsub(tostring(s), "[^%w]", "")))
end

local targetNorm = {}
for _, n in ipairs(TARGETS) do targetNorm[norm(n)] = n end

local function fmtValue(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

local function dumpTable(t, indent, depth)
    depth = depth or 0
    for k, v in pairs(t) do
        if type(v) == "table" then
            log(indent .. tostring(k) .. " = {")
            if depth < 2 then
                dumpTable(v, indent .. "    ", depth + 1)
            else
                log(indent .. "    ...")
            end
            log(indent .. "}")
        elseif type(v) ~= "function" then
            log(indent .. tostring(k) .. " = " .. fmtValue(v))
        end
    end
end

-- Skip cosmetics: stickers/bundles mention tool names but have no prices
local function isCosmetic(t)
    return rawget(t, "CosmeticType") ~= nil or rawget(t, "StackBuffs") ~= nil
end

local hits = 0
local reported = {}
local function report(t, label, where)
    if reported[t] or hits >= MAX_HITS or isCosmetic(t) then return end
    reported[t] = true
    hits += 1
    log("")
    log("=== FOUND " .. label .. " ===")
    log("where: " .. where)
    dumpTable(t, "    ")
end

local function walk(root, rootName)
    local seen = {}
    local function rec(t, path, depth)
        if depth > MAX_DEPTH or seen[t] then return end
        seen[t] = true
        for k, v in pairs(t) do
            if type(v) == "table" then
                local childPath = path .. "." .. tostring(k)
                local nameField = rawget(v, "Name")
                local hitK = type(k) == "string" and targetNorm[norm(k)]
                local hitN = type(nameField) == "string" and targetNorm[norm(nameField)]
                if hitK or hitN then
                    report(v, hitK or hitN, childPath)
                end
                rec(v, childPath, depth + 1)
            end
        end
    end
    pcall(rec, root, rootName, 0)
end

-- 1. Top-level layout, to see which modules may hold shop data
log("--- ReplicatedStorage top level ---")
for _, c in ipairs(ReplicatedStorage:GetChildren()) do
    log(string.format("%s [%s] children=%d", c.Name, c.ClassName, #c:GetChildren()))
end

-- 2. Require modules with a LocalScript identity (fixes "non-RobloxScript module" errors)
local setIdentity = setthreadidentity or set_thread_identity or (syn and syn.set_thread_identity)

local function safeRequire(m)
    local done, ok, data = false, false, nil
    task.spawn(function()
        if setIdentity then pcall(setIdentity, 2) end
        ok, data = pcall(require, m)
        done = true
    end)
    local deadline = os.clock() + 2
    while not done and os.clock() < deadline do task.wait() end
    if done and ok then return data end
    return nil
end

local modules, loaded = {}, 0
for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
    if d:IsA("ModuleScript") then table.insert(modules, d) end
end
log("")
log(string.format("--- Modules: %d, identity switch: %s ---", #modules, setIdentity and "yes" or "no"))
for _, m in ipairs(modules) do
    local data = safeRequire(m)
    if type(data) == "table" then
        loaded += 1
        walk(data, m:GetFullName())
    end
end
log(string.format("Modules loaded as tables: %d", loaded))

-- 3. Heap scan: finds item tables even inside modules we could not require
if getgc then
    log("")
    log("--- getgc heap scan ---")
    local ok, objs = pcall(getgc, true)
    if ok and type(objs) == "table" then
        local scanned = 0
        for _, t in ipairs(objs) do
            if type(t) == "table" then
                scanned += 1
                local nameField = rawget(t, "Name")
                if type(nameField) == "string" and targetNorm[norm(nameField)] then
                    report(t, targetNorm[norm(nameField)], "getgc table")
                end
                for _, key in ipairs(TARGETS) do
                    local v = rawget(t, key)
                    if type(v) == "table" then
                        report(v, key, "getgc table key")
                    end
                end
            end
        end
        log(string.format("Heap tables scanned: %d", scanned))
    else
        log("getgc failed")
    end
else
    log("getgc not supported by this executor")
end

-- 4. workspace.Shops: price may be stored in Value objects or shown on BillboardGuis
log("")
log("--- workspace.Shops ---")
local shops = workspace:FindFirstChild("Shops")
if shops then
    for _, sh in ipairs(shops:GetChildren()) do
        local kids = {}
        for _, c in ipairs(sh:GetChildren()) do
            table.insert(kids, c.Name .. "[" .. c.ClassName .. "]")
            if #kids >= 15 then break end
        end
        log(sh.Name .. ": " .. table.concat(kids, ", "))
    end
    for _, d in ipairs(shops:GetDescendants()) do
        if d:IsA("ValueBase") and string.find(string.lower(d.Name), "cost", 1, true)
            or d:IsA("ValueBase") and string.find(string.lower(d.Name), "price", 1, true)
        then
            log(string.format("value: %s = %s", d:GetFullName(), tostring(d.Value)))
        end
    end
else
    log("workspace.Shops not found")
end

log("")
log(string.format("Done: %d item tables found", hits))

local text = table.concat(out, "\n")
if setclipboard then
    pcall(setclipboard, text)
    print("[BSS dump] Result copied to clipboard")
end
if writefile then
    pcall(writefile, "bss_prices_dump.txt", text)
    print("[BSS dump] Saved to bss_prices_dump.txt (executor workspace folder)")
end
