-- GitHub gist storage for the task list.
--
-- Every function here blocks on HTTP, so call them from a coroutine (the app
-- does this from its background sync worker). Nothing here prints or errors:
-- functions return `nil, message` on failure so the UI can show it.
--
-- The token is read from /.env:   GITHUB_TOKEN=ghp_...   (needs gist scope)

local gistUtils = {}

-- require() passes the module name and the path it was loaded from.
local _, modulePath = ...
local appDir = type(modulePath) == "string" and fs.getDir(modulePath) or "todolist"
local gistIDFile = fs.combine(appDir, "gist_id.txt")
local envFile = ".env"
local gistFileName = "tasks.txt"
local apiUrl = "https://api.github.com/gists"

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Reads KEY=VALUE pairs from /.env (quotes and # comments are handled).
local function readEnv()
    local env = {}
    if not fs.exists(envFile) then return env end
    local file = fs.open(envFile, "r")
    if not file then return env end
    local content = file.readAll() or ""
    file.close()
    for line in content:gmatch("[^\r\n]+") do
        line = trim(line)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local key, value = line:match("^([^=]+)=(.*)$")
            if key then
                value = trim(value)
                local quote = value:sub(1, 1)
                if #value >= 2 and (quote == '"' or quote == "'")
                    and value:sub(-1) == quote then
                    value = value:sub(2, -2)
                end
                env[trim(key)] = value
            end
        end
    end
    return env
end

--- Returns the GitHub token, or nil when none is configured.
function gistUtils.getToken()
    local token = readEnv().GITHUB_TOKEN
    if not token or token == "" or token == "enter_token_here" then
        return nil
    end
    return token
end

--- Saves the GitHub token to /.env, keeping any other entries.
function gistUtils.saveToken(token)
    local lines, replaced = {}, false
    if fs.exists(envFile) then
        local file = fs.open(envFile, "r")
        if file then
            for line in (file.readAll() or ""):gmatch("[^\r\n]+") do
                if line:match("^%s*GITHUB_TOKEN%s*=") then
                    line, replaced = "GITHUB_TOKEN=" .. token, true
                end
                lines[#lines + 1] = line
            end
            file.close()
        end
    end
    if not replaced then lines[#lines + 1] = "GITHUB_TOKEN=" .. token end
    local file = fs.open(envFile, "w")
    file.write(table.concat(lines, "\n") .. "\n")
    file.close()
end

function gistUtils.getGistID()
    if not fs.exists(gistIDFile) then return nil end
    local file = fs.open(gistIDFile, "r")
    if not file then return nil end
    local gistID = trim(file.readAll() or "")
    file.close()
    if gistID == "" then return nil end
    return gistID
end

function gistUtils.saveGistID(gistID)
    local file = fs.open(gistIDFile, "w")
    file.write(gistID)
    file.close()
end

function gistUtils.forgetGistID()
    if fs.exists(gistIDFile) then fs.delete(gistIDFile) end
end

--- Sends one API request. Returns the decoded JSON body, or nil, message, code.
local function request(method, url, body)
    if not http then return nil, "HTTP API is disabled" end
    local token = gistUtils.getToken()
    if not token then return nil, "No GitHub token in /.env" end

    -- http.get refuses a body and http.post requires one.
    local send = body and http.post or http.get
    local response, err, failed = send({
        url = url,
        method = method,
        body = body and textutils.serialiseJSON(body) or nil,
        headers = {
            ["Authorization"] = "token " .. token,
            ["Accept"] = "application/vnd.github+json",
            ["Content-Type"] = "application/json",
        },
    })

    if not response then
        local code = failed and failed.getResponseCode and failed.getResponseCode()
        if failed then failed.close() end
        if code == 401 then err = "GitHub rejected the token" end
        if code == 404 then err = "Gist not found" end
        return nil, err or "Request failed", code
    end

    local data = textutils.unserialiseJSON(response.readAll() or "")
    response.close()
    if type(data) ~= "table" then return nil, "Unexpected response" end
    return data
end

--- Creates the gist. Returns its ID, or nil and an error message.
function gistUtils.create(content)
    local data, err = request("POST", apiUrl, {
        description = "Tasks file from ComputerCraft",
        public = false,
        files = { [gistFileName] = { content = content } },
    })
    if not data then return nil, err end
    if not data.id then return nil, "Gist was not created" end
    gistUtils.saveGistID(data.id)
    return data.id
end

--- Replaces the gist content. Returns true, or nil, message, HTTP code.
function gistUtils.update(gistID, content)
    local data, err, code = request("PATCH", apiUrl .. "/" .. gistID, {
        files = { [gistFileName] = { content = content } },
    })
    if not data then return nil, err, code end
    return true
end

--- Downloads the gist content. Returns the text, or nil, message, HTTP code.
function gistUtils.download(gistID)
    local data, err, code = request("GET", apiUrl .. "/" .. gistID)
    if not data then return nil, err, code end
    local file = data.files and data.files[gistFileName]
    if not file or type(file.content) ~= "string" then
        return nil, "Gist has no " .. gistFileName
    end
    return file.content
end

return gistUtils
