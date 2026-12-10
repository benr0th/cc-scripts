-- To-do list for CC: Tweaked, built on Basalt 2.5.
-- Shares the list with other computers over rednet and/or a GitHub gist.
--
--   Type + Enter      add a task              Click [ ]     mark done / not done
--   Click a task      edit it                 Click x       delete (Undo in footer)
--   F1                cancel edit / clear     Up/Down/PgUp/PgDn/wheel   scroll
--   F5                sync now
--
-- Attached monitors mirror the list and can be tapped to tick tasks off.

local POLL_SECONDS = 30  -- how often to re-send over rednet and check the gist
local RETRY_SECONDS = 15 -- how soon to retry after a failed gist sync
local UNDO_SECONDS = 10  -- how long the Undo button stays available
local BASALT_INSTALLER = "https://basalt.madefor.cc/2.5/install.lua"

local appDir = fs.getDir(shell.getRunningProgram())
package.path = (appDir == "" and "/" or "/" .. appDir .. "/") .. "?.lua;" .. package.path

local store = require("saveUtils")
local gist = require("gistUtils")
local net = require("rednetUtils")

--------------------------------------------------------------------------------
-- Basalt 2.5 (installed next to this program as basalt25.lua, so an old
-- basalt.lua from Basalt 1 can stay where it is)
--------------------------------------------------------------------------------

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
-- State
--------------------------------------------------------------------------------

-- `tasks` holds every record, including deleted ones (see saveUtils.lua).
-- The table itself is never replaced, only changed in place.
local tasks, dirty = store.load() -- dirty: changes the gist has not seen
local version = 0                 -- bumped whenever `tasks` changes outside a gist sync
local editing = nil               -- the task currently being edited, if any
local undo = nil                  -- tasks removed by the last delete / clear
local undoToken = 0
local syncState = "local"         -- gist: local (not set up) | syncing | synced | offline
local syncDetail = nil            -- why the last gist sync failed
local peers = {}                  -- rednet: computer ID -> os.clock() last heard from
local views = {}
local termView

local SYNC_LABELS = {
    syncing = { "syncing...", colors.yellow },
    synced = { "synced", colors.lime },
    offline = { "offline", colors.red },
}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function countTasks()
    local open, done = 0, 0
    for _, task in ipairs(tasks) do
        if not task.deleted then
            if task.done then done = done + 1 else open = open + 1 end
        end
    end
    return open, done
end

local function peerCount()
    local count, cutoff = 0, os.clock() - POLL_SECONDS * 2.5
    for _, heard in pairs(peers) do
        if heard >= cutoff then count = count + 1 end
    end
    return count
end

--- Text and color for the sync indicator in the header.
local function syncLabel()
    if syncState ~= "local" then
        local label = SYNC_LABELS[syncState]
        return label[1], label[2]
    end
    if net.isOpen() then
        local count = peerCount()
        if count == 0 then return "no peers", colors.lightGray end
        return count == 1 and "1 peer" or (count .. " peers"), colors.lime
    end
    return "local only", colors.lightGray
end

local function refreshAll()
    for _, view in ipairs(views) do view.refresh() end
end

local function refreshChrome()
    for _, view in ipairs(views) do view.updateChrome() end
end

local function setSync(state, detail)
    syncState, syncDetail = state, detail
    refreshChrome()
end

local function setUndo(removed)
    undo = removed
    undoToken = undoToken + 1
    if not removed then return end
    local token = undoToken
    basalt.schedule(function()
        sleep(UNDO_SECONDS)
        if undoToken == token then
            undo = nil
            refreshChrome()
        end
    end)
end

--- Saves a local change, redraws and tells the other computers.
local function commit(removed)
    version = version + 1
    dirty = true
    store.save(tasks, true)
    setUndo(removed)
    refreshAll()
    net.broadcast(tasks)
    os.queueEvent("todo_sync")
end

--- Merges tasks received from the gist or another computer into ours.
--- Returns whether ours changed, and whether the sender is missing something.
local function mergeRemote(remote, fromGist)
    local changed, remoteBehind = store.merge(tasks, remote)
    if changed then
        -- Keep whatever is in the input; it just is not an edit any more.
        if editing and editing.deleted then editing = nil end
        setUndo(nil)
        if not fromGist then
            version = version + 1
            dirty = true
        end
        store.save(tasks, dirty)
        refreshAll()
        if fromGist then
            net.broadcast(tasks)
        else
            os.queueEvent("todo_sync")
        end
    end
    return changed, remoteBehind
