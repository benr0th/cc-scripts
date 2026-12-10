-- Receives the gist ID and GitHub token sent by server.lua on another
-- computer, so this computer shows the same to-do list.

local appDir = fs.getDir(shell.getRunningProgram())
package.path = (appDir == "" and "/" or "/" .. appDir .. "/") .. "?.lua;" .. package.path
local gist = require("gistUtils")

peripheral.find("modem", rednet.open)
if not rednet.isOpen() then
    error("Please attach a modem first.", 0)
end

print("Waiting for server.lua on another computer...")

local _, gistID = rednet.receive("GistIDChannel")
gist.saveGistID(tostring(gistID))
print("Gist ID received and saved")

local _, token = rednet.receive("TokenChannel", 10)
if not token then
    error("Did not receive a GitHub token. Run server.lua again.", 0)
end
-- older versions of server.lua sent "GITHUB_TOKEN=<token>"
token = tostring(token):gsub("^GITHUB_TOKEN=", "")
gist.saveToken(token)
print("GitHub token received and saved to /.env")
print("Run tasks.lua to open the list.")
