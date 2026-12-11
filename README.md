# ECA for Omarchy

A native [ECA (Editor Code Assistant)](https://eca.dev) client for the
[Omarchy](https://omarchy.org) shell. Like eca-emacs or eca-vscode, it starts
`eca server` itself and speaks the [ECA protocol](https://eca.dev/protocol/)
directly, so you can chat with ECA from the bar without an editor.

## Features

- One `eca server` per workspace folder, started on demand and shut down cleanly.
  Several workspaces can run at once.
- Streaming chat with markdown rendering, collapsible reasoning, and tool-call
  cards showing arguments, output and timing. File edits show a coloured diff
  with +/− counts, and the task tool shows its plan inline.
- Tool approval: Approve, Approve for session, or Reject, from the chat or over
  IPC (`omarchy-shell eca approve`). Approvals from other chats and subagents
  are listed in a strip above the composer.
- Server questions (`chat/askQuestion`, e.g. `/login` flows): pick an option,
  type an answer, or cancel.
- Chat history (`chat/list` / `chat/open`): resume, delete, start a new chat.
- Steering: send a message while ECA is working and it is injected at the next
  turn boundary (`chat/promptSteer`); a pending steer can be removed, and is
  sent as a normal prompt if the turn ends first.
- Fork a chat from any of your messages, or roll the conversation back to it
  (rollback drops the messages only — files changed by tools are not reverted).
- Model, agent (code / plan / custom), variant and trust selectors.
- Server-side `/commands` (`/login`, `/init`, `/compact`, `/doctor`, …) work
  because the prompt goes straight to the server.
- Usage and cost in the status line, plus server start-up progress.
- Bar icon lights up while ECA is working and pulses when it needs you. A
  desktop notification goes out for approvals, questions and errors.
- Pop-out chat window (title `ECA · <workspace>`, class `org.quickshell`) that
  tiles like any app.

## Install

Requirements: Omarchy shell, plus `curl`, `unzip`, `tar` and `sha256sum` (all
standard on Omarchy). Nothing else needs to be pre-installed: if `eca` is not
already on your machine (`PATH`, the copy eca-emacs downloads, or the path set
in the widget settings) the plugin installs the pinned release described under
[Security](#security-and-supply-chain).

### From git (the only way end users need)

```bash
omarchy plugin add https://github.com/<user>/omarchy-eca.git --enable
```

Omarchy clones the repo, validates the manifest, and enables the bar widget.
On first use the plugin downloads `bb` (Babashka) and the `eca` server to
`~/.local/bin/` — the exact versions pinned in `pinned-versions.txt`, each
verified against a SHA-256 committed in this repo — and shows progress in the
widget status line.

To update:

```bash
omarchy plugin update eca   # pulls latest code
omarchy-restart-shell        # picks up the new QML
```

### Development only — `install.sh`

`install.sh` is **not called by `omarchy plugin add`** — it is a convenience
script for iterating on the plugin from a local checkout:

```bash
./install.sh          # symlink checkout → plugins/eca (default, best for dev)
./install.sh --copy   # copy files (for testing the copy path)
./install.sh --link   # force (re)create the symlink
```

**Symlink mode** (default) points `~/.config/omarchy/plugins/eca` directly at
the checkout — edits are live immediately. Changes to `IpcHandler` functions
need `omarchy-restart-shell`.

**Copy mode** copies all files into the plugins folder. Use this when you want
a stable installed copy independent of the checkout, or if you hit a validation
issue with the symlink.

`bin/bb` is copied alongside the plugin files if present in copy mode. In symlink
mode it is used directly from the checkout. If absent, the pinned `bb` that
`eca_setup.sh` installs in `~/.local/bin` (or any `bb` on `PATH`) is used.

### Updating the bundled binaries (maintainers)

Users never follow "latest": new `bb` / `eca` versions reach them only through a
plugin update that bumps `pinned-versions.txt`.

```bash
tools/update-pins.sh                       # latest bb and eca
tools/update-pins.sh --eca 0.179.0         # specific version
git diff pinned-versions.txt               # review, then commit
```

The script downloads each archive and requires its SHA-256 to match both the
upstream-published `.sha256` file and GitHub's release-asset digest before
writing the pin. Releasing the plugin itself is just a version bump in
`manifest.json` and a `v*` tag; CI lints, tests and creates the GitHub release.

Changes to the `IpcHandler` functions need `omarchy-restart-shell` to show up,
because Quickshell keeps the first registration of an IPC target.

## Use

- Click the sparkles icon (󰙴) to open the popup. Choose a workspace (recent ECA
  workspaces, git repos under `~/Work`, `~/Projects`, …, or type a path) and chat.
- Enter sends, Shift+Enter adds a new line, Esc closes pickers or the popup.
- Middle-click the icon to toggle the pop-out window.

IPC (handy for Hyprland bindings):

```bash
omarchy-shell eca open ~/Work/project   # start/switch workspace
omarchy-shell eca prompt "explain src/core.clj"
omarchy-shell eca approve               # approve the oldest pending tool call
omarchy-shell eca reject
omarchy-shell eca stopPrompt
omarchy-shell eca newChat
omarchy-shell eca toggleWindow
omarchy-shell eca stop ~/Work/project
omarchy-shell eca status                # JSON
```

## Settings (bar widget)

| key | default | |
|---|---|---|
| `autoStart` | `false` | reconnect to the last workspace when the shell starts |
| `notifications` | `true` | desktop notifications for approvals, questions, errors |
| `panelWidth` / `panelHeight` | `560` / `720` | popup size |
| `ecaBinary` | auto | path to `eca` |
| `projectRoots` | | extra colon-separated folders to scan for projects |

ECA itself is configured as usual (`~/.config/eca/config.json`, `/login`); see
the [ECA docs](https://eca.dev/config/introduction/).

## Security and supply chain

What the plugin does on your machine, so it can be reviewed:

| Capability | Where | Scope |
|---|---|---|
| Downloads and runs binaries | `eca_setup.sh`, `eca_install.bb` | Only the exact versions in `pinned-versions.txt`, from fixed `github.com` release URLs over HTTPS. The archive's SHA-256 must equal the pinned digest **before** it is extracted or executed; a mismatch or missing pin aborts. No "latest" lookups, no GitHub API calls, no checksum fetched from the same release as the binary. |
| Writes to `~/.local/bin` | `eca_setup.sh` | `bb` and `eca`, only when not already found. `eca_install.bb` only ever upgrades an `eca` that setup itself installed (marker `~/.cache/omarchy-eca/managed-eca`), never downgrades, and never touches one you installed. |
| Spawns `eca server` | `eca_bridge.bb` | One per workspace, as your user, in that folder. It is the ECA agent: what it may do is governed by ECA's own config and the tool-approval prompts shown in the chat. |
| Desktop notifications | `eca_notify.bb` | Speaks D-Bus directly; text is passed on stdin, never in argv or the environment, and is markup-escaped. |
| Clipboard | `ChatView.qml` | `wl-copy`, text on stdin, only when you press a copy button. |
| Opens links | `ChatView.qml` | `xdg-open` after you click a link, and only for `http(s):` / `mailto:`. |
| Local files | `~/.cache/omarchy-eca/` (mode `0700`), `~/.local/state/omarchy-eca/` | Logs, the managed-eca marker, recent workspaces. |
| IPC | `omarchy-shell eca …` | Any process running as your user can send prompts or approve tool calls through the shell's IPC — the same trust boundary as your session. |

The plugin makes no network requests of its own beyond those downloads; chat
traffic is `eca server`'s, using the providers you configure in ECA.

## How it works

```
Panel.qml / ChatWindow.qml ── ChatView.qml (UI)
        │ bar.shell.serviceFor("editor-code-assistant.eca-omarchy")
Service.qml (singleton) ── Session.qml per workspace
        │ Quickshell Process, newline-delimited JSON
eca_bridge.bb ── Content-Length framed JSON-RPC ── eca server
```

- `eca_bridge.bb` converts between line-delimited JSON (all Quickshell's
  `Process` can parse) and ECA's LSP-style framing. It sets `processId` so the
  server exits with it, and on EOF it sends shutdown/exit. Server stderr goes to
  `~/.cache/omarchy-eca/server.log`.
- `Session.qml` is the protocol client: initialize/initialized,
  `chat/prompt`, `chat/contentReceived` (text, reasoning, tool calls, usage,
  metadata, progress, hooks, images, URLs, flags), `chat/statusChanged`,
  `chat/opened|cleared|deleted`, `config/updated` (chat-scoped and
  session-wide), `$/progress`, `$/showMessage`, and the `chat/askQuestion`
  server request. Each chat is a `ListModel` updated in place while streaming.
- `eca_workspaces.bb` maps ECA's cache dirs (`~/.cache/eca/<name>_<hash>`) back
  to folders by recomputing ECA's workspace hash, so the picker can offer
  workspaces with history.