end

--------------------------------------------------------------------------------
-- Actions
--------------------------------------------------------------------------------

local function stopEditing()
    editing = nil
    if termView then termView.setInput("") end
end

local function startEditing(task)
    editing = task
    termView.setInput(task.text)
    refreshAll()
end

local function submitInput(text)
    text = trim(text)
    if editing then
        local task = editing
        stopEditing()
        if text ~= "" and text ~= task.text then
            task.text = text
            task.mod = store.now()
            commit()
        else
            refreshAll()
        end
    elseif text ~= "" then
        termView.setInput("")
        tasks[#tasks + 1] = store.newTask(text)
        store.sort(tasks)
        commit()
        for _, view in ipairs(views) do view.scrollToTop() end
    end
end

local function toggleTask(task)
    task.done = not task.done
    task.mod = store.now()
    commit()
end

local function deleteTask(task)
    task.deleted = true
    task.mod = store.now()
    if editing == task then stopEditing() end
    commit({ task })
end

local function clearDone()
    local removed, now = {}, store.now()
    for _, task in ipairs(tasks) do
        if task.done and not task.deleted then
            task.deleted = true
            task.mod = now
            removed[#removed + 1] = task
        end
    end
    if #removed == 0 then return end
    if editing and editing.deleted then stopEditing() end
    commit(removed)
end

local function undoLast()
    if not undo then return end
    local now = store.now()
    for _, task in ipairs(undo) do
        task.deleted = nil
        task.mod = now
    end
    commit()
end

--------------------------------------------------------------------------------
-- Views (one per display: the terminal, plus every attached monitor)
--------------------------------------------------------------------------------

local function buildView(frame, isTerminal)
    local view = {}
    frame.background = colors.black

    local header = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = colors.gray })
    local title = header:addLabel({ x = 2, y = 1, text = "To-Do", foreground = colors.white })
    local status = header:addLabel({ x = 1, y = 1, text = "", foreground = colors.lightGray })

    local inputRow, prompt, input
    if isTerminal then
        inputRow = frame:addFrame({ x = 1, y = 2, width = 1, height = 1, background = colors.gray })
        prompt = inputRow:addLabel({ x = 2, y = 1, text = "+", foreground = colors.lime })
        input = inputRow:addInput({
            x = 4,
            y = 1,
            width = 1,
            placeholder = "Add a task...",
            placeholderColor = colors.lightGray,
            background = colors.gray,
            foreground = colors.white,
        })
    end
    local listTop = isTerminal and 3 or 2

    local list = frame:addFrame({
        x = 1,
        y = listTop,
        width = 1,
        height = 1,
        background = colors.black,
        scrollable = true,
        scrollXEnabled = false,
        scrollStep = 2,
    })

    local footer = frame:addFrame({ x = 1, y = 1, width = 1, height = 1, background = colors.gray })
    local action = footer:addButton({
        x = 2, y = 1, width = 1, height = 1, text = "", background = false, visible = false,
    })
    local hint = footer:addLabel({ x = 1, y = 1, text = "", foreground = colors.lightGray })

    action:onClick(function()
        if undo then undoLast() else clearDone() end
    end)

    -- Monitors have no scroll wheel, so they get arrow buttons instead.
    local upButton, downButton
    if not isTerminal then
        upButton = footer:addButton({
            x = 1, y = 1, width = 3, height = 1, text = "\30", background = false,
        }):onClick(function() list:scrollBy(0, -math.max(1, list.height - 1)) end)
        downButton = footer:addButton({
            x = 1, y = 1, width = 3, height = 1, text = "\31", background = false,
        }):onClick(function() list:scrollBy(0, math.max(1, list.height - 1)) end)
    end

    function view.updateChrome()
        local width = frame.width
        local open, done = countTasks()

        local statusText, statusColor = syncLabel()
        status.text = statusText
        status.foreground = statusColor
        status.x = math.max(1, width - #statusText)

        local room = width - #statusText - 3
        title.text = ""
        for _, candidate in ipairs({
            ("To-Do  %d open, %d done"):format(open, done),
            ("To-Do  %d open"):format(open),
            ("%d open"):format(open),
        }) do
            if #candidate <= room then
                title.text = candidate
                break
            end
        end

        local actionText
        if undo then
            actionText = "Undo"
            action.foreground = colors.yellow
        elseif done > 0 then
            -- monitors keep 7 cells on the right for the scroll arrows
            local actionRoom = width - 2 - (isTerminal and 0 or 7)
            actionText = ("Clear done (%d)"):format(done)
            if #actionText > actionRoom then actionText = ("Clear (%d)"):format(done) end
            if #actionText > actionRoom then actionText = "Clear" end
            action.foreground = colors.white
        end
        action.visible = actionText ~= nil
        if actionText then
            action.text = actionText
            action.width = #actionText
        end

        local hintText = ""
        hint.foreground = colors.lightGray
        if isTerminal then
            if editing then
                hintText = "Enter save, F1 cancel"
            elseif syncState == "offline" and syncDetail then
                hintText = tostring(syncDetail)
                hint.foreground = colors.orange
            end
            local hintRoom = math.max(0, width - (actionText and #actionText + 2 or 0) - 2)
            if editing and #hintText > hintRoom then hintText = "F1 cancel" end
            if editing and #hintText > hintRoom then hintText = "" end
            hintText = hintText:sub(1, hintRoom)
        end
        hint.text = hintText
        hint.x = math.max(1, width - #hintText)
        hint.visible = hintText ~= ""

        if input then
            prompt.text = editing and "\16" or "+"
            prompt.foreground = editing and colors.yellow or colors.lime
            input.placeholder = editing and "Edit task (empty cancels)" or "Add a task..."
        end
    end

    function view.refresh()
        local children = list:getChildren()
        for i = #children, 1, -1 do children[i]:destroy() end

        local listWidth = list.width
        local textWidth = math.max(1, listWidth - 7)

        -- Open tasks first, finished ones underneath.
        local ordered = {}
        for _, task in ipairs(tasks) do
            if not task.deleted and not task.done then ordered[#ordered + 1] = task end
        end
        for _, task in ipairs(tasks) do
            if not task.deleted and task.done then ordered[#ordered + 1] = task end
        end

        if #ordered == 0 then
            local message = isTerminal and "Nothing to do. Type a task above."
                or "Nothing to do."
            list:addLabel({
                x = 2, y = 2, width = math.max(1, listWidth - 2),
                text = message, foreground = colors.gray,
            })
        end

        local y = 1
        for _, task in ipairs(ordered) do
            local color = task.done and colors.gray or colors.white
            if task == editing then color = colors.yellow end

            list:addCheckbox({
                x = 1, y = y, width = 3, height = 1,
                checked = task.done,
                foreground = task.done and colors.gray or colors.lightGray,
            }):onChange(function() toggleTask(task) end)

            -- A function keeps Basalt from reading "{...}" in a task as an
            -- expression. A label with a width of its own word-wraps.
            local label = list:addLabel({
                x = 5, y = y, width = textWidth,
                text = function() return task.text end,
                foreground = color,
            }):onClick(function() startEditing(task) end)

            list:addLabel({
                x = math.max(1, listWidth - 1), y = y,
                text = "\215", foreground = colors.red,
            }):onClick(function() deleteTask(task) end)

            y = y + math.max(1, label.height)
        end

        view.updateChrome()
    end

    function view.layout()
        local width, height = frame.width, frame.height
        header.width = width
        if inputRow then
            inputRow.width = width
            input.width = math.max(1, width - 4)
        end
        list.width = width
        list.height = math.max(1, height - listTop)
        footer.y = math.max(listTop + 1, height)
        footer.width = width
        if upButton then
            upButton.x = math.max(1, width - 6)
            downButton.x = math.max(1, width - 3)
        end
        view.refresh()
    end

    function view.scrollToTop()
        list:scrollTo(0, 0)
    end

    if isTerminal then
        function view.setInput(text)
            input.text = text
            input:handleKey("key", keys["end"]) -- cursor to the end of the text
            input:focus()
        end

        function view.focusInput()
            input:focus()
        end

        input:onEnter(function(_, text) submitInput(text) end)
        input:onKey(function(_, key)
            if key == keys.f1 then
                if editing then
                    stopEditing()
                    refreshAll()
                else
                    view.setInput("")
                end
            elseif key == keys.up then
                list:scrollBy(0, -1)
            elseif key == keys.down then
                list:scrollBy(0, 1)
            elseif key == keys.pageUp then
                list:scrollBy(0, -math.max(1, list.height - 1))
            elseif key == keys.pageDown then
                list:scrollBy(0, math.max(1, list.height - 1))
            elseif key == keys.f5 then
                net.broadcast(tasks)
                os.queueEvent("todo_sync")
            elseif key == keys.numPadEnter then
                submitInput(input.text)
            end
        end)
    end

    view.layout()
    return view
end

--------------------------------------------------------------------------------
-- Gist sync (only when a GitHub token is configured)
--------------------------------------------------------------------------------

local function markSynced(sentVersion)
    if version ~= sentVersion then return end -- changed again while uploading
    dirty = false
    store.save(tasks, false)
end

local function runGistSync()
    if not gist.getToken() then return setSync("local") end
    if not http then return setSync("offline", "HTTP API is disabled") end

    while true do
        setSync("syncing")
        local gistID = gist.getGistID()
        local sentVersion
        if not gistID then
            sentVersion = version
            local id, err = gist.create(store.encode(tasks))
            if not id then return setSync("offline", err) end
        else
            -- Always merge what is in the gist before uploading, so another
            -- computer's changes are never overwritten.
            local content, err = gist.download(gistID)
            if not content then return setSync("offline", err) end
            local remote = store.decode(content)
            local gistBehind = true
            if remote then _, gistBehind = mergeRemote(remote, true) end
            sentVersion = version
            if gistBehind then
                local ok, updateErr = gist.update(gistID, store.encode(tasks))
                if not ok then return setSync("offline", updateErr) end
            end
        end
        markSynced(sentVersion)
        if not dirty then return setSync("synced") end
    end
end

local function gistWorker()
    local timer = os.startTimer(0)
    while true do
        local event, id = os.pullEvent()
        if event == "todo_sync" or (event == "timer" and id == timer) then
            local ok, err = pcall(runGistSync)
            if not ok then setSync("offline", tostring(err)) end
            os.cancelTimer(timer)
            timer = os.startTimer(syncState == "offline" and RETRY_SECONDS or POLL_SECONDS)
        end
    end
end

--------------------------------------------------------------------------------
-- Rednet sync (whenever a modem is attached)
--------------------------------------------------------------------------------

local function rednetWorker()
    net.open()
    net.broadcast(tasks)
    refreshChrome()
    local timer = os.startTimer(POLL_SECONDS)
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "rednet_message" and c == net.PROTOCOL
            and a ~= os.getComputerID() then
            local remote = net.parse(b)
            if remote then
                peers[a] = os.clock()
                local _, senderBehind = mergeRemote(remote, false)
                if senderBehind then net.send(a, tasks) end
                refreshChrome()
            end
        elseif event == "timer" and a == timer then
            -- Re-sending regularly catches computers that were out of range
            -- or switched off when a change was made.
            net.broadcast(tasks)
            timer = os.startTimer(POLL_SECONDS)
            refreshChrome()
        elseif event == "peripheral" or event == "peripheral_detach" then
            net.open() -- a modem may have been attached
            net.broadcast(tasks)
            refreshChrome()
        end
    end
end

--------------------------------------------------------------------------------
-- Start
--------------------------------------------------------------------------------

net.open()

-- The terminal frame is created first: Basalt sends the keyboard to it.
termView = buildView(basalt.getMainFrame(), true)
views[#views + 1] = termView

for _, monitor in ipairs({ peripheral.find("monitor") }) do
    views[#views + 1] = buildView(basalt.createFrame(monitor), false)
end

termView.focusInput()

basalt.schedule(function()
    while true do
        local event = os.pullEvent()
        if event == "term_resize" or event == "monitor_resize" then
            for _, view in ipairs(views) do view.layout() end
        elseif event == "mouse_click" or event == "mouse_up"
            or event == "monitor_touch" then
            -- The input is the only thing that takes typing: keep it focused.
            termView.focusInput()
        end
    end
end)

basalt.schedule(gistWorker)
basalt.schedule(rednetWorker)

basalt.run()
