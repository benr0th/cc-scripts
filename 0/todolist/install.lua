-- To-do list installer / updater.
--
--   install            install, or update the program files if already installed
--   install setup      also ask the sync setup questions again
--   install <url>      download from another location (a fork or branch);
--                      may be combined with "setup"

local BASE_URL = "https://raw.githubusercontent.com/benr0th/cc-scripts/refs/heads/main/0/todolist/"
local DIR = "todolist"
local FILES = {
    "tasks.lua",
    "saveUtils.lua",
    "gistUtils.lua",
    "rednetUtils.lua",
    "server.lua",
    "client.lua",
}

local forceSetup = false
for _, arg in ipairs({ ... }) do
    if arg == "setup" then
        forceSetup = true
    elseif arg:match("^https?://") then
        BASE_URL = arg:gsub("/*$", "/")
    end
end

local function say(color, text)
    if term.isColor() then term.setTextColor(color) end
    print(text)
    term.setTextColor(colors.white)
end

if not http then
    error("The HTTP API is disabled, so nothing can be downloaded.", 0)
end

--------------------------------------------------------------------------------
-- Download everything first, then replace the files, so a failed download
-- never leaves a half-updated (or deleted) program behind.
--------------------------------------------------------------------------------

local isUpdate = fs.exists(fs.combine(DIR, "tasks.lua"))
say(colors.yellow, isUpdate and "Updating the to-do list..." or "Installing the to-do list...")

local downloaded = {}
for _, name in ipairs(FILES) do
    write("  " .. name .. " ")
    local response, err = http.get(BASE_URL .. name)
    if not response then
        say(colors.red, "failed")
        error("Could not download " .. name .. ": " .. tostring(err)
            .. "\nNothing was changed.", 0)
    end
    downloaded[name] = response.readAll()
    response.close()
    say(colors.lime, "ok")
end

for _, name in ipairs(FILES) do
    local file = fs.open(fs.combine(DIR, name), "w")
    file.write(downloaded[name])
    file.close()
end

-- dotenv.lua was only used by the old version of the to-do list. It is left
-- alone because other programs may use it.

--------------------------------------------------------------------------------
-- Sync setup (first install, or "install setup")
--------------------------------------------------------------------------------

package.path = "/" .. DIR .. "/?.lua;" .. package.path
local gist = require("gistUtils")

local function ask(prompt, mask)
    write(prompt)
    local answer = read(mask)
    return (answer:gsub("^%s+", ""):gsub("%s+$", ""))
end

local hasModem = peripheral.find("modem") ~= nil

local function setupSync()
    print()
    if hasModem then
        say(colors.lime, "Modem found: this computer shares the list over rednet with any other computer running the to-do list. No setup needed.")
    else
        say(colors.lightGray, "No modem attached. Attach one at any time to share the list over rednet.")
    end

    print()
    print("Also sync through a GitHub gist?")
    print("  1  No (default)")
    print("  2  Yes, I have a GitHub token")
    if hasModem then
        print("  3  Yes, copy the settings from another")
        print("     computer over rednet")
    end
    local choice = ask("> ")

    if choice == "2" then
        print()
        print("Enter a GitHub token with the gist scope (leave blank to skip and add GITHUB_TOKEN=... to /.env later):")
        local token = ask("> ", "*")
        if token ~= "" then
            gist.saveToken(token)
            say(colors.lime, "Token saved to /.env")
        else
            say(colors.lightGray, "Skipped.")
        end
        if not gist.getGistID() then
            print()
            print("Gist ID of an existing list (leave blank to create a new gist):")
            local gistID = ask("> ")
            if gistID ~= "" then gist.saveGistID(gistID) end
        end
    elseif choice == "3" and hasModem then
        print()
        say(colors.yellow, "Now run todolist/server on the computer that already syncs with the gist.")
        if not shell.run(fs.combine(DIR, "client.lua")) then
            say(colors.red, "Gist settings were not received. Run \"install setup\" to try again.")
        end
    end
end

if not isUpdate or forceSetup then
    setupSync()

    if not fs.exists("startup.lua") and not fs.exists("startup") then
        print()
        if ask("Open the list when this computer starts? (y/N) "):lower():sub(1, 1) == "y" then
            local file = fs.open("startup.lua", "w")
            file.write('shell.run("' .. DIR .. '/tasks")\n')
            file.close()
            say(colors.lime, "Created startup.lua")
        end
    end
else
    say(colors.lightGray, "Sync settings kept. Run \"install setup\" to change them.")
end

print()
say(colors.lime, isUpdate and "Updated." or "Installed.")
print("Starting the to-do list (todolist/tasks)...")
sleep(1)
shell.run(fs.combine(DIR, "tasks.lua"))
