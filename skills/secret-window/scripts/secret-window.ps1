<#
.SYNOPSIS
  Opens a small window where a person pastes secrets. They go straight to Windows Credential Manager.
  Output is limited to field names and statuses. Secret values are never printed or written to a file.
.EXAMPLE
  powershell -NoProfile -STA -ExecutionPolicy Bypass -File secret-window.ps1 -Service my-app -Fields api_key,password
.EXAMPLE
  powershell -NoProfile -STA -ExecutionPolicy Bypass -File secret-window.ps1 -Config my-app.json
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File secret-window.ps1 -Service my-app -Fields api_key,password -Check
#>
param(
    [string]$Service,
    [string]$Fields,        # comma-separated names
    [string]$Config,        # JSON file with service, fields and an optional test (see examples); no secrets in it
    [string]$ResultFile,    # also write the statuses here, for windows opened with runas
    [string]$ExpectedUser,  # DOMAIN\user; saving is blocked under any other account
    [switch]$Check,         # only report whether each secret exists
    [switch]$SelfTest       # round trip with fake values, removed afterwards
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
public static class SecretStore {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL {
        public uint Flags; public uint Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint BlobSize; public IntPtr Blob; public uint Persist;
        public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWrite(ref CREDENTIAL c, uint flags);
    [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredRead(string target, uint type, uint flags, out IntPtr c);
    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredDelete(string target, uint type, uint flags);
    [DllImport("advapi32.dll")] static extern void CredFree(IntPtr c);

    // "name@service" is a target that the Python keyring library also looks up.
    static string Target(string service, string name) { return name + "@" + service; }

    public static void Write(string service, string name, string value) {
        byte[] b = Encoding.Unicode.GetBytes(value);
        IntPtr p = Marshal.AllocHGlobal(b.Length);
        try {
            Marshal.Copy(b, 0, p, b.Length);
            CREDENTIAL c = new CREDENTIAL();
            c.Type = 1; c.TargetName = Target(service, name); c.UserName = name;
            c.Blob = p; c.BlobSize = (uint)b.Length; c.Persist = 2;
            if (!CredWrite(ref c, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
        } finally {
            for (int i = 0; i < b.Length; i++) Marshal.WriteByte(p, i, 0);
            Marshal.FreeHGlobal(p); Array.Clear(b, 0, b.Length);
        }
    }
    public static string Read(string service, string name) {
        IntPtr p;
        if (!CredRead(Target(service, name), 1, 0, out p)) return null;
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            return Marshal.PtrToStringUni(c.Blob, (int)c.BlobSize / 2);
        } finally { CredFree(p); }
    }
    public static bool Exists(string service, string name) { return !String.IsNullOrEmpty(Read(service, name)); }
    public static bool Matches(string service, string name, string value) { return String.Equals(Read(service, name), value, StringComparison.Ordinal); }
    public static void Delete(string service, string name) { CredDelete(Target(service, name), 1, 0); }
}
'@

$test = $null; $labels = @{}
if ($Config) {
    $cfg = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Config).ProviderPath) | ConvertFrom-Json
    $Service = $cfg.service; $test = $cfg.test
    $Fields = @($cfg.fields | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.name; if ($_.label) { $labels[$_.name] = $_.label } } }) -join ','
    if ($cfg.expectedUser -and -not $ExpectedUser) { $ExpectedUser = $cfg.expectedUser }
}
if ($SelfTest) { $test = $null; $Service = 'secret-window-selftest-' + [guid]::NewGuid().ToString('N'); $Fields = 'first,second' }
$names = @($Fields -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $Service -or -not $names) { Write-Output 'error: -Service and -Fields are required'; exit 2 }
if ($names | Where-Object { $_ -notmatch '^[A-Za-z0-9_.-]+$' }) { Write-Output 'error: field names may use letters, digits, _ . -'; exit 2 }
if ($Check) { foreach ($n in $names) { "${n}: $(if ([SecretStore]::Exists($Service, $n)) { 'present' } else { 'missing' })" }; exit 0 }

$account = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$allowed = (-not $ExpectedUser) -or ($account -eq $ExpectedUser)
$script:testStatus = 'not run'
if ($test) {
    $uri = $null
    if (-not [Uri]::TryCreate([string]$test.url, 'Absolute', [ref]$uri)) { Write-Output 'error: test.url is not a valid URL'; exit 2 }
    if ($uri.Scheme -ne 'https' -and -not ($uri.Scheme -eq 'http' -and $uri.IsLoopback)) { Write-Output 'error: test.url must use https'; exit 2 }
    if ($uri.Authority -match '\{|%7B') { Write-Output 'error: no placeholders in the host of test.url'; exit 2 }
    $used = @([regex]::Matches(($test | ConvertTo-Json -Depth 20), '\{\{([A-Za-z0-9_.-]+)\}\}') | ForEach-Object { $_.Groups[1].Value }) + @($test.basicAuth | Where-Object { $_ })
    $unknown = @($used | Where-Object { $names -notcontains $_ })
    if ($unknown) { Write-Output "error: the test uses unknown fields: $($unknown -join ', ')"; exit 2 }
}
$status = @{}; foreach ($n in $names) { $status[$n] = 'not saved' }

