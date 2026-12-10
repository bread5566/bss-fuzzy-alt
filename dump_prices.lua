-- Diagnostic: finds where the game stores shop items (prices, ingredients) in ReplicatedStorage.
-- Prints to the console (F9) and, if the executor supports it, copies the result to the clipboard
-- and saves it to bss_prices_dump.txt in the executor's workspace folder.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local TARGETS = { "Magnet", "Porcelain Dipper", "Port-O-Hive", "Canister", "Beekeeper's Mask" }
local MAX_DEPTH = 7

local out = {}
local function log(line)
    print("[BSS dump] " .. line)
    table.insert(out, line)
end

local function fmtValue(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

-- Prints a table up to 2 levels deep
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

local targetSet = {}
for _, n in ipairs(TARGETS) do targetSet[n] = true end

-- require() with a 2 s timeout, so a yielding module cannot hang the dump
local function safeRequire(m)
    local done, ok, data = false, false, nil
    task.spawn(function()
        ok, data = pcall(require, m)
        done = true
    end)
    local deadline = os.clock() + 2
    while not done and os.clock() < deadline do task.wait() end
    if done and ok then return data end
    return nil
end

local modules = {}
for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
    if d:IsA("ModuleScript") then table.insert(modules, d) end
end
log(string.format("ModuleScripts in ReplicatedStorage: %d", #modules))

local hits = 0
for _, m in ipairs(modules) do
    local data = safeRequire(m)
    if type(data) == "table" then
        local seen = {}
        local function walk(t, path, depth)
            if depth > MAX_DEPTH or seen[t] then return end
            seen[t] = true
            for k, v in pairs(t) do
                local keyStr = tostring(k)
                local childPath = path .. "." .. keyStr
                local nameField = (type(v) == "table") and rawget(v, "Name") or nil
                if (targetSet[keyStr] or (type(nameField) == "string" and targetSet[nameField])) and type(v) == "table" then
                    hits += 1
                    log("")
                    log("=== FOUND " .. (targetSet[keyStr] and keyStr or nameField) .. " ===")
                    log("module: " .. m:GetFullName())
                    log("path:   " .. childPath)
                    dumpTable(v, "    ")
                elseif type(v) == "string" and targetSet[v] then
                    log(string.format("mention: %s  (%s = %q)", m:GetFullName(), childPath, v))
                end
                if type(v) == "table" then
                    walk(v, childPath, depth + 1)
                end
            end
        end
        pcall(walk, data, m.Name, 0)
    end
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
