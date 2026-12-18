# secret-window

**Let Claude set up and test your API keys without ever pasting them into the chat.**

A small [Claude Code](https://claude.com/claude-code) skill for Windows. When a task needs a secret, Claude opens a window. You paste, click Save, and the value goes straight to Windows Credential Manager. Click Test to try it on the spot. Claude only gets `api_key: saved` and `test: 200 ok`.

![The window: one masked field for a GitHub token, a Save button, and a Test button under the name of the host that will receive the secret](docs/window.png)
<!-- Replace with a short GIF recorded with a fake key. The window shows your Windows account name: hide it before publishing. -->

## Why
- Secrets pasted in chat end up in the transcript.
- Secrets in `.env` files end up in commits.
- Hidden terminal prompts can break pasting: Ctrl+V may store an invisible control character instead of your key, and you only find out at login.

## Install
```powershell
claude plugin install secret-window --marketplace lucaskmk/secret-window
```
Then start a new Claude Code session and ask: *"Save my API key for my-app."*

Without plugins: clone this repo and copy its `skills\secret-window` folder into `%USERPROFILE%\.claude\skills\`.

Needs Windows with Windows PowerShell 5.1, which is built in. There is nothing else to install.

## What it does
- Masked fields where Ctrl+V works
- Rejects invisible characters, stray spaces and values that are too long
- Reads each value back to confirm that it was saved correctly
- Tests the credential on the spot against any HTTP API, and shows only the status code
- Can save under another Windows account, for scheduled tasks and services, and blocks saving under the wrong one
- Works with Python's `keyring`: `keyring.get_password("my-app", "api_key")`

## Test any API
Describe the service in a small JSON file. `{{token}}` is replaced by the saved value only when you click Test:
```json
{
  "service": "github",
  "fields": [{ "name": "token", "label": "GitHub token" }],
  "test": {
    "url": "https://api.github.com/user",
    "headers": { "Authorization": "Bearer {{token}}" }
  }
}
```
```powershell
powershell -NoProfile -STA -ExecutionPolicy Bypass -File skills\secret-window\scripts\secret-window.ps1 -Config skills\secret-window\examples\bearer-token.json
```
[`examples`](skills/secret-window/examples) also covers API key headers, basic auth, JSON logins and OAuth client credentials. With the skill, Claude writes this file for you.

The window shows which host will receive the secret. Tests require HTTPS (except on localhost) and do not follow redirects.

## Use it without Claude
```powershell
powershell -NoProfile -STA -ExecutionPolicy Bypass -File skills\secret-window\scripts\secret-window.ps1 -Service my-app -Fields api_key,password
```
Add `-Check` to see which secrets exist, without showing them. Use `-SelfTest` on its own to run a test with fake values, which it removes afterwards.

## What it does not protect against
This keeps secrets out of the chat, files and logs. It is not a sandbox. Any program running as your Windows user can read that user's Credential Manager entries, including an agent with shell access. The skill tells Claude not to do that, but Windows does not enforce it. Clear your clipboard after pasting, and check whether clipboard history is on.

## License
MIT
