-- Stats Ahoy: a live dashboard for an Applied Energistics 2 network and the
-- power that runs it. Two tabs, on the computer's screen and every monitor:
--
--   ME     storage, crafting and network stats. Needs an "me_bridge"
--          peripheral: on Minecraft 26.1.2 that comes from the Applied
--          ComputerCraft mod (https://github.com/danielbowne/applied-computercraft).
--          Put this computer, or a wired modem, against any AE2 block of the
--          network. Advanced Peripherals' ME Bridge also works.
--
--   Power  what is stored in your energy cells and how fast that is rising
--          or falling, plus what sits in the ports of a Colossal Reactors
--          reactor. Needs no extra mod: CC: Tweaked can read any block that
--          holds FE, items or fluids. Put a wired modem on the block (for
--          example a Powah Ender Cell, and the reactor's power and resource
--          ports), right-click the modem to turn it on, and cable it to this
--          computer.

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

local REFRESH_SECONDS = 2       -- how often the fast stats are read
local SLOW_REFRESH_SECONDS = 30 -- item types, devices, patterns, reactor ports
local ENERGY_UNIT = "FE"        -- "FE" or "AE" (1 AE = 2 FE)
local ENERGY_SMOOTHING = 20     -- seconds the ME network's power use is averaged over
local RATE_SECONDS = 60         -- an energy cell's rise or fall is measured over this long
local FUEL_RATE_MINUTES = 30    -- reactor fuel use is measured over this long
local MAIN_CELL = nil           -- peripheral name of the main cell, e.g. "powah:ender_cell_nitro_0";
                                -- nil picks an Ender Cell, or else the largest cell
local STORAGE_WARN = 75         -- storage % that turns a bar yellow
local STORAGE_CRIT = 90         -- storage % that turns it red and raises an alert
local ENERGY_WARN = 30          -- main cell % that turns its bar yellow
local ENERGY_CRIT = 10          -- main cell % that turns it red and raises an alert
local FUEL_WARN_HOURS = 6       -- fuel that runs out sooner than this is shown in yellow
local START_TAB = nil           -- "me" or "power"; nil picks ME when there is a bridge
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

local feFactor = ENERGY_UNIT == "FE" and 1 or 0.5
local function fe(amount)
    return compact((tonumber(amount) or 0) * feFactor)
end
local RATE_UNIT = " " .. ENERGY_UNIT .. "/t"

local function levelColor(pct)
    if pct >= STORAGE_CRIT then return C.bad end
    if pct >= STORAGE_WARN then return C.warn end
    return C.good
end

--- "powah:ender_cell_nitro" -> "Ender Cell Nitro"
local function prettify(id)
    local words = tostring(id):gsub("^.-:", ""):gsub("_", " ")
    return (words:gsub("(%a)(%w*)", function(first, rest) return first:upper() .. rest end))
end

local function now()
    return os.epoch("utc") / 1000
end

--- Adds a reading to a list of { t, v } samples and forgets the old ones.
local function record(samples, value, keepSeconds)
    local t = now()
    samples[#samples + 1] = { t = t, v = value }
    while samples[1] and t - samples[1].t > keepSeconds do table.remove(samples, 1) end
end

--- Change per second over the last `window` seconds, or nil while there is
--- less than `minSpan` seconds of readings to go by.
local function trend(samples, window, minSpan)
    local newest = samples[#samples]
    if not newest then return nil end
    local oldest
    for _, sample in ipairs(samples) do
        if newest.t - sample.t <= window then
            oldest = sample
            break
        end
    end
    if not oldest or newest.t - oldest.t < minSpan then return nil end
    return (newest.v - oldest.v) / (newest.t - oldest.t)
end

--------------------------------------------------------------------------------
-- Reading the ME network
--------------------------------------------------------------------------------

local bridge = nil
local stats = { alerts = {}, power = { stores = {} } } -- what the views draw
local slowCache, slowReadAt = {}, -math.huge
local usedSamples = {}   -- item bytes in use, for the "full in" estimate
local smoothUsage, smoothAt = nil, nil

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

local function readSlow(due)
    if not due then return slowCache end
    local devices = call("getDevices")
    local patterns = call("getPatternCapacity")
    slowCache = {
        devices = type(devices) == "table" and devices or nil,
        patterns = type(patterns) == "table" and patterns or nil,
        types = readTypes(),
    }
    return slowCache
end

local function readME(slowDue)
    bridge = findBridge()
    if not bridge then
        smoothUsage, smoothAt = nil, nil
        return nil
    end

    local s = {}
    local connected = call("isConnected")
    if connected == nil then connected = call("isOnline") end
    s.connected = connected
    s.storage = readStorage()
    s.energy = readEnergy()
    s.channels = readChannels()
    s.crafting = readCrafting()
    local slow = readSlow(slowDue)
    s.devices, s.patterns, s.types = slow.devices, slow.patterns, slow.types

    -- The network's power use jumps around from tick to tick, so smooth it.
    local usage = tonumber(s.energy.usage)
    if usage then
        local t = now()
        if smoothUsage and smoothAt then
            local alpha = 1 - math.exp(-(t - smoothAt) / math.max(1, ENERGY_SMOOTHING))
            smoothUsage = smoothUsage + (usage - smoothUsage) * alpha
        else
            smoothUsage = usage
        end
        smoothAt = t
        s.usage = smoothUsage * 2 -- AE to FE
    end

    -- Seconds until item storage is full at the rate of the last ten minutes.
    local items = s.storage.items
    if items and tonumber(items.used) and tonumber(items.total) then
        record(usedSamples, items.used, 900)
        local rate = trend(usedSamples, 600, 120)
        if rate and rate > 0 then s.eta = (items.total - items.used) / rate end
    end
    return s
end

--------------------------------------------------------------------------------
-- Reading energy cells and reactor ports
--
-- CC: Tweaked exposes any block that holds FE as an "energy_storage"
-- peripheral (getEnergy, getEnergyCapacity), any inventory as "inventory"
-- and any tank as "fluid_storage". Nothing can report FE per tick, so the
-- rate is worked out from how the stored amount changes.
--------------------------------------------------------------------------------

local REACTOR_ID = "^colossal_reactors:"
local energySamples = {}  -- peripheral name -> samples of stored FE
local resources = {}      -- reactor port contents by id: { label, count, samples }
local resourceOrder = {}
local portCount = 0

local function readStores()
    local stores, ports = {}, {}
    local names = peripheral.getNames()
    table.sort(names)
    for _, name in ipairs(names) do
        local types = { peripheral.getType(name) }
        local has = {}
        for _, t in ipairs(types) do has[t] = true end
        local id = types[1] or name
        local isReactor = id:find(REACTOR_ID) ~= nil

        -- AE2 blocks hold a little FE too; the ME tab already covers them.
        if has.energy_storage and not has.me_bridge and not has.meBridge then
            local device = peripheral.wrap(name)
            local okStored, stored = pcall(device.getEnergy)
            local okCapacity, capacity = pcall(device.getEnergyCapacity)
            if okStored and okCapacity and tonumber(stored) and (tonumber(capacity) or 0) > 0 then
                local samples = energySamples[name] or {}
                energySamples[name] = samples
                record(samples, stored, RATE_SECONDS + 30)
                local perSecond = trend(samples, RATE_SECONDS, math.min(10, RATE_SECONDS))
                stores[#stores + 1] = {
                    name = name,
                    label = prettify(id),
                    stored = stored,
                    capacity = capacity,
                    rate = perSecond and perSecond / 20 or nil, -- FE per tick
                    reactor = isReactor,
                    ender = id:find("ender_cell") ~= nil,
                }
            end
        end
        if isReactor and (has.inventory or has.fluid_storage) then
            ports[#ports + 1] = { name = name, inventory = has.inventory, fluids = has.fluid_storage }
        end
    end

    -- Tell blocks of the same kind apart: "Energy Cell", "Energy Cell 2"...
    local seen = {}
    for _, store in ipairs(stores) do
        seen[store.label] = (seen[store.label] or 0) + 1
        if seen[store.label] > 1 then store.label = store.label .. " " .. seen[store.label] end
    end
    return stores, ports
end

--- Counts what is waiting in the reactor's resource ports. Items that are
--- also in the ME network are counted there too, so a port that is kept
--- topped up still shows how much is really left.
local function readPorts(ports)
    local counts = {}
    for _, port in ipairs(ports) do
        local device = peripheral.wrap(port.name)
        if port.inventory and device.list then
            local ok, list = pcall(device.list)
            for slot, item in pairs(ok and type(list) == "table" and list or {}) do
                if type(item) == "table" and item.name then
                    counts[item.name] = (counts[item.name] or 0) + (tonumber(item.count) or 0)
                    if not resources[item.name] then
                        local okDetail, detail = pcall(device.getItemDetail, slot)
                        resources[item.name] = {
                            label = okDetail and type(detail) == "table" and detail.displayName
                                or prettify(item.name),
                            samples = {},
                        }
                        resourceOrder[#resourceOrder + 1] = item.name
                    end
                end
            end
        end
        if port.fluids and device.tanks then
            local ok, tanks = pcall(device.tanks)
            for _, tank in pairs(ok and type(tanks) == "table" and tanks or {}) do
                if type(tank) == "table" and tank.name and (tonumber(tank.amount) or 0) > 0 then
                    local key = "fluid " .. tank.name
                    counts[key] = (counts[key] or 0) + tank.amount / 1000 -- buckets
                    if not resources[key] then
                        resources[key] = { label = prettify(tank.name), samples = {}, fluid = true }
                        resourceOrder[#resourceOrder + 1] = key
                    end
                end
            end
        end
    end

    local window = FUEL_RATE_MINUTES * 60
    for _, key in ipairs(resourceOrder) do
        local resource = resources[key]
        local count = counts[key] or 0
        local wasInME = resource.inME
        resource.inME = false
        if not resource.fluid and bridge and bridge.getItem then
            local ok, entry = pcall(bridge.getItem, { name = key })
            local stock = ok and type(entry) == "table" and (tonumber(entry.count) or tonumber(entry.amount))
            if stock and stock > 0 then
                count = count + stock
                resource.inME = true
            end
        end
        -- the ME stock joining or leaving the count is not fuel being used
        if wasInME ~= nil and wasInME ~= resource.inME then resource.samples = {} end
        resource.count = count
        record(resource.samples, count, window + 60)
        local perSecond = trend(resource.samples, window, 120)
        resource.perHour = perSecond and perSecond * 3600 or nil
    end
    portCount = #ports
end

local function readPower(slowDue)
    local stores, ports = readStores()
    if slowDue then readPorts(ports) end

    local power = { stores = stores, ports = portCount, resources = {}, others = {} }
    for _, key in ipairs(resourceOrder) do power.resources[#power.resources + 1] = resources[key] end

    -- The main cell, the reactor's own output buffer, and everything else.
    local buffer = { stored = 0, capacity = 0 }
    for _, store in ipairs(stores) do
        if store.reactor then
            buffer.stored = buffer.stored + store.stored
            buffer.capacity = buffer.capacity + store.capacity
        elseif MAIN_CELL and store.name == MAIN_CELL then
            power.main = store
        end
    end
    if not power.main then
        for _, store in ipairs(stores) do
            if not store.reactor then
                local best = power.main
                if not best or (store.ender and not best.ender)
                    or (store.ender == best.ender and store.capacity > best.capacity) then
                    power.main = store
                end
            end
        end
    end
    for _, store in ipairs(stores) do
        if not store.reactor and store ~= power.main then power.others[#power.others + 1] = store end
    end
    if buffer.capacity > 0 then power.buffer = buffer end
    return power
end

local function findAlerts(me, power)
    local alerts = {}
    if me then
        if me.connected == false then
            alerts[#alerts + 1] = "Network offline"
        elseif me.channels.controllerState == "CONTROLLER_CONFLICT" then
            alerts[#alerts + 1] = "Controller conflict"
        end
        if me.energy.powered == false then alerts[#alerts + 1] = "ME has no power" end
        for _, entry in ipairs({
            { me.storage.items, "Item storage" },
            { me.storage.fluids, "Fluid storage" },
            { me.types, "Item types" },
        }) do
            local pct = entry[1] and percent(entry[1].used, entry[1].total)
            if pct and pct >= STORAGE_CRIT then
                alerts[#alerts + 1] = entry[2] .. " " .. math.floor(pct) .. "% full"
            end
        end
    end
    local main = power.main
    if main and main.stored / main.capacity * 100 <= ENERGY_CRIT then
        alerts[#alerts + 1] = "Energy low"
    end
    return alerts
end

local function readAll()
    local t = os.clock()
    local slowDue = t - slowReadAt >= SLOW_REFRESH_SECONDS
    if slowDue then slowReadAt = t end
    local me = readME(slowDue)
    local power = readPower(slowDue)
    return { me = me, power = power, alerts = findAlerts(me, power) }
end

--------------------------------------------------------------------------------
-- Cards: what each one shows, as rows the views know how to paint
--
--   { kind = "meter", label, pct, color, value }   label  [bar]  62%  value
--   { kind = "text", left, right, rightShort, leftColor, rightColor }
--   { kind = "pair", { label, value }, { label, value } }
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
    if s.usage then
        cells[#cells + 1] = { "Power", fe(s.usage) .. RATE_UNIT }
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

local function energyColor(pct)
    if pct <= ENERGY_CRIT then return C.bad end
    if pct <= ENERGY_WARN then return C.warn end
    return C.good
end

local function signed(rate)
    return (rate >= 0 and "+" or "-") .. fe(math.abs(rate)) .. RATE_UNIT
end

local function stat(label, value, valueColor)
    return {
        kind = "text", left = label, right = value,
        leftColor = C.muted, rightColor = valueColor or C.text, keepRight = true,
    }
end

--- The main cell: how much is stored, and whether it is rising or falling.
local function cellCard(s)
    local cell = s.power.main
    if not cell then return nil end
    local pct = percent(cell.stored, cell.capacity) or 0
    local rows = {
        {
            kind = "meter", label = "Stored", pct = pct, color = energyColor(pct),
            value = fe(cell.stored) .. " / " .. fe(cell.capacity) .. " " .. ENERGY_UNIT,
        },
    }

    local rate = cell.rate
    local steady = rate and math.abs(rate) < math.max(0.5, cell.capacity * 1e-9)
    if not rate then
        rows[#rows + 1] = stat("Net change", "measuring..", C.muted)
    elseif steady then
        local note = pct >= 99.9 and "full" or (pct <= 0.1 and "empty" or "steady")
        rows[#rows + 1] = stat("Net change", note, pct <= 0.1 and C.bad or C.muted)
    else
        rows[#rows + 1] = stat("Net change", signed(rate), rate > 0 and C.good or C.bad)
        if rate > 0 then
            rows[#rows + 1] = stat("Full in", duration((cell.capacity - cell.stored) / (rate * 20)))
        else
            local seconds = cell.stored / (-rate * 20)
            rows[#rows + 1] = stat("Empty in", duration(seconds),
                seconds < 600 and C.bad or (seconds < 3600 and C.warn or C.text))
        end
    end

    -- What goes in and what comes out cannot be read separately, only the
    -- difference. The ME network's own draw is known, so show that next to it.
    if s.me and s.me.usage then
        rows[#rows + 1] = stat("ME network uses", fe(s.me.usage) .. RATE_UNIT, C.accent)
        if rate and not steady then
            rows[#rows + 1] = stat("Net without ME", signed(rate + s.me.usage))
        end
    end
    return {
        title = cell.label:upper(),
        right = math.floor(pct + 0.5) .. "%",
        rightColor = energyColor(pct),
        rows = rows,
    }
end

local function otherCellsCard(s)
    local others = s.power.others
    if #others == 0 then return nil end
    local rows = {}
    for _, cell in ipairs(others) do
        local pct = percent(cell.stored, cell.capacity) or 0
        local value = fe(cell.stored) .. " / " .. fe(cell.capacity)
        if cell.rate and math.abs(cell.rate) >= 0.5 then value = signed(cell.rate) end
        rows[#rows + 1] = {
            kind = "meter", label = cell.label, pct = pct, color = energyColor(pct),
            value = value, wideLabel = true,
        }
    end
    return { title = "OTHER CELLS", rows = rows }
end

local function reactorCard(s)
    local power = s.power
    if not power.buffer and #power.resources == 0 and power.ports == 0 then return nil end
    local rows = {}
    if power.buffer then
        local pct = percent(power.buffer.stored, power.buffer.capacity) or 0
        rows[#rows + 1] = {
            kind = "meter", label = "Output", pct = pct,
            -- a full buffer means the reactor makes more than is being taken
            color = pct >= 95 and C.warn or C.accent,
            value = pct >= 95 and "backed up" or (fe(power.buffer.stored) .. " " .. ENERGY_UNIT),
        }
    end

    local countsME = false
    for _, resource in ipairs(power.resources) do
        local count = resource.count or 0
        local amount = resource.fluid and (compact(count) .. " B") or compact(count)
        local long, color = amount, C.text
        local perHour = resource.perHour
        if perHour and math.abs(perHour) >= 0.5 then
            long = (perHour > 0 and "+" or "-") .. compact(math.abs(perHour)) .. "/h   " .. amount
            if perHour < 0 then
                local hours = count / -perHour
                long = duration(hours * 3600) .. " left   " .. long
                if hours < FUEL_WARN_HOURS then color = hours < 1 and C.bad or C.warn end
            end
        end
        if count <= 0 then color = C.bad end
        countsME = countsME or resource.inME
        rows[#rows + 1] = {
            kind = "text", left = resource.label, right = long, rightShort = amount,
            leftColor = C.text, rightColor = color, keepRight = true,
        }
    end
    if #power.resources == 0 then
        rows[#rows + 1] = {
            kind = "text", leftColor = C.muted,
            left = power.ports > 0 and "Resource ports are empty" or "No resource port connected",
        }
    end
    return {
        title = "REACTOR",
        right = #power.resources > 0 and (countsME and "in ports + ME" or "in ports") or nil,
        rows = rows,
    }
end

--------------------------------------------------------------------------------
-- Views (one per display: the terminal, plus every attached monitor)
--------------------------------------------------------------------------------

local MIN_CARD_WIDTH = 26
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
        if row.rightShort and inner - #rightText - 1 < math.min(#(row.left or ""), 12) then
            rightText = row.rightShort
        end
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

local TABS = { { id = "me", text = "ME" }, { id = "power", text = "Power" } }

local function buildView(frame)
    local view = { tab = START_TAB }
    frame.background = C.bg

    local header = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = C.bg })
    local status = header:addLabel({ x = 1, y = 1, text = "", foreground = C.muted })

    -- The tabs: click one (or touch it on a monitor) to switch.
    local tabButtons, tabsWidth = {}, 0
    for index, tab in ipairs(TABS) do
        local width = #tab.text + 2
        tabButtons[index] = header:addButton({
            x = tabsWidth + 1, y = 1, width = width, height = 1, text = tab.text,
        }):onClick(function()
            view.tab = tab.id
            view.render()
        end)
        tabsWidth = tabsWidth + width
    end

    local content = frame:addFrame({
        x = 1, y = 2, width = 1, height = 1,
        background = C.bg,
        scrollable = true,
        scrollXEnabled = false,
        scrollStep = 2,
        scrollbarColor = C.card,
        scrollbarThumbColor = C.track,
    })

    local function addCard(card, x, y, width)
        local height = 1 + #card.rows
        local panel = content:addFrame({ x = x, y = y, width = width, height = height, background = C.card })

        local labelWidth = 0
        for _, row in ipairs(card.rows) do
            if row.kind == "meter" and not row.job then
                labelWidth = math.max(labelWidth, math.min(#row.label, row.wideLabel and 16 or 8))
            end
        end
        labelWidth = math.min(labelWidth, math.floor(width / 2))

        panel:addCanvas({
            x = 1, y = 1, width = width, height = height,
            draw = function(_, buf)
                buf:fill(1, 1, width, 1, " ", C.muted, C.cardTitle)
                local right = card.right
                if right and #card.title + #right + 3 > width then right = card.rightShort end
                if right and #card.title + #right + 3 > width then right = nil end
                buf:blit(2, 1, fit(card.title, width - 2 - (right and #right + 1 or 0)), C.muted, C.cardTitle)
                if right then
                    buf:blit(width - #right, 1, right, card.rightColor or C.muted, C.cardTitle)
                end
                for index, row in ipairs(card.rows) do
                    paintRow(buf, row, index + 1, width, labelWidth)
                end
            end,
        })
        return height
    end

    local function showMessage(headline, body)
        local y = 2
        for _, message in ipairs({ { headline, C.bad }, { body, C.muted }, { "This screen updates by itself.", C.muted } }) do
            local label = content:addLabel({
                x = 2, y = y, width = math.max(1, content.width - 3),
                text = function() return message[1] end, foreground = message[2],
            })
            y = y + label.height + 1
        end
    end

    function view.render()
        local s = stats
        local width, height = frame.width, content.height
        local tab = view.tab or (s.me and "me") or (#s.power.stores > 0 and "power") or "me"

        for index, button in ipairs(tabButtons) do
            local active = TABS[index].id == tab
            button.background = active and C.cardTitle or C.bg
            button.foreground = active and C.text or C.muted
        end

        local statusText, statusColor = "", C.good
        if #s.alerts > 0 then
            statusText, statusColor = s.alerts[1], C.bad
            if #s.alerts > 1 then statusText = statusText .. " +" .. (#s.alerts - 1) end
        elseif s.me and s.me.channels.isBooting then
            statusText, statusColor = "booting", C.warn
        elseif s.me then
            statusText = "online"
        end
        statusText = fit(statusText, math.max(0, width - tabsWidth - 2))
        status.text = function() return statusText end
        status.foreground = statusColor
        status.x = math.max(1, width - #statusText)

        local children = content:getChildren()
        for i = #children, 1, -1 do children[i]:destroy() end

        if tab == "me" and not s.me then
            return showMessage("No ME bridge found.",
                "Install the Applied ComputerCraft mod, then put this computer (or a wired modem) against any powered AE2 block: controller, interface, drive or cable.")
        end
        if tab == "power" and #s.power.stores == 0 and s.power.ports == 0 then
            return showMessage("No energy cells found.",
                "Put a wired modem on your energy cell (and on the reactor's power and resource ports), right-click each modem so it turns red, and connect them to this computer with networking cable.")
        end

        -- How many columns fit, and how wide each card is.
        local columns = math.max(1, math.min(3, math.floor((width + 1) / (MIN_CARD_WIDTH + 1))))
        local cardWidth = math.floor((width - (columns - 1)) / columns)

        local function build(maxJobs)
            local cards = {}
            local function add(card)
                if card then cards[#cards + 1] = card end
            end
            if tab == "me" then
                add(storageCard(s.me))
                add(craftingCard(s.me, maxJobs))
                add(networkCard(s.me, cardWidth))
            else
                add(cellCard(s))
                add(reactorCard(s))
                add(otherCellsCard(s))
            end
            return cards
        end

        -- Each card goes into whichever column is shortest so far.
        local maxJobs = 3
        local cards = build(maxJobs)
        local columnOf, filled = {}, {}
        for i = 1, columns do filled[i] = 0 end
        for index, card in ipairs(cards) do
            local best = 1
            for i = 2, columns do
                if filled[i] < filled[best] then best = i end
            end
            columnOf[index] = best
            filled[best] = filled[best] + 1 + #card.rows
        end

        local function fits(list)
            local heights = {}
            for index, card in ipairs(list) do
                local column = columnOf[index]
                heights[column] = (heights[column] or 0) + 1 + #card.rows
                if heights[column] > height then return false end
            end
            return true
        end

        -- Spare rows go to a longer list of crafting jobs.
        if tab == "me" and fits(cards) then
            while maxJobs < #s.me.crafting.jobs and fits(build(maxJobs + 1)) do
                maxJobs = maxJobs + 1
            end
            cards = build(maxJobs)
        end

        local nextY = {}
        for i = 1, columns do nextY[i] = 1 end
        for index, card in ipairs(cards) do
            local column = columnOf[index]
            local x = 1 + (column - 1) * (cardWidth + 1)
            -- the last column takes the leftover cells
            local w = column == columns and (width - x + 1) or cardWidth
            nextY[column] = nextY[column] + addCard(card, x, nextY[column], w)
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

-- Reading peripherals takes a few game ticks, so it runs in the background
-- and the screens stay responsive.
basalt.schedule(function()
    while true do
        local ok, result = pcall(readAll)
        -- a failed read is usually a block detached halfway through: keep
        -- the last screen and try again
        if ok then stats = result end
        if ALERT_REDSTONE_SIDE then
            redstone.setOutput(ALERT_REDSTONE_SIDE, #stats.alerts > 0)
        end
        renderAll()
        sleep(REFRESH_SECONDS)
    end
end)

basalt.run()

if ALERT_REDSTONE_SIDE then redstone.setOutput(ALERT_REDSTONE_SIDE, false) end
