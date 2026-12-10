-- Diagnostic v3: shop price lookup.
-- v2 showed that item data is not stored as plain tables: the item modules
-- (Collectors, Backpacks, Accessories, ItemPackages, ShopTools, Items) are APIs with functions.
-- v3 lists their functions, calls the getter-like ones with a sample item name,
-- and dumps the contents of the shop Items folders in workspace.Shops.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MODULES = { "Collectors", "Backpacks", "Accessories", "ItemPackages", "ShopTools", "Items" }
local SAMPLES = {
    Collectors = "Magnet",
    Backpacks = "Canister",
    Accessories = "Canister",
    ItemPackages = "Magnet",
    ShopTools = "Magnet",
    Items = "Magnet",
}
local SHOPS = { "BasicShop", "ProShop", "Mountaintop" }

local out = {}
local function log(line)
    print("[BSS dump] " .. line)
    table.insert(out, line)
end

local function fmtValue(v)
    if type(v) == "string" then return string.format("%q", v) end
    return tostring(v)
end

local function dumpTable(t, indent, depth, seen)
    seen = seen or {}
    if seen[t] then log(indent .. "<cycle>") return end
    seen[t] = true
    local n = 0
    for k, v in pairs(t) do
        n += 1
        if n > 60 then log(indent .. "...") break end
        if type(v) == "table" then
            log(indent .. tostring(k) .. " = {")
            if depth < 3 then
                dumpTable(v, indent .. "    ", depth + 1, seen)
            else
                log(indent .. "    ...")
            end
            log(indent .. "}")
        else
            log(indent .. tostring(k) .. " = " .. (type(v) == "function" and "<function>" or fmtValue(v)))
        end
    end
end

local setIdentity = setthreadidentity or set_thread_identity or (syn and syn.set_thread_identity)

-- Runs fn with a LocalScript identity and a 2 s timeout
local function runSafe(fn)
    local done, ok, a = false, false, nil
    task.spawn(function()
        if setIdentity then pcall(setIdentity, 2) end
        ok, a = pcall(fn)
        done = true
    end)
    local deadline = os.clock() + 2
    while not done and os.clock() < deadline do task.wait() end
    if not done then return false, "timeout" end
    return ok, a
end

local function isGetterName(k)
    local low = string.lower(k)
    return string.find(low, "get", 1, true) or string.find(low, "find", 1, true)
        or string.find(low, "cost", 1, true) or string.find(low, "price", 1, true)
        or string.find(low, "info", 1, true) or string.find(low, "data", 1, true)
end

for _, modName in ipairs(MODULES) do
    log("")
    log("========== " .. modName .. " ==========")
    local m = ReplicatedStorage:FindFirstChild(modName)
    if not m then
        log("not found")
        continue
    end
    local kids = {}
    for _, c in ipairs(m:GetChildren()) do
        table.insert(kids, c.Name .. "[" .. c.ClassName .. "]")
        if #kids >= 25 then table.insert(kids, "...") break end
    end
    log("children: " .. table.concat(kids, ", "))

    local ok, data = runSafe(function() return require(m) end)
    if not ok then
        log("require failed: " .. tostring(data))
        continue
    end
    log("type: " .. type(data))
    if type(data) ~= "table" then continue end

    log("keys:")
    dumpTable(data, "    ", 2)

    local sample = SAMPLES[modName]
    for k, v in pairs(data) do
        if type(k) == "string" and type(v) == "function" and isGetterName(k) then
            for _, style in ipairs({ "method", "function" }) do
                local okCall, res = runSafe(function()
                    if style == "method" then
                        return v(data, sample)
                    end
                    return v(sample)
                end)
                if okCall and res ~= nil then
                    log(string.format("--- %s.%s(%s) [%s] -> %s", modName, k, sample, style, type(res)))
                    if type(res) == "table" then
                        dumpTable(res, "    ", 0)
                    else
                        log("    " .. fmtValue(res))
                    end
                    break
                end
            end
        end
    end
end

-- Shop item folders: price may be stored on the item models
for _, shopName in ipairs(SHOPS) do
    log("")
    log("========== workspace.Shops." .. shopName .. ".Items ==========")
    local sh = workspace:FindFirstChild("Shops") and workspace.Shops:FindFirstChild(shopName)
    local items = sh and sh:FindFirstChild("Items")
    if not items then
        log("not found")
        continue
    end
    local lines = 0
    local function rec(inst, indent, depth)
        for _, c in ipairs(inst:GetChildren()) do
            lines += 1
            if lines > 120 then return end
            local extra = ""
            if c:IsA("ValueBase") then
                extra = " = " .. fmtValue(c.Value)
            elseif c:IsA("TextLabel") or c:IsA("TextButton") then
                extra = " text=" .. fmtValue(c.Text)
            end
            local attrs = {}
            for an, av in pairs(c:GetAttributes()) do
                table.insert(attrs, an .. "=" .. fmtValue(av))
            end
            if #attrs > 0 then extra = extra .. " attrs{" .. table.concat(attrs, ", ") .. "}" end
            log(indent .. c.Name .. " [" .. c.ClassName .. "]" .. extra)
            if depth < 3 and not c:IsA("BasePart") then
                rec(c, indent .. "    ", depth + 1)
            end
        end
    end
    rec(items, "    ", 0)
end

log("")
log("Done")

local text = table.concat(out, "\n")
if setclipboard then
    pcall(setclipboard, text)
    print("[BSS dump] Result copied to clipboard")
end
if writefile then
    pcall(writefile, "bss_prices_dump.txt", text)
    print("[BSS dump] Saved to bss_prices_dump.txt (executor workspace folder)")
end
