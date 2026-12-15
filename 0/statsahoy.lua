-- Stats Ahoy: a live dashboard for an Applied Energistics 2 network.
--
-- Shows storage, energy, channels, crafting CPUs and running jobs on the
-- computer's screen and on every attached monitor.
--
-- Needs an "me_bridge" peripheral. On Minecraft 26.1.2 that comes from the
-- Applied ComputerCraft mod (https://github.com/danielbowne/applied-computercraft):
-- put this computer, or a wired modem, against any AE2 block of the network
-- (controller, interface, drive, cable...). Advanced Peripherals' ME Bridge
-- block also works for the stats both mods share.

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

local REFRESH_SECONDS = 2      -- how often the fast stats are read
local SLOW_REFRESH_SECONDS = 15 -- devices and pattern slots (heavier to read)
local ENERGY_UNIT = "FE"       -- "FE" or "AE" (1 AE = 2 FE)
local STORAGE_WARN = 75        -- storage % that turns the bar yellow
local STORAGE_CRIT = 90        -- storage % that turns it red and raises an alert
local ENERGY_WARN = 25         -- stored energy % that turns the bar yellow
local ENERGY_CRIT = 10         -- stored energy % that turns it red and raises an alert
local ALERT_REDSTONE_SIDE = nil -- e.g. "back": emit redstone while there is an alert
local MONITOR_TEXT_SCALE = nil -- e.g. 0.5: set on every monitor; nil leaves them alone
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

--------------------------------------------------------------------------------
-- Formatting
--------------------------------------------------------------------------------

local function commas(n)
    local s = tostring(math.floor(n + 0.5))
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
    if seconds < 60 then return seconds .. "s" end
    if seconds < 3600 then return math.floor(seconds / 60) .. "m " .. (seconds % 60) .. "s" end
    if seconds < 86400 then
        return math.floor(seconds / 3600) .. "h " .. math.floor(seconds % 3600 / 60) .. "m"
    end
    return math.floor(seconds / 86400) .. "d " .. math.floor(seconds % 86400 / 3600) .. "h"
end

local function percent(used, total)
    if not used or not total or total <= 0 then return nil end
    return math.max(0, math.min(100, used / total * 100))
end

local energyFactor = ENERGY_UNIT == "FE" and 2 or 1
local function energy(ae)
    return compact((tonumber(ae) or 0) * energyFactor)
end

--------------------------------------------------------------------------------
-- Reading the network
--------------------------------------------------------------------------------

local bridge = nil
local stats = { missing = true } -- what the views draw
local slowCache, slowReadAt = {}, -math.huge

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
        stored = call("getStoredEnergy", "getEnergyStorage"),
        capacity = call("getEnergyCapacity", "getMaxEnergyStorage"),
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
            cpu = type(task.cpu) == "table" and tostring(task.cpu.name or "") or "",
        }
    end

    local busy = 0
    for _, cpu in ipairs(cpus) do
        if cpu.isBusy then busy = busy + 1 end
    end
    return { total = #cpus, busy = busy, jobs = jobs }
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
    }
    return slowCache
end

