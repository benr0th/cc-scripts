-- Task records, local storage and merging.
--
-- Tasks are cached on disk so the list opens instantly, works offline and
-- survives a reboot with unsynced changes. The same serialised text is what
-- gets stored in the gist and sent over rednet.
--
-- A task record is:
--   id       unique string
--   text     string
--   done     boolean
--   created  time the task was added (ms, os.epoch("utc")); newest sorts first
--   mod      time of the last change (ms); the newer copy wins when merging
--   deleted  true for a deleted task. Deleted tasks are kept for a while so
--            the deletion reaches computers that were away at the time.
--
-- Older versions stored a plain list of strings, or { text, done } tables.
-- Those get IDs derived from their text, so every computer converting the
-- same old list ends up with the same IDs.

local saveUtils = {}

-- require() passes the module name and the path it was loaded from.
local _, modulePath = ...
local appDir = type(modulePath) == "string" and fs.getDir(modulePath) or "todolist"
local tasksFile = fs.combine(appDir, "tasks.txt")

local TOMBSTONE_MS = 30 * 24 * 60 * 60 * 1000 -- forget deletions after 30 days

local idCounter = 0

function saveUtils.now()
    return os.epoch("utc")
end

--- Creates a new task record.
function saveUtils.newTask(text)
    idCounter = idCounter + 1
    local now = saveUtils.now()
    return {
        -- %.0f: the timestamp is too large for %d on some Lua builds
        id = ("%d-%.0f-%d-%d"):format(os.getComputerID(), now, idCounter, math.random(0, 99999)),
        text = text,
        done = false,
        created = now,
        mod = now,
    }
end

--- Newest first; the ID breaks ties so every computer agrees on the order.
function saveUtils.sort(tasks)
    table.sort(tasks, function(a, b)
        if a.created ~= b.created then return a.created > b.created end
        return a.id < b.id
    end)
    return tasks
end

--- Turns whatever was stored or received into a clean, sorted record list.
function saveUtils.normalize(data)
    local tasks = {}
    if type(data) ~= "table" then return tasks end
    if type(data.tasks) == "table" then data = data.tasks end

    local seen, legacyCount = {}, {}
    local expired = saveUtils.now() - TOMBSTONE_MS

    for index, entry in ipairs(data) do
        if type(entry) == "string" then entry = { text = entry } end
        if type(entry) == "table" and type(entry.text) == "string"
            and entry.text ~= "" then
            local id = entry.id
            local created, mod = tonumber(entry.created), tonumber(entry.mod)
            if type(id) ~= "string" or id == "" then
                -- old format: same text => same ID on every computer
                local n = (legacyCount[entry.text] or 0) + 1
                legacyCount[entry.text] = n
                id = "t:" .. entry.text .. (n > 1 and ("#" .. n) or "")
                created, mod = created or -index, mod or 0
            end
            local task = {
                id = id,
                text = entry.text,
                done = entry.done == true,
                created = created or 0,
                mod = mod or 0,
                deleted = entry.deleted == true or nil,
            }
            if not seen[id] and not (task.deleted and task.mod < expired) then
                seen[id] = true
                tasks[#tasks + 1] = task
            end
        end
    end
    return saveUtils.sort(tasks)
end

--- Whether copy `a` of a task should replace copy `b`.
local function wins(a, b)
    if a.mod ~= b.mod then return a.mod > b.mod end
    -- Same timestamp: pick by content so both sides choose the same copy.
    local aDeleted, bDeleted = a.deleted == true, b.deleted == true
    if aDeleted ~= bDeleted then return aDeleted end
    if a.done ~= b.done then return a.done end
    return a.text > b.text
end

--- Merges received tasks into `tasks` (in place, so task references stay
--- valid). Returns whether `tasks` changed, and whether the sender is
--- missing something we have and should be sent our copy.
function saveUtils.merge(tasks, remote)
    local changed, remoteBehind = false, false
    local byId, remoteIds = {}, {}
    for _, task in ipairs(tasks) do byId[task.id] = task end

    for _, theirs in ipairs(remote) do
        remoteIds[theirs.id] = true
        local mine = byId[theirs.id]
        if not mine then
            -- a deletion of something we never had needs no record here
            if not theirs.deleted then
                local copy = {}
                for k, v in pairs(theirs) do copy[k] = v end
                tasks[#tasks + 1] = copy
                byId[copy.id] = copy
                changed = true
            end
        elseif wins(theirs, mine) then
            mine.text, mine.done = theirs.text, theirs.done
            mine.mod, mine.deleted = theirs.mod, theirs.deleted
            changed = true
        elseif wins(mine, theirs) then
            remoteBehind = true
        end
    end

    for _, mine in ipairs(tasks) do
        if not remoteIds[mine.id] and not mine.deleted then
            remoteBehind = true
            break
        end
    end

    if changed then saveUtils.sort(tasks) end
    return changed, remoteBehind
end

--- Serialises a task list (this exact text is stored in the gist and sent
--- over rednet).
function saveUtils.encode(tasks)
    return textutils.serialise(saveUtils.normalize(tasks))
end

--- Parses serialised tasks. Returns nil when the text is not a task list.
function saveUtils.decode(content)
    if type(content) ~= "string" then return nil end
    local ok, data = pcall(textutils.unserialise, content)
    if not ok or type(data) ~= "table" then return nil end
    return saveUtils.normalize(data)
end

--- Reads the local cache. Returns tasks and whether the gist still needs them.
function saveUtils.load()
    if not fs.exists(tasksFile) then return {}, false end
    local file = fs.open(tasksFile, "r")
    if not file then return {}, false end
    local data = textutils.unserialise(file.readAll() or "")
    file.close()
    if type(data) ~= "table" then return {}, false end
    return saveUtils.normalize(data), data.dirty == true
end

--- Writes the local cache. `dirty` marks changes the gist has not seen yet.
function saveUtils.save(tasks, dirty)
    local file = fs.open(tasksFile, "w")
    if not file then return false end
    file.write(textutils.serialise({
        dirty = dirty == true,
        tasks = saveUtils.normalize(tasks),
    }))
    file.close()
    return true
end

return saveUtils
