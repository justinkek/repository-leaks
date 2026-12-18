# Working in this repository

(audience: agents)

One thing reaches a session: `hooks/review-push.sh`, which runs before a shell command that starts with `git`, and on a push asks a small model about the lines the push adds. It answers `ask` with each finding, or says nothing. It never answers `deny` or `allow`.

This plugin is built by the ai-plugin-sdk. `./build` calls it: the SDK is a checkout at `../ai-plugin-sdk`, or wherever `AI_PLUGIN_SDK` names.

## Before you push

    tests/run-tests                                 this plugin's own behaviour
    ../ai-plugin-sdk/tests/run-tests "$PWD"         the SDK's, against this plugin

CI runs both. No test calls a real model: each puts a stub `claude` first on the `PATH`.

## Every merge is a release

An install names no ref, so what main points at is what a person gets. Every merge raises the version, in `plugin.json` and in `package.json`. CI fails a pull request whose version matches its base.

## Where a change belongs

| Change | File |
| --- | --- |
| which commits a push sends, and which files are left out | `hooks/review-push.sh`, with a case in `tests/test-review-push.sh` |
| what the model is asked | the `instructions` text in `hooks/review-push.sh` |
| the model, the timeout and the line limit | `settings` in `plugin.json` |
| the prose around the install table | `install-page/` |
| what an install copies | nothing by hand - `distributions/` is built by `./build` |

The prompt is fixed text. Nothing the hook reads from the machine goes into it except the pushed lines, and a test holds that a term list on disk never reaches the reviewer. Fixtures use invented names only.

`distributions/`, `INSTALL.md` and `COMPATIBILITY.md` are generated and committed, because an install fetches files from the repository. Run `./build` after changing anything it copies.
