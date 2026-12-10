-- Shares this computer's gist ID and GitHub token with another computer
-- over rednet. Run client.lua on the other computer first, then this.
--
-- Note: rednet is not encrypted. Anyone listening on these protocols in
-- range can read the token, so only use this on a server you trust.

local appDir = fs.getDir(shell.getRunningProgram())
package.path = (appDir == "" and "/" or "/" .. appDir .. "/") .. "?.lua;" .. package.path
local gist = require("gistUtils")

peripheral.find("modem", rednet.open)
if not rednet.isOpen() then
    error("Please attach a modem first.", 0)
end

local gistID = gist.getGistID()
local token = gist.getToken()

if not token then
    error("No GitHub token found. Add GITHUB_TOKEN=... to /.env first.", 0)
end
if not gistID then
    error("No gist yet. Run tasks.lua once so it can create one.", 0)
end

rednet.broadcast(gistID, "GistIDChannel")
print("Sent gist ID")
rednet.broadcast(token, "TokenChannel")
print("Sent GitHub token")