function Get-Problem([string]$v) {
    if (-not $v) { return 'empty' }
    if ($v -match '[\x00-\x1F\x7F\u200B-\u200F\u2060\uFEFF]') { return 'contains an invisible character' }
    if ($v -ne $v.Trim()) { return 'starts or ends with a space' }
    if ($v.Length -gt 1280) { return 'too long for Credential Manager (max 1280 characters)' }
    return ''
}

function Expand-Secret([string]$text, [string]$mode) {
    return [regex]::Replace($text, '\{\{([A-Za-z0-9_.-]+)\}\}', [Text.RegularExpressions.MatchEvaluator]{
        param($m) $v = [SecretStore]::Read($Service, $m.Groups[1].Value)
        switch ($mode) {
            'url'  { [Uri]::EscapeDataString($v) }
            'json' { $q = ConvertTo-Json -InputObject $v -Compress; $q.Substring(1, $q.Length - 2) }
            default { $v }
        } })
}
# Returns only a status code or an error type. Never the response body, the headers or the request.
function Invoke-SecretTest {
    foreach ($n in $names) { if ($used -contains $n -and -not [SecretStore]::Exists($Service, $n)) { return "save $n first" } }
    $resp = $null
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $q = [Net.HttpWebRequest]::Create((Expand-Secret $test.url 'url'))
        $q.Method = if ($test.method) { $test.method } else { 'GET' }
        $q.Timeout = 20000; $q.AllowAutoRedirect = $false; $q.UserAgent = 'secret-window'   # no redirects: secrets only go to the host shown
        if ($test.headers) { foreach ($h in $test.headers.PSObject.Properties) {
            $hv = Expand-Secret ([string]$h.Value) 'raw'
            switch ($h.Name) { 'Accept' { $q.Accept = $hv } 'Content-Type' { $q.ContentType = $hv } 'User-Agent' { $q.UserAgent = $hv } default { $q.Headers.Set($h.Name, $hv) } }
        } }
        if ($test.basicAuth) {
            $pair = (@($test.basicAuth) | ForEach-Object { [SecretStore]::Read($Service, $_) }) -join ':'
            if (@($test.basicAuth).Count -eq 1) { $pair += ':' }
            $q.Headers.Set('Authorization', 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair)))
        }
        if ($test.json) {
            if (-not $q.ContentType) { $q.ContentType = 'application/json' }
            $b = [Text.Encoding]::UTF8.GetBytes((Expand-Secret ($test.json | ConvertTo-Json -Depth 20 -Compress) 'json'))
        } elseif ($test.form) {
            $q.ContentType = 'application/x-www-form-urlencoded'
            $b = [Text.Encoding]::UTF8.GetBytes((@($test.form.PSObject.Properties | ForEach-Object {
                [Uri]::EscapeDataString($_.Name) + '=' + [Uri]::EscapeDataString((Expand-Secret ([string]$_.Value) 'raw')) }) -join '&'))
        } else { $b = $null }
        if ($b) { $q.ContentLength = $b.Length; $s = $q.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close() }
        $resp = $q.GetResponse()
    } catch {
        $e = $_.Exception; while ($e -and $e -isnot [Net.WebException]) { $e = $e.InnerException }
        if (-not $e) { return 'error: could not build the request' }
        if (-not $e.Response) { return "error: $($e.Status)" }
        $resp = $e.Response
    }
    $code = [int]$resp.StatusCode; $resp.Close()
    if ($code -ge 200 -and $code -lt 300) { return "$code ok" }
    if ($code -eq 401 -or $code -eq 403) { return "$code rejected" }
    return "$code unexpected"
}

