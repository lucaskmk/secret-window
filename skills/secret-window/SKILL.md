---
name: secret-window
description: Collect API keys, passwords or tokens from the user on Windows without seeing them. Opens a local paste window that saves to Windows Credential Manager and can test the credential against any HTTP API on the spot. Use whenever a task needs a secret the user has not stored yet, instead of asking for it in chat, a terminal prompt or a .env file.
---

# secret-window

The user pastes the secret into a window. You only learn whether it was saved and whether the test passed.

## Rules
- Never ask for a secret in chat. If the user pastes one there, recommend rotating it.
- Never read a stored value back, print it, or put it in a file, command line or log.
- A test that uses the secret prints only status codes, counts or true/false.
- After a 401 or 403, stop and tell the user. Repeated attempts can lock the account.

## Steps
`<skill>` is the folder that holds this file.

1. Choose a service name (usually the app's name) and field names such as `api_key`.
2. Find out which Windows account will run the code. Credential Manager is per account.
   Secrets have one line and at most 1280 characters. PEM or SSH keys and JSON key files do not fit: tell the user, and let them place the file themselves.
   Run `-Check` first. If a field is `present`, ask before you open the window to replace it.
3. Same account as this session: tell the user a window will open, then run this in the background, since it waits until they close it:
   ```powershell
   powershell -NoProfile -STA -ExecutionPolicy Bypass -File "<skill>\scripts\secret-window.ps1" -Service my-app -Fields api_key,password
   ```
   It prints `name: saved` or `name: not saved`. Exit code 0 means every field was saved.
4. To let the user test on the spot, write a small JSON file and pass `-Config file.json` instead of `-Service` and `-Fields`. Start from the closest file in `<skill>\examples`: bearer token, API key header, basic auth, JSON login or OAuth client credentials.
   - Write `{{field}}` where a saved value goes. Never put a real secret in the file.
   - Take the URL from the provider's official documentation. Pick a read-only endpoint, or the login itself.
   - Tell the user which host, method and path will receive the secret. The window shows them too. Never use an endpoint that creates or publishes something.
   - The output gains a line such as `test: 200 ok`, `test: 401 rejected` or `test: not run` (also when a value was saved after the last test). Exit code 4 means that the test failed.
   - A 200 proves only that the endpoint accepted the request. Some APIs return 200 with an error in the body, which the window does not show.
5. Another account, such as the one behind a scheduled task: give the user this command to run. They type that account's password at the `runas` prompt. The script's path must have no spaces and be readable by that account.
   ```powershell
   runas /user:DOMAIN\user "powershell -NoProfile -STA -ExecutionPolicy Bypass -File C:\path\secret-window.ps1 -Service my-app -Fields api_key -ExpectedUser DOMAIN\user"
   ```
   `-Config` works here too. You do not see that window's output, so add `-ResultFile C:\path\result.txt` (statuses only) and read that file after the user closes the window.
6. To check later, as the same account, run the script with `-Check`. It prints `present` or `missing`.
7. Remind the user to clear the clipboard: `Set-Clipboard -Value ' '`.

## Using the secret in code
Python, with `pip install keyring`:
```python
import keyring
api_key = keyring.get_password("my-app", "api_key")
```
Other languages: read the generic credential with target `api_key@my-app`. The value is UTF-16LE.
