# To-Do List

A to-do list for [CC: Tweaked](https://tweaked.cc/) computers, built on
[Basalt 2.5](https://basalt.madefor.cc/2.5/). Tasks are saved on the computer
and can be shared between computers (for example a pocket computer and a desk
computer) over rednet, through a private GitHub gist, or both.

## Install

Run the installer on the computer:

```
wget run https://raw.githubusercontent.com/benr0th/cc-scripts/refs/heads/main/0/todolist/install.lua
```

It downloads the program into `/todolist`, asks how the list should be shared,
offers to open the list at boot, and starts it. Run the same command again to
update: program files are replaced, and tasks and sync settings are kept. Add
`setup` to the end of the command to go through the sync questions again.

To install by hand instead, copy this folder to the computer as `/todolist`
and run:

```
todolist/tasks
```

On first run it downloads Basalt 2.5 to `todolist/basalt25.lua` (the HTTP API
must be enabled). An old Basalt 1 `basalt.lua` is not touched and is no longer
used.

To open the list at boot, put this in `/startup.lua`:

```lua
shell.run("todolist/tasks")
```

## Using it

| Action | How |
| --- | --- |
| Add a task | Type it and press Enter |
| Mark done / not done | Click the `[ ]` box |
| Edit a task | Click its text, change it, press Enter |
| Cancel an edit, or clear the input | F1 (or submit an empty edit) |
| Delete a task | Click the red × at the end of the row |
| Undo a delete or clear | Click **Undo** in the footer (available for 10 seconds) |
| Remove all finished tasks | Click **Clear done** in the footer |
| Scroll | Mouse wheel, scrollbar, Up/Down, PgUp/PgDn |
| Sync now | F5 |

Newest tasks are at the top. Finished tasks are greyed out and listed below
the open ones. Long tasks wrap onto extra lines.

### Monitors

Every attached monitor mirrors the list. Tap a box to tick a task, tap × to
delete it, and use the ▲ ▼ buttons in the footer to scroll. Typing and editing
happen on the computer itself.

## Sharing the list between computers

With no modem and no GitHub token, the list stays on this computer and the
header shows `local only`. There are two ways to share it, and they can be
used together.

| | Rednet | Gist |
| --- | --- | --- |
| Setup | Attach a modem | GitHub token on each computer |
| Speed | Immediate | Up to 30 seconds |
| Needs internet | No | Yes |
| Reach | Modem range, same world | Anywhere, and readable outside the game |
| Other computer must be | Running the app and in range | Nothing; the gist holds the list |

A computer with both a modem and a token bridges the two: what it receives
over rednet goes to the gist, and what it pulls from the gist goes out over
rednet.

### Rednet

Attach a modem to each computer (a pocket computer needs a wireless or ender
modem upgrade) and run `todolist/tasks` on each. There is nothing else to set
up and no host: every computer running the app sends its list to the others
when it changes, and again every 30 seconds.

- **Range**: a wireless modem reaches about 64 blocks (more at height or in
  clear weather); an ender modem reaches anywhere, including other dimensions.
  Wired modems work too.
- **Out of range or switched off**: changes are kept locally and exchanged the
  next time the computers can hear each other. A computer only receives
  updates while the app is running and its chunk is loaded.
- **Security**: rednet is not encrypted or authenticated. Any computer in range
  can read the list or send its own tasks. To keep separate lists apart (or
  make yours a little less guessable), change `PROTOCOL` at the top of
  `rednetUtils.lua` to the same value on all of your computers.

### Gist

1. Create a GitHub personal access token with the **gist** scope.
2. Put it in `/.env` on the computer:

   ```
   GITHUB_TOKEN=ghp_yourtokenhere
   ```

3. Run `todolist/tasks`. It creates a private gist and saves its ID to
   `todolist/gist_id.txt`.

Changes upload in the background as you make them, and the gist is checked
every 30 seconds. Changes made while offline are kept and uploaded once the
connection is back, including after a reboot.

To add another computer to the same gist, either copy the same `GITHUB_TOKEN`
line into its `/.env` and the gist ID into its `todolist/gist_id.txt`, or send
both over rednet (both computers need a modem):

1. On the new computer: `todolist/client`
2. On the computer that already syncs: `todolist/server`

This sends the token unencrypted, so anyone in range listening on those
protocols can read it. Only do this on a server you trust.

### Sync status

The header shows one of:

| Status | Meaning |
| --- | --- |
| `synced` | Gist is set up and matches this computer |
| `syncing...` | Talking to the gist |
| `offline` | The last gist sync failed; the reason is in the footer and it retries every 15 seconds |
| `1 peer`, `2 peers`, ... | No gist; this many other computers heard over rednet in the last 75 seconds |
| `no peers` | No gist; a modem is attached but no other computer has been heard |
| `local only` | No gist token and no modem |

When a gist is set up the header shows the gist status, and rednet keeps
working in the background.

### How changes are combined

Lists are merged task by task, not replaced. If you add a task on the pocket
computer while away and someone ticks a different one at the base, both
changes survive when the computers sync. If the same task was changed in two
places, the most recent change to that task wins.

Deleted tasks are remembered for 30 days so the deletion reaches computers
that were away. A computer that has been away for longer than that can bring
a deleted task back.

## Files

| File | Purpose |
| --- | --- |
| `tasks.lua` | The app: UI and background sync |
| `saveUtils.lua` | Task records, local storage and merging |
| `rednetUtils.lua` | Rednet sync messages |
| `gistUtils.lua` | Token, gist ID and GitHub API calls |
| `server.lua` / `client.lua` | Send / receive the gist ID and token over rednet |
| `basalt25.lua` | Basalt 2.5, downloaded on first run |
| `tasks.txt` | Local copy of the tasks |
| `gist_id.txt` | ID of the gist this computer syncs with |

`basalt25.lua`, `tasks.txt`, `gist_id.txt` and `/.env` are per-computer and
should stay out of version control.

## Settings

Constants at the top of `tasks.lua`:

| Constant | Default | Meaning |
| --- | --- | --- |
| `POLL_SECONDS` | 30 | How often to re-send over rednet and check the gist |
| `RETRY_SECONDS` | 15 | How soon to retry after a failed gist sync |
| `UNDO_SECONDS` | 10 | How long the Undo button stays available |

`PROTOCOL` at the top of `rednetUtils.lua` is the rednet protocol name.

## Upgrading from the old version

The task format changed (each task now has an ID and timestamps). Old task
lists and gists are read and converted automatically, but old copies of the
program cannot read the new format, so update every computer that shares the
list.

## Troubleshooting

- **`no peers`**: the other computer is not running the app, is out of modem
  range, is in an unloaded chunk, or uses a different `PROTOCOL`.
- **`offline` with "GitHub rejected the token"**: the token in `/.env` is wrong
  or expired.
- **`offline` with "Gist not found"**: the gist was deleted, or the token cannot
  see it. Delete `todolist/gist_id.txt` to have a new gist created from the
  tasks on this computer.
- **`offline` with "HTTP API is disabled"**: enable HTTP in the CC: Tweaked
  config.
- **Basalt fails to load**: delete `todolist/basalt25.lua` and run the program
  again to reinstall it.