local function findAlerts(s)
    local alerts = {}
    local controller = s.channels.controllerState
    if s.connected == false then
        alerts[#alerts + 1] = "Network offline"
    elseif controller == "CONTROLLER_CONFLICT" then
        alerts[#alerts + 1] = "Controller conflict"
    end
    if s.energy.powered == false then alerts[#alerts + 1] = "No power" end

    for _, entry in ipairs({ { "items", "Item" }, { "fluids", "Fluid" } }) do
        local storage = s.storage[entry[1]]
        local pct = storage and percent(storage.used, storage.total)
        if pct and pct >= STORAGE_CRIT then
            alerts[#alerts + 1] = entry[2] .. " storage " .. math.floor(pct) .. "% full"
        end
    end

    local energyPct = percent(s.energy.stored, s.energy.capacity)
    if energyPct and energyPct <= ENERGY_CRIT and s.energy.powered ~= false then
        alerts[#alerts + 1] = "Energy low"
    end
    return alerts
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
    s.devices, s.patterns = slow.devices, slow.patterns
    s.alerts = findAlerts(s)
    return s
end

--------------------------------------------------------------------------------
-- Views (one per display: the terminal, plus every attached monitor)
--------------------------------------------------------------------------------

local views = {}

local function barColor(pct, warn, crit, lowIsBad)
    if lowIsBad then
        if pct <= crit then return colors.red end
        if pct <= warn then return colors.yellow end
    else
        if pct >= crit then return colors.red end
        if pct >= warn then return colors.yellow end
    end
    return colors.lime
end

local function buildView(frame)
    local view = {}
    frame.background = colors.black

    local header = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = colors.gray })
    local title = header:addLabel({ x = 2, y = 1, text = "ME Network", foreground = colors.white })
    local status = header:addLabel({ x = 1, y = 1, text = "", foreground = colors.lightGray })

    local content = frame:addFrame({
        x = 1, y = 2, width = 1, height = 1,
        background = colors.black,
        scrollable = true,
        scrollXEnabled = false,
        scrollStep = 2,
    })

    -- Text goes through a function so Basalt never reads a "{...}" item name
    -- as an expression.
    local function text(x, y, str, color)
        return content:addLabel({
            x = x, y = y,
            text = function() return str end,
            foreground = color or colors.white,
        })
    end

    function view.render()
        local s = stats
        local width = frame.width

        -- header
        local statusText, statusColor = "online", colors.lime
        if s.missing then
            statusText, statusColor = "no bridge", colors.red
        elseif #s.alerts > 0 then
            statusText, statusColor = s.alerts[1], colors.red
            if #s.alerts > 1 then statusText = statusText .. " +" .. (#s.alerts - 1) end
        elseif s.channels.isBooting then
            statusText, statusColor = "booting", colors.yellow
        end
        statusText = statusText:sub(1, math.max(1, width - 2))
        status.text = statusText
        status.foreground = statusColor
        status.x = math.max(1, width - #statusText)
        title.visible = #statusText + 13 <= width

        local children = content:getChildren()
        for i = #children, 1, -1 do children[i]:destroy() end

        -- one column on the right is kept free for the scrollbar
        local left, right = 2, math.max(3, content.width - 2)
        local inner = right - left + 1
        local y = 1

        local function fit(str, room)
            str = tostring(str)
            if #str <= room then return str end
            if room <= 2 then return str:sub(1, math.max(0, room)) end
            return str:sub(1, room - 2) .. ".."
        end

        --- A line with text on the left and text on the right. When both do
        --- not fit, the shorter form of the right text is tried, and after
        --- that the right text moves to a line of its own.
        local function line(leftText, rightText, leftColor, rightColor, rightShort)
            leftText = tostring(leftText)
            rightColor = rightColor or colors.lightGray
            if rightText and #leftText + 1 + #rightText > inner and rightShort then
                rightText = rightShort
            end
            if not rightText or rightText == "" then
                text(left, y, fit(leftText, inner), leftColor)
            elseif #leftText + 1 + #rightText <= inner then
                text(left, y, leftText, leftColor)
                text(right - #rightText + 1, y, rightText, rightColor)
            else
                text(left, y, fit(leftText, inner), leftColor)
                y = y + 1
                text(left, y, fit(rightText, inner), rightColor)
            end
            y = y + 1
        end

        local function bar(pct, color)
            content:addProgressBar({
                x = left, y = y, width = inner, height = 1,
                progress = pct, barColor = color, background = colors.gray,
            })
            y = y + 1
        end

        local function section(name, rightText, rightColor)
            if y > 1 then y = y + 1 end
            line(name, rightText, colors.lightBlue, rightColor)
        end

        if s.missing then
            y = 2
            for _, message in ipairs({
                { "No ME bridge found.", colors.red },
                { "", nil },
                { "Install the Applied ComputerCraft mod, then put", colors.lightGray },
                { "this computer (or a wired modem) against any", colors.lightGray },
                { "powered AE2 block: controller, interface, drive", colors.lightGray },
                { "or cable. This screen updates by itself.", colors.lightGray },
            }) do
                if message[1] ~= "" then
                    local wrapped = content:addLabel({
                        x = left, y = y, width = inner,
                        text = message[1], foreground = message[2],
                    })
                    y = y + wrapped.height
                else
                    y = y + 1
                end
            end
            return
        end

        -- Storage
        local anyStorage = false
        for _, entry in ipairs({ { "items", "Items" }, { "fluids", "Fluids" } }) do
            local storage = s.storage[entry[1]]
            local pct = storage and percent(storage.used, storage.total)
            if pct then
                if not anyStorage then section("STORAGE") end
                anyStorage = true
                line(("%s  %.1f%%"):format(entry[2], pct),
                    compact(storage.used) .. " / " .. compact(storage.total) .. " bytes",
                    nil, nil, compact(storage.used) .. " / " .. compact(storage.total))
                bar(pct, barColor(pct, STORAGE_WARN, STORAGE_CRIT, false))
            end
        end
        if type(s.storage.other) == "table" then
            for keyType, storage in pairs(s.storage.other) do
                local pct = type(storage) == "table" and percent(storage.used, storage.total)
                if pct then
                    if not anyStorage then section("STORAGE") end
                    anyStorage = true
                    line(("%s  %.1f%%"):format(tostring(keyType), pct),
                        compact(storage.used) .. " / " .. compact(storage.total) .. " bytes",
                    nil, nil, compact(storage.used) .. " / " .. compact(storage.total))
                    bar(pct, barColor(pct, STORAGE_WARN, STORAGE_CRIT, false))
                end
            end
        end

        -- Energy
        local e = s.energy
        if e.stored or e.usage then
            section("ENERGY", e.powered == false and "unpowered" or nil, colors.red)
            local pct = percent(e.stored, e.capacity)
            if pct then
                line(("Stored  %.1f%%"):format(pct),
                    energy(e.stored) .. " / " .. energy(e.capacity) .. " " .. ENERGY_UNIT,
                    nil, nil, energy(e.stored) .. " / " .. energy(e.capacity))
                bar(pct, barColor(pct, ENERGY_WARN, ENERGY_CRIT, true))
            end
            if e.usage then
                local rate = "Usage " .. energy(e.usage) .. " " .. ENERGY_UNIT .. "/t"
                local inputText = e.input and ("Input " .. energy(e.input) .. " " .. ENERGY_UNIT .. "/t") or nil
                line(rate, inputText, colors.white, colors.white)
            end
            if e.usage and e.input and e.stored and e.capacity then
                local net = e.input - e.usage -- AE per tick
                if net < -0.01 and e.stored > 0 then
                    line("Empty in " .. duration(e.stored / -net / 20), nil, colors.orange)
                elseif net > 0.01 and e.stored < e.capacity * 0.999 then
                    line("Full in " .. duration((e.capacity - e.stored) / net / 20), nil, colors.lightGray)
                end
            end
        end

        -- Channels
        local c = s.channels
        if c.usedChannels or c.controllerState then
            local controller = ({
                CONTROLLER_ONLINE = { "controller online", colors.lightGray },
                NO_CONTROLLER = { "no controller", colors.lightGray },
                CONTROLLER_CONFLICT = { "controller conflict", colors.red },
            })[c.controllerState] or {}
            section("CHANNELS", controller[1], controller[2])
            local mode = c.channelMode and tostring(c.channelMode):lower() or nil
            if mode == "infinite" then
                line("Unlimited (infinite channel mode)")
            else
                line((c.usedChannels and commas(c.usedChannels) or "?") .. " in use",
                    mode and mode ~= "default" and ("mode " .. mode) or nil)
            end
        end

        -- Crafting
        local crafting = s.crafting
        if crafting.total > 0 then
            section("CRAFTING", crafting.busy .. " / " .. crafting.total .. " CPUs busy",
                crafting.busy == crafting.total and colors.yellow or colors.lightGray)
            bar(crafting.busy / crafting.total * 100,
                crafting.busy == crafting.total and colors.yellow or colors.lime)
            if #crafting.jobs == 0 then
                line("Idle", nil, colors.gray)
            end
            for _, job in ipairs(crafting.jobs) do
                local what = (job.quantity and (compact(job.quantity) .. "x ") or "") .. job.name
                local done = job.completion and ("%d%%"):format(job.completion * 100) or ""
                if inner >= 34 then
                    -- name, CPU, a small progress bar and the percentage
                    local barWidth = 8
                    local tail = barWidth + 5
                    local cpuText = job.cpu ~= "" and fit(job.cpu, 10) or ""
                    local nameRoom = inner - tail - (#cpuText > 0 and #cpuText + 1 or 0) - 1
                    text(left, y, fit(what, nameRoom), colors.white)
                    if #cpuText > 0 then
                        text(left + nameRoom + 1, y, cpuText, colors.gray)
                    end
                    content:addProgressBar({
                        x = right - tail + 1, y = y, width = barWidth, height = 1,
                        progress = (job.completion or 0) * 100,
                        barColor = colors.cyan, background = colors.gray,
                    })
                    text(right - #done + 1, y, done, colors.lightGray)
                    y = y + 1
                else
                    -- shorten the name so the percentage stays on the same line
                    line(fit(what, inner - #done - 1), done, colors.white, colors.cyan)
                end
            end
        end

        -- Network
        if s.devices or s.patterns then
            section("NETWORK")
            if s.devices then
                line(commas(s.devices.totalNodes or 0) .. " nodes",
                    s.devices.totalIdlePower
                    and ("idle " .. energy(s.devices.totalIdlePower) .. " " .. ENERGY_UNIT .. "/t") or nil,
                    colors.white, colors.white)
            end
            if s.patterns and (tonumber(s.patterns.total) or 0) > 0 then
                local slots = commas(s.patterns.used) .. " / " .. commas(s.patterns.total)
                line("Pattern slots", slots .. " used", colors.white, colors.white, slots)
            end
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
