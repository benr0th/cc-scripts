-- Stats Ahoy: a live dashboard for an Applied Energistics 2 network.
--
-- Shows storage, energy, crafting and network stats as a grid of cards on
-- the computer's screen and on every attached monitor.
--
-- Needs an "me_bridge" peripheral. On Minecraft 26.1.2 that comes from the
-- Applied ComputerCraft mod (https://github.com/danielbowne/applied-computercraft):
-- put this computer, or a wired modem, against any AE2 block of the network
-- (controller, interface, drive, cable...). Advanced Peripherals' ME Bridge
-- block also works for the stats both mods share.

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

local REFRESH_SECONDS = 2       -- how often the fast stats are read
local SLOW_REFRESH_SECONDS = 30 -- item types, top items, devices, patterns (heavier)
local ENERGY_UNIT = "FE"        -- "FE" or "AE" (1 AE = 2 FE)
local ENERGY_SMOOTHING = 20     -- seconds the energy numbers are averaged over
local GRAPH_MINUTES = 10        -- how far back the energy graph goes
local STORAGE_WARN = 75         -- storage % that turns a bar yellow
local STORAGE_CRIT = 90         -- storage % that turns it red and raises an alert
local SHOW_TOP_ITEMS = true     -- list the most-stored items (reads the whole network)
local ALERT_REDSTONE_SIDE = nil -- e.g. "back": emit redstone while there is an alert
local MONITOR_TEXT_SCALE = nil  -- e.g. 0.5: set on every monitor; nil leaves them alone
local BASALT_INSTALLER = "https://basalt.madefor.cc/2.5/install.lua"

--------------------------------------------------------------------------------
-- Basalt 2.5 (shared with the to-do list if that is installed)
--------------------------------------------------------------------------------

local appDir = fs.getDir(shell.getRunningProgram())
local appPrefix = appDir == "" and "/" or "/" .. appDir .. "/"
package.path = appPrefix .. "?.lua;/todolist/?.lua;" .. package.path

local function loadBasalt()
    local ok, lib = pcall(require, "basalt25")
    if ok and type(lib) == "table" and lib.getMainFrame then return lib end

    local target = fs.combine(appDir, "basalt25.lua")
    if fs.exists(target) then
        error(target .. " is not a working Basalt 2.5 build: " .. tostring(lib)
            .. "\nDelete it and run this program again.", 0)
    end

    print("Basalt 2.5 is not installed. Installing...")
    shell.run("wget", "run", BASALT_INSTALLER, "minified", target)
    if not fs.exists(target) then
        error("Could not install Basalt 2.5. Is the HTTP API enabled?", 0)
    end
    package.loaded["basalt25"] = nil
    return require("basalt25")
end

local basalt = loadBasalt()
basalt.use("charts") -- adds the PixelGraph element used for the energy history

-- Basalt maps these onto the 16-color palette of each screen.
local C = {
    bg = basalt.rgb("#0d1117"),
    card = basalt.rgb("#161d27"),
    cardTitle = basalt.rgb("#212b38"),
    track = basalt.rgb("#2d3948"),
    text = basalt.rgb("#e6edf3"),
    muted = basalt.rgb("#8494a7"),
    accent = basalt.rgb("#4cc2ff"),
    good = basalt.rgb("#56d364"),
    warn = basalt.rgb("#e3b341"),
    bad = basalt.rgb("#f85149"),
}

--------------------------------------------------------------------------------
-- Formatting
--------------------------------------------------------------------------------

local function commas(n)
    local s = tostring(math.floor((tonumber(n) or 0) + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

--- 950 -> "950", 12345 -> "12.3k", 1234567 -> "1.23M"
local function compact(n)
    n = tonumber(n) or 0
    local sign = n < 0 and "-" or ""
    n = math.abs(n)
    if n < 10000 then
        if n ~= math.floor(n) and n < 100 then return sign .. ("%.1f"):format(n) end
        return sign .. commas(n)
    end
    local units = { "k", "M", "G", "T", "P" }
    local unit = 0
    while n >= 1000 and unit < #units do
        n = n / 1000
        unit = unit + 1
    end
    local digits = n >= 100 and 0 or (n >= 10 and 1 or 2)
    return sign .. ("%." .. digits .. "f"):format(n) .. units[unit]
end

local function duration(seconds)
    seconds = math.floor(seconds)
    if seconds < 3600 then return math.max(1, math.floor(seconds / 60)) .. "m" end
    if seconds < 86400 then
        return math.floor(seconds / 3600) .. "h " .. math.floor(seconds % 3600 / 60) .. "m"
    end
    return math.floor(seconds / 86400) .. "d " .. math.floor(seconds % 86400 / 3600) .. "h"
end

local function percent(used, total)
    used, total = tonumber(used), tonumber(total)
    if not used or not total or total <= 0 then return nil end
    return math.max(0, math.min(100, used / total * 100))
end

local function fit(str, room)
    str = tostring(str)
    if #str <= room then return str end
    if room <= 2 then return str:sub(1, math.max(0, room)) end
    return str:sub(1, room - 2) .. ".."
end

local energyFactor = ENERGY_UNIT == "FE" and 2 or 1
local function energy(ae)
    return compact((tonumber(ae) or 0) * energyFactor)
end

local function levelColor(pct)
    if pct >= STORAGE_CRIT then return C.bad end
    if pct >= STORAGE_WARN then return C.warn end
    return C.good
end

--------------------------------------------------------------------------------
-- Reading the network
--------------------------------------------------------------------------------

local bridge = nil
local stats = { missing = true, alerts = {} } -- what the views draw
local slowCache, slowReadAt = {}, -math.huge

-- Energy readings jump around from tick to tick, so they are smoothed, and a
-- sample is kept every few seconds for the graph and the storage trend.
local HISTORY_STEP = 5
local HISTORY_KEEP = math.ceil(math.max(GRAPH_MINUTES, 15) * 60 / HISTORY_STEP)
local history = {} -- { time, usage, input, used }
local smooth = { usage = nil, input = nil, at = nil }

local function findBridge()
    return peripheral.find("me_bridge") or peripheral.find("meBridge")
end

--- Calls the first of the named bridge methods that exists. Returns nil when
--- none exists or the call fails, so a missing stat just is not shown.
local function call(...)
    for _, name in ipairs({ ... }) do
        local method = bridge and bridge[name]
        if method then
            local ok, a, b = pcall(method)
            if ok then return a, b end
            return nil
        end
    end
    return nil
end

local function readStorage()
    local info = call("getStorageInfo")
    if type(info) == "table" then return info end
    -- one number at a time (Advanced Peripherals has only these)
    info = {}
    for key, kind in pairs({ items = "Item", fluids = "Fluid" }) do
        local total = call("getTotal" .. kind .. "Storage")
        local used = call("getUsed" .. kind .. "Storage")
        local available = call("getAvailable" .. kind .. "Storage")
        if total and not used and available then used = total - available end
        if total and used then info[key] = { total = total, used = used } end
    end
    return info
end

local function readEnergy()
    local info = call("getEnergyInfo")
    if type(info) == "table" then return info end
    return {
        usage = call("getEnergyUsage"),
        input = call("getAverageEnergyInput", "getAvgPowerInjection"),
    }
end

local function readChannels()
    local info = call("getChannelInfo")
    if type(info) == "table" then return info end
    local used = call("getUsedChannels")
    return used and { usedChannels = used } or {}
end

local function readCrafting()
    local cpus = call("getCraftingCPUs")
    if type(cpus) ~= "table" then cpus = {} end

    local tasks = call("getCraftingTasks")
    if type(tasks) ~= "table" then
        tasks = {}
        for _, cpu in ipairs(cpus) do
            if type(cpu.craftingJob) == "table" then
                local task = cpu.craftingJob
                task.cpu = cpu
                tasks[#tasks + 1] = task
            end
        end
    end

    local jobs = {}
    for _, task in ipairs(tasks) do
        local resource = type(task.resource) == "table" and task.resource or {}
        local completion = tonumber(task.completion)
        if not completion and tonumber(task.totalItems) and task.totalItems > 0 then
            completion = (tonumber(task.progress) or 0) / task.totalItems
        end
        jobs[#jobs + 1] = {
            name = tostring(resource.displayName or resource.name or "Unknown"),
            quantity = tonumber(task.quantity) or tonumber(resource.count),
            completion = completion and math.max(0, math.min(1, completion)) or nil,
        }
    end

    local busy = 0
    for _, cpu in ipairs(cpus) do
        if cpu.isBusy then busy = busy + 1 end
    end
    return { total = #cpus, busy = busy, jobs = jobs }
end

--- Item types in use against what the item cells can hold. A network can be
--- "full" on types long before it runs out of bytes.
local function readTypes()
    local cells = call("getCells")
    if type(cells) ~= "table" then return nil end
    local used, total = 0, 0
    for _, cell in ipairs(cells) do
        if type(cell) == "table" and cell.powered ~= false
            and (cell.type == "item" or cell.keyType == "ae2:i")
            and tonumber(cell.usedTypes) and tonumber(cell.totalTypes) then
            used = used + cell.usedTypes
            total = total + cell.totalTypes
        end
    end
    if total <= 0 then return nil end
    return { used = used, total = total }
end

local function readTopItems()
    if not SHOW_TOP_ITEMS then return nil end
    local items = call("getItems", "listItems")
    if type(items) ~= "table" then return nil end
    local list, totalCount = {}, 0
    for _, item in ipairs(items) do
        local count = type(item) == "table" and (tonumber(item.count) or tonumber(item.amount)) or 0
        if count > 0 then
            totalCount = totalCount + count
            list[#list + 1] = { name = tostring(item.displayName or item.name or "?"), count = count }
        end
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    local top = {}
    for i = 1, math.min(12, #list) do top[i] = list[i] end
    return { list = top, kinds = #list, count = totalCount }
end

local function readSlow()
    local now = os.clock()
    if now - slowReadAt < SLOW_REFRESH_SECONDS then return slowCache end
    slowReadAt = now
    local devices = call("getDevices")
    local patterns = call("getPatternCapacity")
    slowCache = {
        devices = type(devices) == "table" and devices or nil,
        patterns = type(patterns) == "table" and patterns or nil,
        types = readTypes(),
        top = readTopItems(),
    }
    return slowCache
end

local function findAlerts(s)
    local alerts = {}
    if s.connected == false then
        alerts[#alerts + 1] = "Network offline"
    elseif s.channels.controllerState == "CONTROLLER_CONFLICT" then
        alerts[#alerts + 1] = "Controller conflict"
    end
    if s.energy.powered == false then alerts[#alerts + 1] = "No power" end

    for _, entry in ipairs({
        { s.storage.items, "Item storage" },
        { s.storage.fluids, "Fluid storage" },
        { s.types, "Item types" },
    }) do
        local pct = entry[1] and percent(entry[1].used, entry[1].total)
        if pct and pct >= STORAGE_CRIT then
            alerts[#alerts + 1] = entry[2] .. " " .. math.floor(pct) .. "% full"
        end
    end
    return alerts
end

--- Smooths the energy readings and stores a history sample when one is due.
local function track(s)
    local now = os.clock()
    local dt = smooth.at and (now - smooth.at) or nil
    smooth.at = now
    for _, key in ipairs({ "usage", "input" }) do
        local value = tonumber(s.energy[key])
        if value then
            if smooth[key] and dt then
                local alpha = 1 - math.exp(-dt / math.max(1, ENERGY_SMOOTHING))
                smooth[key] = smooth[key] + (value - smooth[key]) * alpha
            else
                smooth[key] = value
            end
        end
    end
    s.usage, s.input = smooth.usage, smooth.input

    local last = history[#history]
    if not last or now - last.time >= HISTORY_STEP then
        history[#history + 1] = {
            time = now,
            usage = smooth.usage,
            input = smooth.input,
            used = s.storage.items and tonumber(s.storage.items.used) or nil,
        }
        while #history > HISTORY_KEEP do table.remove(history, 1) end
    end
end

--- Seconds until item storage is full at the rate of the last ten minutes,
--- or nil when it is not filling up (or there is too little history).
local function storageEta(s)
    local items = s.storage.items
    local newest = history[#history]
    if not items or not newest or not newest.used then return nil end
    local oldest
    for _, sample in ipairs(history) do
        if sample.used and newest.time - sample.time <= 600 then
            oldest = sample
            break
        end
    end
    if not oldest or newest.time - oldest.time < 120 then return nil end
    local rate = (newest.used - oldest.used) / (newest.time - oldest.time)
    if rate <= 0 then return nil end
    return (items.total - items.used) / rate
end

local function readAll()
    bridge = findBridge()
    if not bridge then
        slowReadAt = -math.huge
        return { missing = true, alerts = {} }
    end

    local s = {}
    local connected = call("isConnected")
    if connected == nil then connected = call("isOnline") end
    s.connected = connected
    s.storage = readStorage()
    s.energy = readEnergy()
    s.channels = readChannels()
    s.crafting = readCrafting()
    local slow = readSlow()
    s.devices, s.patterns, s.types, s.top = slow.devices, slow.patterns, slow.types, slow.top
    track(s)
    s.eta = storageEta(s)
    s.alerts = findAlerts(s)
    return s
end

--------------------------------------------------------------------------------
-- Cards: what each one shows, as rows the views know how to paint
--
--   { kind = "meter", label, pct, color, value }   label  [bar]  62%  value
--   { kind = "text", left, right, leftColor, rightColor }
--   { kind = "pair", { label, value }, { label, value } }
--   { kind = "graph" }                              the energy history
--------------------------------------------------------------------------------

local function storageCard(s)
    local rows = {}
    for _, entry in ipairs({
        { "Items", s.storage.items, " bytes" },
        { "Fluids", s.storage.fluids, " bytes" },
        { "Types", s.types, "" },
    }) do
        local data = entry[2]
        local pct = data and percent(data.used, data.total)
        if pct and (entry[1] ~= "Fluids" or data.total > 0) then
            rows[#rows + 1] = {
                kind = "meter", label = entry[1], pct = pct, color = levelColor(pct),
                value = compact(data.used) .. " / " .. compact(data.total),
            }
        end
    end
    if type(s.storage.other) == "table" then
        for keyType, data in pairs(s.storage.other) do
            local pct = type(data) == "table" and percent(data.used, data.total)
            if pct then
                rows[#rows + 1] = {
                    kind = "meter", label = tostring(keyType):gsub("^.-:", ""), pct = pct,
                    color = levelColor(pct),
                    value = compact(data.used) .. " / " .. compact(data.total),
                }
            end
        end
    end
    if #rows == 0 then return nil end

    local right, rightColor
    if s.eta and s.eta < 30 * 86400 then
        right = "full in " .. duration(s.eta)
        rightColor = s.eta < 3600 and C.bad or (s.eta < 86400 and C.warn or C.muted)
    end
    return { title = "STORAGE", right = right, rightColor = rightColor, rows = rows }
end

local function energyCard(s)
    if not s.usage then return nil end
    local rows = { { kind = "graph" } }
    if s.input then
        rows[#rows + 1] = {
            kind = "text",
            left = "Input " .. energy(s.input) .. " " .. ENERGY_UNIT .. "/t",
            leftColor = C.good,
            right = s.energy.powered == false and "unpowered" or nil,
            rightColor = C.bad,
        }
    end
    return {
        title = "ENERGY",
        right = energy(s.usage) .. " " .. ENERGY_UNIT .. "/t",
        rightColor = C.accent,
        rows = rows,
        graph = true,
    }
end

local function craftingCard(s, maxJobs)
    local crafting = s.crafting
    if crafting.total == 0 then return nil end
    local rows = {}
    local jobs = crafting.jobs
    local shown = math.min(#jobs, maxJobs)
    if #jobs > maxJobs then shown = maxJobs - 1 end
    for i = 1, shown do
        local job = jobs[i]
        rows[#rows + 1] = {
            kind = "meter",
            label = (job.quantity and (compact(job.quantity) .. "x ") or "") .. job.name,
            pct = (job.completion or 0) * 100,
            color = C.accent,
            job = true,
        }
    end
    if #jobs > shown then
        rows[#rows + 1] = { kind = "text", left = "+" .. (#jobs - shown) .. " more", leftColor = C.muted }
    end
    if #jobs == 0 then
        rows[#rows + 1] = { kind = "text", left = "No jobs running", leftColor = C.muted }
    end
    local allBusy = crafting.busy == crafting.total
    return {
        title = "CRAFTING",
        right = crafting.busy .. " / " .. crafting.total .. " CPUs busy",
        rightShort = crafting.busy .. "/" .. crafting.total,
        rightColor = allBusy and C.warn or (crafting.busy > 0 and C.accent or C.muted),
        rows = rows,
    }
end

local function networkCard(s, cardWidth)
    local cells = {}
    local c = s.channels
    if tostring(c.channelMode):upper() == "INFINITE" then
        cells[#cells + 1] = { "Channels", "unlimited" }
    elseif c.usedChannels then
        cells[#cells + 1] = { "Channels", commas(c.usedChannels) }
    end
    if s.devices and s.devices.totalNodes then
        cells[#cells + 1] = { "Nodes", commas(s.devices.totalNodes) }
    end
    if s.patterns and (tonumber(s.patterns.total) or 0) > 0 then
        cells[#cells + 1] = { "Patterns", commas(s.patterns.used) .. "/" .. commas(s.patterns.total) }
    end
    if s.devices and s.devices.totalIdlePower then
        cells[#cells + 1] = { "Idle", energy(s.devices.totalIdlePower) .. " " .. ENERGY_UNIT .. "/t" }
    end
    if #cells == 0 then return nil end
    -- two stats per row when they fit, otherwise one
    local half = math.floor((cardWidth - 3) / 2)
    local paired = true
    for _, cell in ipairs(cells) do
        if #cell[1] + 1 + #cell[2] > half then paired = false end
    end
    local rows = {}
    if paired then
        for i = 1, #cells, 2 do
            rows[#rows + 1] = { kind = "pair", cells[i], cells[i + 1] }
        end
    else
        for _, cell in ipairs(cells) do
            rows[#rows + 1] = {
                kind = "text", left = cell[1], right = cell[2],
                leftColor = C.muted, rightColor = C.text, keepRight = true,
            }
        end
    end
    return { title = "NETWORK", rows = rows }
end

local function topItemsCard(s, maxItems)
    local top = s.top
    if not top or #top.list == 0 then return nil end
    local rows = {}
    for i = 1, math.min(#top.list, maxItems) do
        rows[#rows + 1] = {
            kind = "text", left = top.list[i].name, right = compact(top.list[i].count),
            leftColor = C.text, rightColor = C.muted, keepRight = true,
        }
    end
    return {
        title = "TOP ITEMS",
        right = compact(top.count) .. " in " .. commas(top.kinds) .. " types",
        rightShort = commas(top.kinds) .. " types",
        rows = rows,
        list = true,
    }
end

--------------------------------------------------------------------------------
-- Views (one per display: the terminal, plus every attached monitor)
--------------------------------------------------------------------------------

local MIN_CARD_WIDTH = 26
local GRAPH_ROWS = 3
local views = {}

--- Paints a bar. It is two thirds of a row tall (the top third stays the
--- card's color), so bars on neighbouring rows do not merge into a block.
local function paintBar(buf, x, y, width, pct, color)
    if width <= 0 then return end
    local filled = math.floor(width * math.max(0, math.min(100, pct)) / 100 + 0.5)
    if pct > 0 then filled = math.max(1, filled) end
    if filled > 0 then buf:fill(x, y, filled, 1, "\131", C.card, color) end
    if filled < width then buf:fill(x + filled, y, width - filled, 1, "\131", C.card, C.track) end
end

local function paintRow(buf, row, y, width, labelWidth)
    local left, right = 2, width - 1
    local inner = right - left + 1

    if row.kind == "meter" then
        local pctText = ("%3d%%"):format(math.floor(row.pct + 0.5))
        local value = row.value
        if row.job then
            -- name on the left, a short bar and the percentage on the right
            local barWidth = inner >= 30 and 8 or 0
            local nameRoom = inner - #pctText - 1 - (barWidth > 0 and barWidth + 1 or 0)
            buf:blit(left, y, fit(row.label, nameRoom), C.text, nil)
            if barWidth > 0 then
                paintBar(buf, right - #pctText - barWidth, y, barWidth, row.pct, row.color)
            end
            buf:blit(right - #pctText + 1, y, pctText, C.muted, nil)
            return
        end
        -- label, bar, percentage, and the numbers when there is room for them
        local fixed = labelWidth + 1 + 1 + #pctText
        if value and inner - fixed - #value - 2 < 6 then value = nil end
        local barWidth = inner - fixed - (value and #value + 2 or 0)
        buf:blit(left, y, fit(row.label, labelWidth), C.text, nil)
        if barWidth >= 3 then
            paintBar(buf, left + labelWidth + 1, y, barWidth, row.pct, row.color)
        end
        local pctX = value and (right - #value - 2 - #pctText + 1) or (right - #pctText + 1)
        buf:blit(pctX, y, pctText, row.color, nil)
        if value then buf:blit(right - #value + 1, y, value, C.muted, nil) end
    elseif row.kind == "text" then
        local rightText = row.right or ""
        local room = inner - (#rightText > 0 and #rightText + 1 or 0)
        if room < 6 and not row.keepRight then
            rightText, room = "", inner
        end
        buf:blit(left, y, fit(row.left or "", math.max(0, room)), row.leftColor or C.text, nil)
        if #rightText > 0 then
            buf:blit(right - #rightText + 1, y, rightText, row.rightColor or C.muted, nil)
        end
    elseif row.kind == "pair" then
        local half = math.floor((inner - 1) / 2)
        for i = 1, 2 do
            local cell = row[i]
            if cell then
                local x = left + (i - 1) * (half + 1)
                local value = fit(cell[2], half)
                buf:blit(x, y, fit(cell[1], math.max(0, half - #value - 1)), C.muted, nil)
                buf:blit(x + half - #value, y, value, C.text, nil)
            end
        end
    end
end

local function buildView(frame)
    local view = {}
    frame.background = C.bg

    local header = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = C.bg })
    local title = header:addLabel({ x = 2, y = 1, text = "ME Network", foreground = C.accent })
    local status = header:addLabel({ x = 1, y = 1, text = "", foreground = C.muted })

    local content = frame:addFrame({
        x = 1, y = 2, width = 1, height = 1,
        background = C.bg,
        scrollable = true,
        scrollXEnabled = false,
        scrollStep = 2,
        scrollbarColor = C.card,
        scrollbarThumbColor = C.track,
    })

    --- Fills the graph with the last GRAPH_MINUTES of smoothed energy rates.
    local function fillGraph(graph, width)
        local buckets = width * 2
        local newest = history[#history]
        if not newest then return end
        local span = GRAPH_MINUTES * 60
        local bucketSeconds = span / buckets
        local sums = {}
        for _, sample in ipairs(history) do
            local age = newest.time - sample.time
            if age < span then
                local index = buckets - math.floor(age / bucketSeconds)
                local bucket = sums[index]
                if not bucket then
                    bucket = { usage = 0, input = 0, n = 0 }
                    sums[index] = bucket
                end
                bucket.usage = bucket.usage + (sample.usage or 0)
                bucket.input = bucket.input + (sample.input or 0)
                bucket.n = bucket.n + 1
            end
        end

        local first
        for i = 1, buckets do
            if sums[i] then
                first = i
                break
            end
        end
        if not first then return end

        local usage, input, peak = {}, {}, 0
        local last = sums[first]
        for i = first, buckets do
            last = sums[i] or last
            usage[#usage + 1] = last.usage / last.n
            input[#input + 1] = last.input / last.n
            peak = math.max(peak, usage[#usage], input[#input])
        end

        graph.minValue = 0
        graph.maxValue = math.max(1, peak * 1.15)
        -- Short history is drawn against the right edge, like the rest will be.
        graph:addSeries("input", { color = C.good, pointCount = buckets })
        graph:addSeries("usage", { color = C.accent, pointCount = buckets })
        for _ = 1, buckets - #usage do
            graph:addPoint("input", input[1])
            graph:addPoint("usage", usage[1])
        end
        for i = 1, #usage do
            graph:addPoint("input", input[i])
            graph:addPoint("usage", usage[i])
        end
    end

    local function cardHeight(card, graphRows)
        local height = 1
        for _, row in ipairs(card.rows) do
            height = height + (row.kind == "graph" and graphRows or 1)
        end
        return height
    end

    local function addCard(card, x, y, width, graphRows)
        local height = cardHeight(card, graphRows)
        local panel = content:addFrame({ x = x, y = y, width = width, height = height, background = C.card })

        local labelWidth = 0
        for _, row in ipairs(card.rows) do
            if row.kind == "meter" and not row.job then
                labelWidth = math.max(labelWidth, #row.label)
            end
        end
        labelWidth = math.min(labelWidth, 8)

        local graphY
        panel:addCanvas({
            x = 1, y = 1, width = width, height = height,
            draw = function(_, buf)
                buf:fill(1, 1, width, 1, " ", C.muted, C.cardTitle)
                local right = card.right
                if right and #card.title + #right + 3 > width - 2 then right = card.rightShort end
                buf:blit(2, 1, fit(card.title, width - 2), C.muted, C.cardTitle)
                if right and #card.title + #right + 3 <= width then
                    buf:blit(width - #right, 1, right, card.rightColor or C.muted, C.cardTitle)
                end
                local rowY = 2
                for _, row in ipairs(card.rows) do
                    if row.kind == "graph" then
                        rowY = rowY + graphRows
                    else
                        paintRow(buf, row, rowY, width, labelWidth)
                        rowY = rowY + 1
                    end
                end
            end,
        })

        local rowY = 2
        for _, row in ipairs(card.rows) do
            if row.kind == "graph" then
                graphY = rowY
                rowY = rowY + graphRows
            else
                rowY = rowY + 1
            end
        end
        if graphY and width > 4 then
            local graph = panel:addPixelGraph({
                x = 2, y = graphY, width = width - 2, height = graphRows, background = C.card,
            })
            fillGraph(graph, width - 2)
        end
        return height
    end

    local function renderMissing()
        local width = content.width
        local y = 2
        for _, message in ipairs({
            { "No ME bridge found.", C.bad },
            { "", nil },
            { "Install the Applied ComputerCraft mod, then put this computer (or a wired modem) against any powered AE2 block: controller, interface, drive or cable.", C.muted },
            { "", nil },
            { "This screen updates by itself.", C.muted },
        }) do
            if message[1] == "" then
                y = y + 1
            else
                local label = content:addLabel({
                    x = 2, y = y, width = math.max(1, width - 3),
                    text = message[1], foreground = message[2],
                })
                y = y + label.height
            end
        end
    end

    function view.render()
        local s = stats
        local width, height = frame.width, content.height

        local statusText, statusColor = "online", C.good
        if s.missing then
            statusText, statusColor = "no bridge", C.bad
        elseif #s.alerts > 0 then
            statusText, statusColor = s.alerts[1], C.bad
            if #s.alerts > 1 then statusText = statusText .. " +" .. (#s.alerts - 1) end
        elseif s.channels.isBooting then
            statusText, statusColor = "booting", C.warn
        end
        statusText = statusText:sub(1, math.max(1, width - 2))
        status.text = statusText
        status.foreground = statusColor
        status.x = math.max(1, width - #statusText)
        title.visible = #statusText + 13 <= width

        local children = content:getChildren()
        for i = #children, 1, -1 do children[i]:destroy() end

        if s.missing then return renderMissing() end

        -- How many columns fit, and how wide each card is.
        local columns = math.max(1, math.min(3, math.floor((width + 1) / (MIN_CARD_WIDTH + 1))))
        local cardWidth = math.floor((width - (columns - 1)) / columns)

        local function build(maxJobs, maxItems)
            local cards = {}
            local function add(card)
                if card then cards[#cards + 1] = card end
            end
            add(storageCard(s))
            add(energyCard(s))
            add(craftingCard(s, maxJobs))
            add(networkCard(s, cardWidth))
            if maxItems > 0 then add(topItemsCard(s, maxItems)) end
            return cards
        end

        -- Each card goes into whichever column is shortest so far. Which
        -- cards exist does not depend on how long their lists are, so the
        -- columns chosen here stay valid while the lists grow below.
        local maxJobs, maxItems, graphRows = 3, 3, GRAPH_ROWS
        local cards = build(maxJobs, maxItems)
        local columnOf, filled = {}, {}
        for i = 1, columns do filled[i] = 0 end
        for index, card in ipairs(cards) do
            local best = 1
            for i = 2, columns do
                if filled[i] < filled[best] then best = i end
            end
            columnOf[index] = best
            filled[best] = filled[best] + cardHeight(card, graphRows)
        end

        local function columnHeights(list, rows)
            local heights = {}
            for i = 1, columns do heights[i] = 0 end
            for index, card in ipairs(list) do
                heights[columnOf[index]] = heights[columnOf[index]] + cardHeight(card, rows)
            end
            return heights
        end

        local function fits(list, rows)
            for _, columnHeight in ipairs(columnHeights(list, rows)) do
                if columnHeight > height then return false end
            end
            return true
        end

        -- Too tall for a single column: drop the item list before scrolling.
        if columns == 1 and not fits(cards, graphRows) and cards[#cards].list then
            cards[#cards] = nil
            maxItems = 0
        end

        if fits(cards, graphRows) then
            -- Spare rows go to longer lists first, then to a taller graph.
            while maxJobs < #s.crafting.jobs and fits(build(maxJobs + 1, maxItems), graphRows) do
                maxJobs = maxJobs + 1
            end
            while s.top and maxItems > 0 and maxItems < math.min(10, #s.top.list)
                and fits(build(maxJobs, maxItems + 1), graphRows) do
                maxItems = maxItems + 1
            end
            cards = build(maxJobs, maxItems)
            while graphRows < 9 and fits(cards, graphRows + 1) do
                graphRows = graphRows + 1
            end
        end

        local nextY = {}
        for i = 1, columns do nextY[i] = 1 end
        for index, card in ipairs(cards) do
            local column = columnOf[index]
            local x = 1 + (column - 1) * (cardWidth + 1)
            -- the last column takes the leftover cells
            local w = column == columns and (width - x + 1) or cardWidth
            nextY[column] = nextY[column] + addCard(card, x, nextY[column], w, graphRows)
        end
    end

    function view.layout()
        local width, height = frame.width, frame.height
        header.width = width
        content.width = width
        content.height = math.max(1, height - 1)
        view.render()
    end

    view.layout()
    return view
end

local function renderAll()
    for _, view in ipairs(views) do view.render() end
end

--------------------------------------------------------------------------------
-- Start
--------------------------------------------------------------------------------

views[#views + 1] = buildView(basalt.getMainFrame())

for _, monitor in ipairs({ peripheral.find("monitor") }) do
    if MONITOR_TEXT_SCALE then monitor.setTextScale(MONITOR_TEXT_SCALE) end
    views[#views + 1] = buildView(basalt.createFrame(monitor))
end

basalt.schedule(function()
    while true do
        local event = os.pullEvent()
        if event == "term_resize" or event == "monitor_resize" then
            for _, view in ipairs(views) do view.layout() end
        end
    end
end)

-- Reading the network takes a few game ticks, so it runs in the background
-- and the screens stay responsive.
basalt.schedule(function()
    while true do
        local ok, result = pcall(readAll)
        if ok then
            stats = result
        else
            -- e.g. the bridge was detached halfway through a read
            stats = { missing = true, alerts = {} }
        end
        if ALERT_REDSTONE_SIDE then
            redstone.setOutput(ALERT_REDSTONE_SIDE, stats.missing or #stats.alerts > 0)
        end
        renderAll()
        sleep(REFRESH_SECONDS)
    end
end)

basalt.run()

if ALERT_REDSTONE_SIDE then redstone.setOutput(ALERT_REDSTONE_SIDE, false) end