$form = New-Object Windows.Forms.Form
$form.Text = "Secrets for $Service"; $form.StartPosition = 'CenterScreen'; $form.TopMost = $true
$form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false; $form.AutoScroll = $true
$form.Font = New-Object Drawing.Font('Segoe UI', 10)
$form.ClientSize = New-Object Drawing.Size(620, [Math]::Min(700, 80 + 92 * $names.Count + $(if ($test) { 60 } else { 0 })))
function Add-Label([string]$text, [int]$y) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.AutoEllipsis = $true
    $l.Location = New-Object Drawing.Point(16, $y); $l.Size = New-Object Drawing.Size(580, 22)
    $form.Controls.Add($l); return $l
}
$head = Add-Label "Windows account: $account" 12
if (-not $allowed) { $head.Text = "WRONG ACCOUNT: $account (expected $ExpectedUser)"; $head.ForeColor = 'Red' }
$rows = @{}; $y = 44
foreach ($n in $names) {
    [void](Add-Label $(if ($labels[$n]) { $labels[$n] } else { $n }) $y)
    $box = New-Object Windows.Forms.TextBox; $box.UseSystemPasswordChar = $true; $box.MaxLength = 4000
    $box.Location = New-Object Drawing.Point(16, ($y + 24)); $box.Size = New-Object Drawing.Size(470, 26)
    $btn = New-Object Windows.Forms.Button; $btn.Text = 'Save'; $btn.Enabled = $allowed
    $btn.Location = New-Object Drawing.Point(496, ($y + 22)); $btn.Size = New-Object Drawing.Size(96, 30)
    $form.Controls.Add($box); $form.Controls.Add($btn)
    $note = Add-Label 'Paste with Ctrl+V, then click Save' ($y + 54)
    $row = @{ name = $n; box = $box; button = $btn; note = $note }; $btn.Tag = $row; $rows[$n] = $row
    $btn.Add_Click({
        $r = $this.Tag; $v = $r.box.Text; $p = Get-Problem $v
        if ($p) { $r.note.Text = "NOT SAVED: $p"; return }
        try {
            [SecretStore]::Write($Service, $r.name, $v)
            if (-not [SecretStore]::Matches($Service, $r.name, $v)) { throw 'read-back mismatch' }
            $status[$r.name] = 'saved'; $r.box.Clear(); $r.note.Text = 'SAVED'
        } catch { $r.note.Text = 'NOT SAVED: Credential Manager error' }
    })
    $y += 92
}
if ($test) {
    $tb = New-Object Windows.Forms.Button; $tb.Text = 'Test'; $tb.Enabled = $allowed
    $tb.Location = New-Object Drawing.Point(16, ($y + 30)); $tb.Size = New-Object Drawing.Size(96, 30); $form.Controls.Add($tb)
    # Above the button and bold: the host is what the person must check before clicking Test.
    $tn = Add-Label "Test sends the saved values to: $($uri.Authority)" ($y + 4)
    $tn.Font = New-Object Drawing.Font($form.Font, [Drawing.FontStyle]::Bold)
    $tb.Add_Click({
        $tb.Enabled = $false; $tn.Text = "Testing $($uri.Authority)..."; $tn.Refresh()
        $script:testStatus = Invoke-SecretTest
        $tn.Text = "$($uri.Authority): $script:testStatus"; $tb.Enabled = $true
    })
}

if ($SelfTest) {
    $failed = 0
    try {
        $form.Show()
        $cases = @(
            @('first', [string][char]0x16, 'NOT SAVED: contains an invisible character'),
            @('first', ' fake', 'NOT SAVED: starts or ends with a space'),
            @('first', '', 'NOT SAVED: empty'),
            @('first', ('x' * 1281), 'NOT SAVED: too long for Credential Manager (max 1280 characters)'),
            @('first', ('x' * 1280), 'SAVED'),
            @('second', ('f' + [char]0xE9 + '$"'' \ x'), 'SAVED'))
        foreach ($c in $cases) {
            $r = $rows[$c[0]]; $r.box.Text = $c[1]; $r.button.PerformClick()
            $ok = $r.note.Text -eq $c[2]; if (-not $ok) { $failed++ }
            "$(if ($ok) { 'ok  ' } else { 'FAIL' }) $($c[2])"
        }
        $form.Close()
    } finally { foreach ($n in $names) { [SecretStore]::Delete($Service, $n) } }
    foreach ($n in $names) { if ([SecretStore]::Exists($Service, $n)) { $failed++; 'FAIL cleanup' } }
    "failed: $failed"; exit $failed
}
[void]$form.ShowDialog()
$out = @($names | ForEach-Object { "${_}: $($status[$_])" })
if ($test) { $out += "test: $script:testStatus" }
if (-not $allowed) { $out += 'error: wrong Windows account' }
$out
if ($ResultFile) { [IO.File]::WriteAllLines($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ResultFile), [string[]]$out) }
if (-not $allowed) { exit 3 }
if ($script:testStatus -notmatch '^(not run$|2)') { exit 4 }
if ($status.Values -contains 'not saved') { exit 1 }
