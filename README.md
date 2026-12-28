# repository-leaks

(audience: humans)

A second look, before a push, for text copied from real work.

An agent that works on a personal project after a day of client work can carry that work across: a client's name in a test fixture, a colleague's handle in an example, an internal hostname in a config. gitleaks catches secrets and the terms you list. This plugin looks for the ones you never thought to list.

Before every `git push` an agent runs, the plugin collects the lines the push adds and asks a small Claude model whether any of them looks copied from a real company, client, colleague or internal system rather than invented. When it thinks so, the push stops at a permission prompt that quotes the file and line of each finding, and you decide. When it does not, the push goes ahead with nothing said.

## A warning, not a gate

The review is probabilistic. A model reading a diff misses things and flags things that are fine, and the same diff can get a different answer twice. It sits on top of gitleaks, which stays the deterministic check, and it never refuses a push on its own:

| What happens | What you see |
| --- | --- |
| the model finds nothing | nothing, and the push runs |
| the model flags lines | a permission prompt quoting each `file:line`; allow it and the push runs |
| the review times out, fails, or cannot be read | one line saying the review was skipped, and the push runs |
| the command pushes nothing new, or is a dry run or a delete | nothing, and no model is called |

## What it reads

The commits a pre-push hook would see: every commit the push sends that the remote's tracking branches do not already hold, so a new branch is read back to where it left the remote. From each it takes the lines the commit adds and its message, and nothing else from the repository.

It leaves out what gitleaks' default config leaves out: lock files, images, fonts, office documents, archives and other binaries, `node_modules` and vendored Go modules. A file git itself calls binary has no lines to read. A push that adds more lines than `MAX_LINES` is cut to its first `MAX_LINES`, and the prompt says how much was read.

The prompt is fixed. It carries no term list, no file from your machine beyond the pushed lines, and no setting of yours. Your private list of terms stays with gitleaks and is never sent to a model.

The lines it reads do leave your machine: they go to Anthropic through your own `claude` sign-in, the same as anything else you send a session.

## How it calls the model

It runs `claude --print --safe-mode --tools ""` on `MODEL`, so the review session loads no plugins and runs no hooks, cannot run a command, and keeps no transcript. The review never reviews itself.

`claude` has to be on the `PATH` the hooks run with, and signed in there. A session started by a wrapper that sets `CLAUDE_CONFIG_DIR` passes it on, so the review uses that account.

## Settings

| Setting | Default | What it is |
| --- | --- | --- |
| `REPOSITORY_LEAKS_MODEL` | `haiku` | the model that reads a push, as `claude --model` takes it |
| `REPOSITORY_LEAKS_TIMEOUT` | `20` | the seconds a review may take before the push goes ahead unreviewed |
| `REPOSITORY_LEAKS_MAX_LINES` | `400` | the most added lines a review reads |
| `REPOSITORY_LEAKS_OWN_TICKET_KEYS` | none | the ticket keys that are the repository's own, such as `ABC XYZ` |

Set one in the environment, or without the `REPOSITORY_LEAKS_` prefix in a project's `.repository-leaks/settings.json` or in `~/.repository-leaks/settings.json`.

A repository whose commits name its own tickets lists their keys in its `.repository-leaks/settings.json`, as `{ "OWN_TICKET_KEYS": "ABC XYZ" }`. `ABC-12` is then replaced by `[own ticket]` before the model reads the push. The rest of the line is still read, and so is the id of any other tracker.

## What it does not catch

- A push run by hand in a terminal. It is a hook on the agent's shell tool, not a git hook.
- A commit made in the same command as the push, such as `git commit -m x && git push`. The hook runs before the command, when that commit does not exist yet, so the review reads only the commits already made.
- Text the model takes for invented. Keep gitleaks and your term list for anything that must never be pushed.

## Installing

<!-- ai-plugin-sdk install -->

Copy/paste into your CLI prompt:

```text
Install the repository-leaks plugin from https://github.com/justinkek/repository-leaks, refer to the repo's INSTALL.md for instructions.
```

Or 🔗 [check the installation instructions](INSTALL.md).

See 🔗 [product compatibility](COMPATIBILITY.md) for what installation,
hooks and reloads support on each product and surface.

<!-- ai-plugin-sdk install end -->
