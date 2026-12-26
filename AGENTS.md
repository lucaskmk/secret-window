# secret-window

A Claude Code skill for Windows: a local window where a person pastes secrets, which go straight to Windows Credential Manager. The agent only sees statuses. Windows PowerShell 5.1, nothing to install.

## Run
- `powershell -NoProfile -STA -ExecutionPolicy Bypass -File skills\secret-window\scripts\secret-window.ps1 -Service my-app -Fields api_key`
- With a test button: `-Config skills\secret-window\examples\bearer-token.json` instead of `-Service` and `-Fields`.

## Test
- The same script with `-SelfTest` alone: fake values, removed afterwards; prints `failed: 0` and exits 0 when all pass. There is no linter.
- `claude plugin validate .` checks the plugin and marketplace manifests.

## Agent rules
- Ask before editing outside the task, adding a dependency, deleting a file, committing or pushing.
- Never put a secret in code, logs, examples or commits. Example files use `{{field}}` placeholders only.
- After a change: run `-SelfTest` and report the real result.

## Conventions
- `.ps1` files are ASCII-only: Windows PowerShell 5.1 reads a `.ps1` without BOM as ANSI.
- The script prints field names and statuses, never a value, a response body or a header.
- Tests go to HTTPS hosts only (plus localhost) and never follow redirects. The window shows the complete host in ASCII form. Keep all three.
- The plugin is the repo root; the skill lives in `skills\secret-window` with its script and examples, so it also works when that folder is copied alone.
- No dependencies. Keep it that way: the point is zero install on Windows.
