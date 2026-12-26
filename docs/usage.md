# Usage

`./build.sh` builds `.build/Quickhand.app`.
The `quickhand` binary inside it is the engine, its command line client and its MCP server.
The examples below assume a short name for it, set in the folder of the repository:

```
alias quickhand="$PWD/.build/Quickhand.app/Contents/MacOS/quickhand"
```

The engine starts by itself with the first command. `quickhand stop` ends it.

## Commands

| Command | What it does |
|---|---|
| `quickhand apps` | Running apps |
| `quickhand see --app NAME [--window TITLE] [--all]` | A window, or what changed since the last look |
| `quickhand see REF [--full]` | One element, or everything inside a container |
| `quickhand find TEXT --app NAME [--role ROLE]` | The best matches for a text |
| `quickhand act STEP [then STEP ...]` | Up to 16 steps. It stops at the first that is not `ok` |
| `quickhand wait PREDICATE [--app NAME] [--limit MS]` | Waits until something is true |
| `quickhand look REF --out FILE` or `quickhand look --app NAME --out FILE` | An image, for what the text does not say. It writes a new file |
| `quickhand doctor` | Which permissions the engine has, and what to switch on. It never opens a prompt |
| `quickhand mcp` | The same for an MCP client, with the tools `see`, `find`, `act`, `wait` and `look` |
| `quickhand serve`, `quickhand stop` | The engine process |

`quickhand help` prints the same list with every option.
`NAME` is an app name, a bundle id or a process id.
A `REF` such as `e12` comes from `see` or `find`, and stays the same for the same element.

## Steps

```
quickhand act press e12
quickhand act set e8 "12.50"
quickhand act type e8 "12.50" --via event expect e20 enabled
quickhand act set e4 "Ada Example" then set e13 on
quickhand act menu TextEdit "File" "Export as PDF..."
```

The refs here are examples, yours come from `see`.
The steps are `press`, `set`, `select`, `type`, `key`, `scroll` and `menu`.
A step can end with `expect` and something that has to be true afterwards.

Each step gets one verdict:

| Verdict | Meaning |
|---|---|
| `ok` | The effect was seen, or the expectation came true |
| `no_change` | The step was delivered and nothing visible changed |
| `failed` | The expectation did not come true |
| `unverified` | The effect could not be observed |
| `refused` | The policy or the app does not allow it, and nothing was delivered |
| `stale` | The element is gone or is another one now, and nothing was delivered |

The exact rules are in [spec.md](spec.md), section 3.

## Permissions

- **Accessibility** is needed for everything.
- **Screen Recording** is needed for `look` only.

`quickhand doctor` names both entries in System Settings.
The app must not lie under `/tmp` or `/private/tmp`: macOS does not find it there, and adding it to the list shows nothing.
Clone the repository somewhere else, or copy `Quickhand.app` to `~/Applications` and use that copy.
A rebuild loses the permissions unless you sign with a certificate of your own, see [signing.md](signing.md).

## The policy file

`~/Library/Application Support/quickhand/policy.txt` is written by you, and no command changes it.

```
allow com.apple.TextEdit
deny com.example.bank
verb archive
```

- `allow` names an app that may be operated. As soon as there is one such line, only the listed apps can be read, too.
- `deny` closes an app. Password managers, Keychain and System Settings are always closed.
- `verb` adds a word that makes a step sensitive, next to the built-in ones such as send, delete and pay.
- A line that is not understood closes everything.

Sensitive steps are refused, and nothing turns them on yet: sending, submitting, deleting, paying, unlabeled buttons, password fields, Return and unknown shortcuts.
This guards against a mistaken agent and not against hostile software that runs as you, see [design.md](design.md), D12.

## The log

Every action is written to `actions.jsonl` next to the policy file before it is delivered, without typed text.

## Two agents at once

`QUICKHAND_CLIENT` names the caller, so two agents do not share what "the last look" means.
`QUICKHAND_DIR` gives the engine another folder for its policy, log and socket.
