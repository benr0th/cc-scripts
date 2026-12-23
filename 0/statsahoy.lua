-- Stats Ahoy: a live dashboard for an Applied Energistics 2 network, the
-- chests, tanks and machines around it, and the power that runs it all.
-- Three tabs, on the computer's screen and every monitor:
--
--   ME         storage, crafting and network stats, plus a watchlist of the
--              items you never want to run out of. Needs an "me_bridge"
--              peripheral: on Minecraft 26.1.2 that comes from the Applied
--              ComputerCraft mod (https://github.com/danielbowne/applied-computercraft).
--              Put this computer, or a wired modem, against any AE2 block of
--              the network. Advanced Peripherals' ME Bridge also works.
--
--   Logistics  what is in every chest, tank and machine you connect, how
--              full it is and how fast that is rising or falling. Made for
--              the ends of a Logistics Network (or any pipe) route: put a
--              wired modem on the block, right-click the modem to turn it
--              on, and cable it to this computer.
--
--   Power      what is stored in your energy cells and how fast that is
--              rising or falling, plus what sits in the ports of a Colossal
--              Reactors reactor. Wired modems again: on the cell (for
--              example a Powah Ender Cell) and on the reactor's power and
--              resource ports.
--
-- The Logistics and Power tabs need no extra mod: CC: Tweaked can read any
-- block that holds FE, items or fluids.
--
-- The watchlist is kept with commands (the dashboard picks changes up by
-- itself, so on an advanced computer you can run these in a second tab):
--
--   statsahoy watch iron ingot 512    watch an item, alert under 512
--   statsahoy watch lava              watch without a minimum (fluids in buckets)
--   statsahoy watch                   show the list
--   statsahoy unwatch iron ingot      stop watching

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

local REFRESH_SECONDS = 2       -- how often the fast stats are read
local STOCK_REFRESH_SECONDS = 10 -- inventories, tanks and the watchlist
local SLOW_REFRESH_SECONDS = 30 -- item types, devices, patterns, reactor ports
local ENERGY_UNIT = "FE"        -- "FE" or "AE" (1 AE = 2 FE)
local ENERGY_SMOOTHING = 20     -- seconds the ME network's power use is averaged over
local RATE_SECONDS = 60         -- an energy cell's rise or fall is measured over this long
local STOCK_RATE_MINUTES = 10   -- so is that of inventories, tanks and watched items
local FUEL_RATE_MINUTES = 30    -- reactor fuel use is measured over this long
local MAIN_CELL = nil           -- peripheral name of the main cell, e.g. "powah:ender_cell_nitro_0";
                                -- nil picks an Ender Cell, or else the largest cell
local NAMES = {}                -- your own names for blocks on the Logistics tab, e.g.
                                -- { ["minecraft:chest_3"] = "Iron buffer" }
local IGNORE = {}               -- blocks to leave off the Logistics tab, by (part of)
                                -- their peripheral name, e.g. { "minecraft:hopper" }
local STORAGE_WARN = 75         -- storage % that turns a bar yellow
local STORAGE_CRIT = 90         -- storage % that turns it red and raises an alert
local ENERGY_WARN = 30          -- main cell % that turns its bar yellow
local ENERGY_CRIT = 10          -- main cell % that turns it red and raises an alert
local FUEL_WARN_HOURS = 6       -- fuel that runs out sooner than this is shown in yellow
local START_TAB = nil           -- "me", "logistics" or "power"; nil picks the first with something to show
local ALERT_REDSTONE_SIDE = nil -- e.g. "back": emit redstone while there is an alert
local MONITOR_TEXT_SCALE = nil  -- e.g. 0.5: set on every monitor; nil leaves them alone
local BASALT_INSTALLER = "https://basalt.madefor.cc/2.5/install.lua"

local appDir = fs.getDir(shell.getRunningProgram())
local appPrefix = appDir == "" and "/" or "/" .. appDir .. "/"
local programName = (fs.getName(shell.getRunningProgram()):gsub("%.lua$", ""))
local unpack = table.unpack or unpack

--- "powah:ender_cell_nitro" -> "Ender Cell Nitro"
local function prettify(id)
    local words = tostring(id):gsub("^.-:", ""):gsub("_", " ")
    return (words:gsub("(%a)(%w*)", function(first, rest) return first:upper() .. rest end))
end

local function findBridge()
    return peripheral.find("me_bridge") or peripheral.find("meBridge")
end

--------------------------------------------------------------------------------
-- The watchlist: a file next to this program, changed with commands
--------------------------------------------------------------------------------

local WATCH_PATH = fs.combine(appDir, "statsahoy.watch")

--- A list of { name = id, label = "Iron Ingot", min = 512 or nil, fluid = true or nil }
local function loadWatch()
    if not fs.exists(WATCH_PATH) then return {} end
    local file = fs.open(WATCH_PATH, "r")
    if not file then return {} end
    local list = textutils.unserialize(file.readAll() or "")
    file.close()
    return type(list) == "table" and list or {}
end

local function saveWatch(list)
    local file = fs.open(WATCH_PATH, "w")
    file.write(textutils.serialize(list))
    file.close()
end

--- Everything in the ME network whose name or id has `query` in it. An exact
--- match wins over the rest.
local function searchNetwork(bridge, query)
    local wanted = query:lower()
    local exact, partial = {}, {}
    for _, source in ipairs({ { "getItems", "listItems", false }, { "getFluids", "listFluids", true } }) do
        local method = bridge[source[1]] or bridge[source[2]]
        local ok, list = pcall(method)
        for _, entry in ipairs(ok and type(list) == "table" and list or {}) do
            if type(entry) == "table" and entry.name then
                local label = tostring(entry.displayName or prettify(entry.name)):gsub("^%[(.*)%]$", "%1")
                local found = { name = entry.name, label = label, fluid = source[3] or nil }
                if label:lower() == wanted or entry.name:lower() == wanted then
                    exact[#exact + 1] = found
                elseif label:lower():find(wanted, 1, true) or entry.name:lower():find(wanted, 1, true) then
                    partial[#partial + 1] = found
                end
            end
        end
    end
    return #exact > 0 and exact or partial
end

local function say(color, text)
    if term.isColor() then term.setTextColor(color) end
    print(text)
    term.setTextColor(colors.white)
end

local function watchCommand(args)
    local list = loadWatch()
    local command = args[1]
    local words = { unpack(args, 2) }

    if command == "watch" and #words == 0 then
        if #list == 0 then
            say(colors.lightGray, "Nothing is watched yet. Add something with:")
            say(colors.white, "  " .. programName .. " watch <item> [minimum]")
            return
        end
        for _, entry in ipairs(list) do
            local unit = entry.fluid and " B" or ""
            say(colors.white, entry.label .. (entry.min and ("  min " .. entry.min .. unit) or ""))
            say(colors.gray, "  " .. entry.name)
        end
        return
    end

    local minimum
    if command == "watch" and #words > 1 and tonumber(words[#words]) then
        minimum = tonumber(table.remove(words))
    end
    local query = table.concat(words, " ")

    if command == "unwatch" then
        if query == "" then return say(colors.white, "Usage: " .. programName .. " unwatch <item>") end
        local wanted, hits = query:lower(), {}
        for index, entry in ipairs(list) do
            if entry.name:lower() == wanted or entry.label:lower() == wanted then
                hits = { index }
                break
            elseif entry.name:lower():find(wanted, 1, true) or entry.label:lower():find(wanted, 1, true) then
                hits[#hits + 1] = index
            end
        end
        if #hits == 0 then return say(colors.red, "Nothing on the watchlist matches \"" .. query .. "\".") end
        if #hits > 1 then
            say(colors.yellow, "\"" .. query .. "\" matches more than one:")
            for _, index in ipairs(hits) do say(colors.white, "  " .. list[index].label) end
            return
        end
        local removed = table.remove(list, hits[1])
        saveWatch(list)
        return say(colors.lime, "No longer watching " .. removed.label .. ".")
    end

    -- Work out which item or fluid is meant.
    local bridge = findBridge()
    local found
    if bridge then
        local matches = searchNetwork(bridge, query)
        if #matches > 1 then
            say(colors.yellow, "\"" .. query .. "\" matches " .. #matches .. " things in the network. Which one?")
            for index = 1, math.min(#matches, 8) do
                say(colors.white, "  " .. matches[index].label)
                say(colors.gray, "    " .. matches[index].name)
            end
            if #matches > 8 then say(colors.lightGray, "  ...and " .. (#matches - 8) .. " more") end
            return
        end
        found = matches[1]
    end
    if not found then
        if not query:find(":", 1, true) then
            return say(colors.red, bridge
                and ("Nothing in the network is called \"" .. query
                    .. "\". To watch something that is not stored yet, use its id, like minecraft:iron_ingot.")
                or "No ME bridge found, so give the item's id, like minecraft:iron_ingot.")
        end
        found = { name = query:lower(), label = prettify(query) }
    end

    local entry
    for _, existing in ipairs(list) do
        if existing.name == found.name then entry = existing end
    end
    if not entry then
        entry = { name = found.name }
        list[#list + 1] = entry
    end
    entry.label, entry.fluid, entry.min = found.label, found.fluid, minimum
    saveWatch(list)
    say(colors.lime, "Watching " .. entry.label
        .. (minimum and (", with an alert under " .. minimum .. (entry.fluid and " buckets" or "")) or "") .. ".")
end

local programArgs = { ... }
if programArgs[1] == "watch" or programArgs[1] == "unwatch" then
    watchCommand(programArgs)
    return
elseif programArgs[1] then
    print("Usage:")
    print("  " .. programName .. "                      the dashboard")
    print("  " .. programName .. " watch <item> [min]   watch an item")
    print("  " .. programName .. " watch                show the watchlist")
    print("  " .. programName .. " unwatch <item>       stop watching it")
    return
end

--------------------------------------------------------------------------------
-- Basalt 2.5 (shared with the to-do list if that is installed)
--------------------------------------------------------------------------------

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
    bg = basalt.rgb("#0a0e14"),
    card = basalt.rgb("#141b25"),
    cardTitle = basalt.rgb("#1d2735"),
    track = basalt.rgb("#2a3646"),
    text = basalt.rgb("#e6edf3"),
    muted = basalt.rgb("#7d8da2"),
    accent = basalt.rgb("#4cc2ff"),
    good = basalt.rgb("#4ccb5e"),
    warn = basalt.rgb("#e8b83f"),
    bad = basalt.rgb("#f85149"),
    purple = basalt.rgb("#b99bf8"),
    teal = basalt.rgb("#3dd6c6"),
    orange = basalt.rgb("#f59145"),
}

local UP, DOWN, DOT = "\30", "\31", "\7" -- arrows for a rise or a fall, and a bullet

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
local stats = { -- what the views draw
    loading = true,
    alerts = {},
    power = { stores = {}, ports = 0, resources = {}, others = {} },
    logistics = { list = {}, found = 0 },
}
local slowCache, slowReadAt = {}, -math.huge
local usedSamples = {}   -- item bytes in use, for the "full in" estimate
local smoothUsage, smoothAt = nil, nil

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

--- "chest_2" before "chest_10"
local function byNameThenNumber(a, b)
    local baseA, numberA = a:match("^(.-)(%d*)$")
    local baseB, numberB = b:match("^(.-)(%d*)$")
    if baseA ~= baseB then return baseA < baseB end
    return (tonumber(numberA) or -1) < (tonumber(numberB) or -1)
end

local function ignored(name)
    for _, part in ipairs(IGNORE) do
        if name:find(part, 1, true) then return true end
    end
    return false
end

--- Sorts every connected block into energy stores, reactor ports, and the
--- inventories and tanks ("spots") of the Logistics tab.
local function readStores()
    local stores, ports, spots = {}, {}, {}
    local names = peripheral.getNames()
    table.sort(names, byNameThenNumber)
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
        elseif (has.inventory or has.fluid_storage) and not has.me_bridge and not has.meBridge
            and not ignored(name) then
            spots[#spots + 1] = {
                name = name, id = id,
                inventory = has.inventory, fluids = has.fluid_storage, energy = has.energy_storage,
            }
        end
    end

    -- Tell blocks of the same kind apart: "Energy Cell", "Energy Cell 2"...
    local seen = {}
    for _, store in ipairs(stores) do
        seen[store.label] = (seen[store.label] or 0) + 1
        if seen[store.label] > 1 then store.label = store.label .. " " .. seen[store.label] end
    end

    -- Spots of a kind are told apart by the number in their peripheral name,
    -- which is the one a modem shows when you right-click it.
    local kinds = {}
    for _, spot in ipairs(spots) do kinds[spot.id] = (kinds[spot.id] or 0) + 1 end
    for _, spot in ipairs(spots) do
        spot.label = NAMES[spot.name] or prettify(spot.id)
        if not NAMES[spot.name] and kinds[spot.id] > 1 then
            spot.label = spot.label .. " " .. (spot.name:match("(%d+)$") or "")
        end
    end
    return stores, ports, spots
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

local function readPower(stores, ports, slowDue)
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

--------------------------------------------------------------------------------
-- Reading inventories and tanks (the Logistics tab) and the watchlist
--
-- A "spot" is any connected block that holds items or fluids, other than
-- the reactor's ports. A tank says what is in it, but not how much it can
-- hold, so only inventories get a bar.
--------------------------------------------------------------------------------

local STOCK_WINDOW = STOCK_RATE_MINUTES * 60
local stockReadAt = -math.huge
local endpoints = {}     -- peripheral name -> what was last read from that spot
local displayNames = {}  -- item id -> "Iron Ingot"
local watchItems = {}    -- the watchlist as the cards draw it
local watchState = {}    -- item id -> { count, samples }

local function perHour(samples)
    local perSecond = trend(samples, STOCK_WINDOW, math.min(60, STOCK_WINDOW / 2))
    return perSecond and perSecond * 3600 or nil
end

--- Runs the functions side by side, so that blocks asked in the same game
--- tick also answer in the same one.
local function together(jobs)
    for first = 1, #jobs, 32 do
        parallel.waitForAll(unpack(jobs, first, math.min(#jobs, first + 31)))
    end
end

local function readSpot(spot)
    local device = peripheral.wrap(spot.name)
    if not device then return end
    local e = endpoints[spot.name]
    if not e then
        e = { samples = {}, fluidSamples = {} }
        endpoints[spot.name] = e
    end

    local items
    if spot.inventory and device.list then
        local ok, list = pcall(device.list)
        if ok and type(list) == "table" then
            local byName, count, slots = {}, 0, 0
            items = {}
            for slot, item in pairs(list) do
                if type(item) == "table" and item.name then
                    local amount = tonumber(item.count) or 0
                    local entry = byName[item.name]
                    if not entry then
                        entry = { name = item.name, count = 0, slot = slot }
                        byName[item.name] = entry
                        items[#items + 1] = entry
                    end
                    entry.count = entry.count + amount
                    count = count + amount
                    slots = slots + 1
                end
            end
            table.sort(items, function(a, b)
                if a.count ~= b.count then return a.count > b.count end
                return a.name < b.name
            end)
            -- only the few that get shown are worth asking the name of
            for index = 1, math.min(3, #items) do
                local item = items[index]
                if not displayNames[item.name] then
                    local okDetail, detail = pcall(device.getItemDetail, item.slot)
                    displayNames[item.name] = okDetail and type(detail) == "table" and detail.displayName
                        or prettify(item.name)
                end
            end
            for _, item in ipairs(items) do
                item.label = displayNames[item.name] or prettify(item.name)
            end

            if not e.size then
                local okSize, size = pcall(device.size)
                e.size = okSize and tonumber(size) or nil
            end
            if not e.slotLimit then
                local okLimit, limit = pcall(device.getItemLimit, 1)
                e.slotLimit = okLimit and tonumber(limit) or 64
            end
            e.count, e.slots = count, slots
            e.pct = percent(count, (e.size or 0) * e.slotLimit)
            record(e.samples, count, STOCK_WINDOW + 60)
            e.perHour = perHour(e.samples)
        end
    end

    local tanks = {}
    if spot.fluids and device.tanks then
        local ok, list = pcall(device.tanks)
        if ok and type(list) == "table" then
            local byName, total = {}, 0
            for _, tank in pairs(list) do
                if type(tank) == "table" and tank.name and (tonumber(tank.amount) or 0) > 0 then
                    local entry = byName[tank.name]
                    if not entry then
                        entry = { label = prettify(tank.name), buckets = 0 }
                        byName[tank.name] = entry
                        tanks[#tanks + 1] = entry
                    end
                    entry.buckets = entry.buckets + tank.amount / 1000
                    total = total + tank.amount / 1000
                end
            end
            table.sort(tanks, function(a, b) return a.buckets > b.buckets end)
            e.buckets = total
            record(e.fluidSamples, total, STOCK_WINDOW + 60)
            e.bucketsPerHour = perHour(e.fluidSamples)
        end
    end

    e.items, e.tanks = items, tanks
    e.read = true
end

local function readLogistics(spots, due)
    if due then
        local jobs = {}
        for _, spot in ipairs(spots) do
            jobs[#jobs + 1] = function() pcall(readSpot, spot) end
        end
        together(jobs)
    end

    local list = {}
    for _, spot in ipairs(spots) do
        local e = endpoints[spot.name]
        if e and e.read then
            e.label = spot.label
            local empty = (not e.items or #e.items == 0) and #e.tanks == 0
            -- an energy cell's empty charging slot is not worth a card
            if not (spot.energy and empty) then list[#list + 1] = e end
        end
    end
    return { list = list, found = #spots }
end

--- The watchlist with how much of each item the ME network holds. The file
--- is read again every time, so a "watch" command shows up by itself.
local function readWatch(due, connected)
    if not due then return watchItems end
    local list = loadWatch()
    if connected ~= false then
        local jobs = {}
        for _, entry in ipairs(list) do
            local state = watchState[entry.name] or { samples = {} }
            watchState[entry.name] = state
            local getter = entry.fluid and bridge.getFluid or bridge.getItem
            if getter then
                jobs[#jobs + 1] = function()
                    local ok, found = pcall(getter, { name = entry.name })
                    if not ok then return end
                    local count = 0
                    if type(found) == "table" then
                        count = tonumber(found.count) or tonumber(found.amount) or 0
                    end
                    if entry.fluid then count = count / 1000 end -- buckets
                    state.count = count
                    record(state.samples, count, STOCK_WINDOW + 60)
                    state.perHour = perHour(state.samples)
                end
            end
        end
        together(jobs)
    end

    watchItems = {}
    for _, entry in ipairs(list) do
        local state = watchState[entry.name] or {}
        watchItems[#watchItems + 1] = {
            label = tostring(entry.label or prettify(entry.name)),
            min = tonumber(entry.min),
            fluid = entry.fluid,
            count = state.count,
            perHour = state.perHour,
        }
    end
    return watchItems
end

local function isLow(item)
    return item.min ~= nil and item.count ~= nil and item.count < item.min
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
    local low = {}
    for _, item in ipairs(me and me.watch or {}) do
        if isLow(item) then low[#low + 1] = item.label end
    end
    if #low == 1 then
        alerts[#alerts + 1] = "Low on " .. low[1]
    elseif #low > 1 then
        alerts[#alerts + 1] = #low .. " watched items low"
    end
    return alerts
end

local function readAll()
    local t = os.clock()
    local slowDue = t - slowReadAt >= SLOW_REFRESH_SECONDS
    if slowDue then slowReadAt = t end
    local stockDue = t - stockReadAt >= STOCK_REFRESH_SECONDS
    if stockDue then stockReadAt = t end

    local me = readME(slowDue)
    if me then me.watch = readWatch(stockDue, me.connected) end
    local stores, ports, spots = readStores()
    local power = readPower(stores, ports, slowDue)
    local logistics = readLogistics(spots, stockDue)
    return { me = me, power = power, logistics = logistics, alerts = findAlerts(me, power) }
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
    return { title = "STORAGE", theme = C.accent, right = right, rightColor = rightColor, rows = rows }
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
            color = C.purple,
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
        theme = C.purple,
        right = crafting.busy .. " / " .. crafting.total .. " CPUs busy",
        rightShort = crafting.busy .. "/" .. crafting.total,
        rightColor = allBusy and C.warn or (crafting.busy > 0 and C.purple or C.muted),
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
    local half = math.floor((cardWidth - (cardWidth >= 30 and 5 or 3)) / 2)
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
    return { title = "NETWORK", theme = C.teal, rows = rows }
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
        theme = C.warn,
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
    return { title = "OTHER CELLS", theme = C.warn, rows = rows }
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
            color = pct >= 95 and C.warn or C.orange,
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
        theme = C.orange,
        right = #power.resources > 0 and (countsME and "in ports + ME" or "in ports") or nil,
        rows = rows,
    }
end

--- An arrow and a rate, like "^340/h", for a count that is changing. Nil
--- when it is not, or when there are too few readings to tell.
local function rateText(perHour, unit)
    if not perHour or math.abs(perHour) < 0.5 then return nil end
    return (perHour > 0 and UP or DOWN) .. compact(math.abs(perHour)) .. (unit or "") .. "/h"
end

--- The watchlist: a bar towards its minimum for each item that has one.
local function stockCard(s)
    local watch = s.watch or {}
    local rows, low, minimums = {}, 0, 0
    for _, item in ipairs(watch) do
        local unit = item.fluid and " B" or ""
        local rate = rateText(item.perHour)
        if not item.count then
            rows[#rows + 1] = stat(item.label, "reading..", C.muted)
        elseif item.min then
            minimums = minimums + 1
            local pct = item.min > 0 and math.min(100, item.count / item.min * 100) or 100
            local color = C.good
            if isLow(item) then
                low = low + 1
                color = pct < 50 and C.bad or C.warn
            end
            rows[#rows + 1] = {
                kind = "meter", label = item.label, pct = pct, color = color, wideLabel = true,
                value = (rate and rate:sub(1, 1) or "") .. compact(item.count) .. " / " .. compact(item.min) .. unit,
            }
        else
            rows[#rows + 1] = {
                kind = "text", left = item.label,
                right = (rate and (rate .. "   ") or "") .. compact(item.count) .. unit,
                rightShort = compact(item.count) .. unit,
                leftColor = C.text, rightColor = C.text, keepRight = true,
            }
        end
    end
    if #watch == 0 then
        rows[#rows + 1] = {
            kind = "text", leftColor = C.muted,
            left = "Run: " .. programName .. " watch <item> [min]",
        }
    end

    local right, rightColor
    if low > 0 then
        right, rightColor = low .. " low", C.bad
    elseif minimums > 0 then
        right, rightColor = "stocked", C.good
    end
    return { title = "WATCHLIST", theme = C.orange, right = right, rightColor = rightColor, rows = rows }
end

local function spotRate(e)
    return rateText(e.perHour) or rateText(e.bucketsPerHour, " B")
end

--- One inventory or tank in full: how full, what is in it, how fast it changes.
local function spotCard(e)
    local rows = {}
    if e.items and #e.items > 0 then
        if e.pct then
            rows[#rows + 1] = {
                kind = "meter", label = "Fill", pct = e.pct, color = levelColor(e.pct),
                value = compact(e.count) .. (e.count == 1 and " item" or " items"),
            }
        end
        local shown = #e.items > 3 and 2 or #e.items
        for index = 1, shown do
            rows[#rows + 1] = stat(e.items[index].label, compact(e.items[index].count))
        end
        if #e.items > shown then
            rows[#rows + 1] = { kind = "text", left = "+" .. (#e.items - shown) .. " more kinds", leftColor = C.muted }
        end
    end
    for _, tank in ipairs(e.tanks) do
        rows[#rows + 1] = stat(tank.label, compact(tank.buckets) .. " B", C.accent)
    end
    if #rows == 0 then
        rows[#rows + 1] = {
            kind = "text", left = "Empty", leftColor = C.muted,
            right = e.size and (e.size .. " slots") or nil,
        }
    end

    local right = spotRate(e)
    if not right and (e.perHour or e.bucketsPerHour) then right = "steady" end
    return {
        title = e.label:upper(),
        theme = e.items and C.teal or C.accent,
        right = right,
        rightColor = right == "steady" and C.muted or C.text,
        rows = rows,
    }
end

--- Every inventory and tank as one row each, for when the full cards do
--- not fit on the screen. The inventories are spread over the columns.
local function spotListCards(list, columns)
    local inventories, tanks = {}, {}
    for _, e in ipairs(list) do
        if e.items then
            inventories[#inventories + 1] = {
                kind = "meter", label = e.label, pct = e.pct or 0, color = levelColor(e.pct or 0),
                value = rateText(e.perHour) or (#e.items == 0 and "empty" or compact(e.count)),
                wideLabel = true,
            }
        end
        for _, tank in ipairs(e.tanks) do
            tanks[#tanks + 1] = {
                kind = "text", left = e.label .. ": " .. tank.label,
                right = compact(tank.buckets) .. " B",
                leftColor = C.text, rightColor = C.accent, keepRight = true,
            }
        end
    end

    local cards = {}
    local groups = math.max(1, math.min(columns, #inventories))
    local perGroup = math.ceil(#inventories / groups)
    for first = 1, #inventories, perGroup do
        local last = math.min(#inventories, first + perGroup - 1)
        cards[#cards + 1] = {
            title = "INVENTORIES", theme = C.teal,
            right = groups > 1 and (first .. "-" .. last .. " of " .. #inventories) or nil,
            rows = { unpack(inventories, first, last) },
        }
    end
    if #tanks > 0 then cards[#cards + 1] = { title = "TANKS", theme = C.accent, rows = tanks } end
    return cards
end

--------------------------------------------------------------------------------
-- Tiles: the few numbers of a tab that matter most, shown large along the
-- top of a screen that is tall enough
--
--   { label, value, color, detail, pct, barColor }
--------------------------------------------------------------------------------

local function meTiles(s)
    local me, tiles = s.me, {}
    local items = me.storage.items
    local pct = items and percent(items.used, items.total)
    if pct then
        tiles[#tiles + 1] = {
            label = "ITEM STORAGE", value = math.floor(pct + 0.5) .. "%", color = levelColor(pct),
            detail = compact(items.used) .. " / " .. compact(items.total), pct = pct,
        }
    end
    local crafting = me.crafting
    if crafting.total > 0 then
        tiles[#tiles + 1] = {
            label = "CRAFTING", value = crafting.busy .. " / " .. crafting.total,
            color = crafting.busy > 0 and C.purple or C.text, detail = "CPUs busy",
            pct = crafting.busy / crafting.total * 100, barColor = C.purple,
        }
    end
    if me.usage then
        tiles[#tiles + 1] = { label = "POWER USE", value = fe(me.usage), color = C.teal, detail = ENERGY_UNIT .. "/t" }
    end
    local watch = me.watch or {}
    if #watch > 0 then
        local low = 0
        for _, item in ipairs(watch) do
            if isLow(item) then low = low + 1 end
        end
        tiles[#tiles + 1] = {
            label = "WATCHLIST", value = low > 0 and (low .. " low") or "stocked",
            color = low > 0 and C.bad or C.good, detail = #watch .. " watched",
        }
    end
    return tiles
end

local function powerTiles(s)
    local power, tiles = s.power, {}
    local cell = power.main
    if cell then
        local pct = percent(cell.stored, cell.capacity) or 0
        tiles[#tiles + 1] = {
            label = "STORED", value = math.floor(pct + 0.5) .. "%", color = energyColor(pct),
            detail = fe(cell.stored) .. " " .. ENERGY_UNIT, pct = pct,
        }
        local rate = cell.rate
        local tile = { label = "NET CHANGE", value = "measuring", color = C.muted }
        if rate and math.abs(rate) < math.max(0.5, cell.capacity * 1e-9) then
            tile.value = "steady"
        elseif rate then
            tile.value, tile.color = signed(rate), rate > 0 and C.good or C.bad
            tile.detail = rate > 0 and ("full in " .. duration((cell.capacity - cell.stored) / (rate * 20)))
                or ("empty in " .. duration(cell.stored / (-rate * 20)))
        end
        tiles[#tiles + 1] = tile
    end
    if power.buffer then
        local pct = percent(power.buffer.stored, power.buffer.capacity) or 0
        tiles[#tiles + 1] = {
            label = "REACTOR OUTPUT", value = pct >= 95 and "backed up" or (math.floor(pct + 0.5) .. "%"),
            color = pct >= 95 and C.warn or C.orange, detail = fe(power.buffer.stored) .. " " .. ENERGY_UNIT,
            pct = pct, barColor = pct >= 95 and C.warn or C.orange,
        }
    end
    -- the fuel that runs out first
    local soonest
    for _, resource in ipairs(power.resources) do
        if resource.perHour and resource.perHour <= -0.5 then
            local hours = (resource.count or 0) / -resource.perHour
            if not soonest or hours < soonest.hours then soonest = { hours = hours, label = resource.label } end
        end
    end
    if soonest then
        tiles[#tiles + 1] = {
            label = "FUEL LEFT", value = duration(soonest.hours * 3600), detail = soonest.label,
            color = soonest.hours < 1 and C.bad or (soonest.hours < FUEL_WARN_HOURS and C.warn or C.text),
        }
    end
    return tiles
end

local function logisticsTiles(s)
    local tiles = {}
    local inventories, fillSum, fillCount, held, net = 0, 0, 0, 0, nil
    local fluids, buckets, busiest = 0, 0, nil
    for _, e in ipairs(s.logistics.list) do
        if e.items then
            inventories = inventories + 1
            held = held + (e.count or 0)
            if e.pct then fillSum, fillCount = fillSum + e.pct, fillCount + 1 end
            if e.perHour then net = (net or 0) + e.perHour end
        end
        fluids = fluids + #e.tanks
        buckets = buckets + (#e.tanks > 0 and e.buckets or 0)
        local rate = e.perHour or e.bucketsPerHour
        if rate and math.abs(rate) >= 0.5 and (not busiest or math.abs(rate) > math.abs(busiest.rate)) then
            busiest = { rate = rate, e = e }
        end
    end
    if inventories > 0 then
        local average = fillCount > 0 and fillSum / fillCount or nil
        tiles[#tiles + 1] = {
            label = "INVENTORIES", value = tostring(inventories), color = C.teal, barColor = C.teal,
            detail = average and (math.floor(average + 0.5) .. "% full") or nil, pct = average,
        }
        tiles[#tiles + 1] = {
            label = "ITEMS HELD", value = compact(held), color = C.text,
            detail = rateText(net) or (net and "steady" or nil),
        }
    end
    if fluids > 0 then
        tiles[#tiles + 1] = {
            label = "FLUIDS", value = compact(buckets) .. " B", color = C.accent,
            detail = fluids .. (fluids == 1 and " tank" or " tanks"),
        }
    end
    if busiest then
        tiles[#tiles + 1] = {
            label = "BUSIEST", value = busiest.e.label, color = C.text, detail = spotRate(busiest.e),
        }
    end
    return tiles
end

--------------------------------------------------------------------------------
-- Views (one per display: the terminal, plus every attached monitor)
--------------------------------------------------------------------------------

local MIN_CARD_WIDTH = 26
local MAX_CARD_WIDTH = 56 -- wider than this and a screen gets another column
local TILE_HEIGHT = 3
local BRAND = "STATS AHOY"
local TABS = {
    { id = "me", text = "ME" },
    { id = "logistics", text = "Logistics" },
    { id = "power", text = "Power" },
}
local views = {}
local beat = 0 -- counts the readings, to take turns showing alerts

--- Paints a bar. It is two thirds of a row tall (the top third stays the
--- card's color), so bars on neighbouring rows do not merge into a block.
local function paintBar(buf, x, y, width, pct, color)
    if width <= 0 then return end
    local filled = math.floor(width * math.max(0, math.min(100, pct)) / 100 + 0.5)
    if pct > 0 then filled = math.max(1, filled) end
    if filled > 0 then buf:fill(x, y, filled, 1, "\131", C.card, color) end
    if filled < width then buf:fill(x + filled, y, width - filled, 1, "\131", C.card, C.track) end
end

--- Paints text that ends at column `right`. An arrow in front of it is
--- green when it points up and yellow when it points down.
local function paintRight(buf, right, y, text, color, background)
    if #text == 0 then return end
    local x = right - #text + 1
    local first = text:sub(1, 1)
    if first == UP or first == DOWN then
        buf:blit(x, y, first, first == UP and C.good or C.warn, background)
        if #text > 1 then buf:blit(x + 1, y, text:sub(2), color, background) end
    else
        buf:blit(x, y, text, color, background)
    end
end

--- The empty columns at the sides of a card.
local function padding(width)
    return width >= 30 and 2 or 1
end

local function paintRow(buf, row, y, width, labelWidth)
    local pad = padding(width)
    local left, right = 1 + pad, width - pad
    local inner = right - left + 1

    if row.kind == "meter" then
        local pctText = ("%3d%%"):format(math.floor(row.pct + 0.5))
        local value = row.value
        if row.job then
            -- name on the left, a short bar and the percentage on the right
            local barWidth = inner >= 30 and 10 or 0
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
        if value then paintRight(buf, right, y, value, C.muted, nil) end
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
        paintRight(buf, right, y, rightText, row.rightColor or C.muted, nil)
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
    local view = { tab = START_TAB }
    frame.background = C.bg

    local header = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = C.card })
    local mark = header:addLabel({ x = 2, y = 1, text = function() return "\4" end, foreground = C.accent })
    local brand = header:addLabel({ x = 4, y = 1, text = function() return BRAND end, foreground = C.text })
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
        scrollbarColor = C.bg,
        scrollbarThumbColor = C.track,
    })

    local function addCard(card, x, y, width)
        local height = 1 + #card.rows
        local panel = content:addFrame({ x = x, y = y, width = width, height = height, background = C.card })

        local labelWidth = 0
        for _, row in ipairs(card.rows) do
            if row.kind == "meter" and not row.job then
                labelWidth = math.max(labelWidth, math.min(#row.label, row.wideLabel and 24 or 8))
            end
        end
        labelWidth = math.min(labelWidth, math.floor(width / 2) - 2)

        panel:addCanvas({
            x = 1, y = 1, width = width, height = height,
            draw = function(_, buf)
                local pad = padding(width)
                local room = width - pad - 1 -- from the title to the right edge
                buf:fill(1, 1, width, 1, " ", C.muted, C.cardTitle)
                -- a stripe in the card's own color down the left of the title
                buf:blit(1, 1, "\149", card.theme or C.accent, C.cardTitle)
                local right = card.right
                if right and #card.title + #right + 2 > room then right = card.rightShort end
                if right and #card.title + #right + 2 > room then right = nil end
                buf:blit(1 + pad, 1, fit(card.title, room - (right and #right + 2 or 0)), C.text, C.cardTitle)
                if right then
                    paintRight(buf, width - pad, 1, right, card.rightColor or C.muted, C.cardTitle)
                end
                for index, row in ipairs(card.rows) do
                    paintRow(buf, row, index + 1, width, labelWidth)
                end
            end,
        })
        return height
    end

    local function addTile(tile, x, y, width)
        content:addCanvas({
            x = x, y = y, width = width, height = TILE_HEIGHT,
            draw = function(_, buf)
                local pad = padding(width)
                local inner = width - 2 * pad
                buf:fill(1, 1, width, TILE_HEIGHT, " ", C.text, C.card)
                buf:blit(1 + pad, 1, fit(tile.label, inner), C.muted, C.card)
                local value = fit(tile.value, inner)
                buf:blit(1 + pad, 2, value, tile.color or C.text, C.card)
                if tile.detail and #value + #tile.detail + 2 <= inner then
                    paintRight(buf, width - pad, 2, tile.detail, C.muted, C.card)
                end
                if tile.pct then
                    -- a thin line along the bottom edge: only the lowest third of the row
                    local filled = math.floor(width * math.max(0, math.min(100, tile.pct)) / 100 + 0.5)
                    if filled > 0 then buf:fill(1, 3, filled, 1, "\143", C.card, tile.barColor or tile.color) end
                    if filled < width then buf:fill(1 + filled, 3, width - filled, 1, "\143", C.card, C.track) end
                end
            end,
        })
    end

    local function showMessage(headline, body, headlineColor)
        local y = 2
        for _, message in ipairs({
            { headline, headlineColor or C.bad },
            { body, C.muted },
            { body and "This screen updates by itself.", C.muted },
        }) do
            if message[1] then
                local label = content:addLabel({
                    x = 2, y = y, width = math.max(1, content.width - 3),
                    text = function() return message[1] end, foreground = message[2],
                })
                y = y + label.height + 1
            end
        end
    end

    function view.render()
        local s = stats
        local width = frame.width
        local tab = view.tab or (s.me and "me") or (#s.power.stores > 0 and "power")
            or (#s.logistics.list > 0 and "logistics") or "me"

        -- The header: name, tabs, and how things are on the right.
        local statusText, statusColor = "", C.good
        if #s.alerts > 0 then
            statusText, statusColor = #s.alerts == 1 and "1 alert" or (#s.alerts .. " alerts"), C.bad
        elseif s.loading then
            statusText, statusColor = "starting", C.muted
        elseif s.me and s.me.channels.isBooting then
            statusText, statusColor = "booting", C.warn
        elseif s.me then
            statusText = "online"
        end
        if statusText ~= "" then statusText = DOT .. " " .. statusText end
        if #statusText > width - tabsWidth - 2 then statusText = statusText:sub(1, 1) end
        if #statusText > width - tabsWidth - 1 then statusText = "" end
        status.text = function() return statusText end
        status.foreground = statusColor
        status.x = math.max(1, width - #statusText)

        local showBrand = width - tabsWidth - #statusText >= #BRAND + 8
        mark.visible, brand.visible = showBrand, showBrand
        local tabX = showBrand and (#BRAND + 6) or 1
        for index, button in ipairs(tabButtons) do
            local active = TABS[index].id == tab
            button.x = tabX
            button.background = active and C.accent or C.card
            button.foreground = active and C.bg or C.muted
            tabX = tabX + button.width
        end

        -- A red line under the header while something is wrong. Alerts that
        -- do not fit next to each other take turns.
        if view.banner then
            view.banner:destroy()
            view.banner = nil
        end
        local top = 2
        if #s.alerts > 0 then
            local text = table.concat(s.alerts, "  " .. DOT .. "  ")
            if #text > width - 4 then
                local index = math.floor(beat / 2) % #s.alerts + 1
                text = s.alerts[index] .. "  (" .. index .. "/" .. #s.alerts .. ")"
            end
            text = fit(text, width - 4)
            view.banner = frame:addCanvas({
                x = 1, y = 2, width = width, height = 1,
                draw = function(_, buf)
                    buf:fill(1, 1, width, 1, " ", C.bg, C.bad)
                    buf:blit(2, 1, "!", C.bg, C.bad)
                    buf:blit(4, 1, text, C.bg, C.bad)
                end,
            })
            top = 3
        end
        content.y = top
        content.height = math.max(1, frame.height - top + 1)
        local height = content.height

        local children = content:getChildren()
        for i = #children, 1, -1 do children[i]:destroy() end

        if s.loading then
            return showMessage("Reading your network..", nil, C.muted)
        end
        if tab == "me" and not s.me then
            return showMessage("No ME bridge found.",
                "Install the Applied ComputerCraft mod, then put this computer (or a wired modem) against any powered AE2 block: controller, interface, drive or cable.")
        end
        if tab == "logistics" and #s.logistics.list == 0 then
            return showMessage("No inventories or tanks found.",
                "Put a wired modem on any chest, tank or machine, such as the ends of your Logistics Network routes. Right-click each modem so it turns red, and connect them to this computer with networking cable.")
        end
        if tab == "power" and #s.power.stores == 0 and s.power.ports == 0 then
            return showMessage("No energy cells found.",
                "Put a wired modem on your energy cell (and on the reactor's power and resource ports), right-click each modem so it turns red, and connect them to this computer with networking cable.")
        end

        -- How many columns fit, and how wide each card is.
        local margin = width >= 40 and 1 or 0
        local inner = width - 2 * margin
        local gap = 2
        local columns = math.max(1, math.min(
            math.ceil((inner + gap) / (MAX_CARD_WIDTH + gap)),
            math.floor((inner + gap) / (MIN_CARD_WIDTH + gap))))
        local cardWidth = math.floor((inner - (columns - 1) * gap) / columns)
        local y = 2

        -- The tiles, on a screen with the room for them.
        local tiles = {}
        if frame.height >= 26 and inner >= 25 then
            tiles = (tab == "me" and meTiles(s)) or (tab == "power" and powerTiles(s)) or logisticsTiles(s)
        end
        if #tiles > 0 then
            local tileGap = inner >= 50 and gap or 1
            local perRow = math.max(1, math.min(#tiles, math.floor((inner + tileGap) / (14 + tileGap))))
            perRow = math.ceil(#tiles / math.ceil(#tiles / perRow)) -- 2 + 2 rather than 3 + 1
            for first = 1, #tiles, perRow do
                local count = math.min(perRow, #tiles - first + 1)
                local tileWidth = math.floor((inner - (perRow - 1) * tileGap) / perRow)
                for index = 0, count - 1 do
                    local x = 1 + margin + index * (tileWidth + tileGap)
                    -- the last one of a full row takes the leftover cells
                    local w = index == perRow - 1 and (width - margin - x + 1) or tileWidth
                    addTile(tiles[first + index], x, y, w)
                end
                y = y + TILE_HEIGHT + 1
            end
        end
        local room = height - (y - 1) -- rows left for the cards
        local spacing = 1             -- empty rows between two cards

        --- Each card goes into whichever column is shortest so far.
        local function arrange(cards)
            local columnOf, filled = {}, {}
            for i = 1, columns do filled[i] = 0 end
            for index, card in ipairs(cards) do
                local best = 1
                for i = 2, columns do
                    if filled[i] < filled[best] then best = i end
                end
                columnOf[index] = best
                filled[best] = filled[best] + 1 + #card.rows + spacing
            end
            return columnOf
        end

        local function fits(cards, columnOf)
            local heights = {}
            for index, card in ipairs(cards) do
                local column = columnOf[index]
                heights[column] = (heights[column] or -spacing) + 1 + #card.rows + spacing
                if heights[column] > room then return false end
            end
            return true
        end

        --- On a screen too short for the cards, the empty rows are the
        --- first thing to go.
        local function tighten(cards, columnOf)
            if #tiles == 0 and not fits(cards, columnOf) then
                spacing, y = 0, 1
                room = height
            end
        end

        local cards, columnOf
        if tab == "me" then
            local function build(maxJobs)
                local list = {}
                for _, card in ipairs({
                    storageCard(s.me) or false,
                    craftingCard(s.me, maxJobs) or false,
                    networkCard(s.me, cardWidth) or false,
                    stockCard(s.me),
                }) do
                    if card then list[#list + 1] = card end
                end
                return list
            end
            -- Spare rows go to a longer list of crafting jobs.
            local maxJobs = 3
            cards = build(maxJobs)
            columnOf = arrange(cards)
            tighten(cards, columnOf)
            if fits(cards, columnOf) then
                while maxJobs < #s.me.crafting.jobs and fits(build(maxJobs + 1), columnOf) do
                    maxJobs = maxJobs + 1
                end
                cards = build(maxJobs)
            end
        elseif tab == "logistics" then
            -- A card for each, or one row for each when that is too much.
            cards = {}
            for _, e in ipairs(s.logistics.list) do cards[#cards + 1] = spotCard(e) end
            columnOf = arrange(cards)
            if not fits(cards, columnOf) then
                cards = spotListCards(s.logistics.list, columns)
                columnOf = arrange(cards)
                tighten(cards, columnOf)
            end
        else
            cards = {}
            for _, card in ipairs({ cellCard(s) or false, reactorCard(s) or false, otherCellsCard(s) or false }) do
                if card then cards[#cards + 1] = card end
            end
            columnOf = arrange(cards)
            tighten(cards, columnOf)
        end

        local nextY = {}
        for i = 1, columns do nextY[i] = y end
        for index, card in ipairs(cards) do
            local column = columnOf[index]
            local x = 1 + margin + (column - 1) * (cardWidth + gap)
            -- the last column takes the leftover cells
            local w = column == columns and (width - margin - x + 1) or cardWidth
            nextY[column] = nextY[column] + addCard(card, x, nextY[column], w) + spacing
        end
    end

    function view.layout()
        header.width = frame.width
        content.width = frame.width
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
        beat = beat + 1
        if ALERT_REDSTONE_SIDE then
            redstone.setOutput(ALERT_REDSTONE_SIDE, #stats.alerts > 0)
        end
        renderAll()
        sleep(REFRESH_SECONDS)
    end
end)

basalt.run()

if ALERT_REDSTONE_SIDE then redstone.setOutput(ALERT_REDSTONE_SIDE, false) end
