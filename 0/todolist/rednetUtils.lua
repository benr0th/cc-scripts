-- Rednet sync: computers running the app share the list directly, with no
-- host. Each one sends its whole task list when it changes (and every so
-- often), and merges whatever it receives.
--
-- Works with any modem: wireless, ender or wired. Rednet is not encrypted or
-- authenticated: any computer in range can read the list or send its own.

local rednetUtils = {}

-- Computers only share with others using the same protocol name. Change it
-- (on every computer) to keep separate lists apart.
rednetUtils.PROTOCOL = "todolist"

local store = require("saveUtils")

--- Opens rednet on every attached modem. Returns whether any is open.
function rednetUtils.open()
    peripheral.find("modem", function(name)
        if not rednet.isOpen(name) then rednet.open(name) end
    end)
    return rednet.isOpen()
end

function rednetUtils.isOpen()
    return rednet.isOpen()
end

local function message(tasks)
    return { app = "todolist", tasks = store.normalize(tasks) }
end

--- Sends the task list to every computer in range.
function rednetUtils.broadcast(tasks)
    if not rednet.isOpen() then return end
    rednet.broadcast(message(tasks), rednetUtils.PROTOCOL)
end

--- Sends the task list to one computer.
function rednetUtils.send(id, tasks)
    if not rednet.isOpen() then return end
    rednet.send(id, message(tasks), rednetUtils.PROTOCOL)
end

--- Returns the task list in a received message, or nil if it is not ours.
function rednetUtils.parse(received)
    if type(received) ~= "table" or received.app ~= "todolist"
        or type(received.tasks) ~= "table" then
        return nil
    end
    return store.normalize(received.tasks)
end

return rednetUtils
