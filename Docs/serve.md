# Running Meshvy headless, with your phone

`meshvy serve` runs every project with no window, on a Mac mini at home or a
Linux VPS, and serves a small web app for your phone. Threads keep working
while you're away from your desk; when one asks a question, your phone gets a
notification and you answer the card there.

From the phone you can:

- see every question waiting on you, across projects, and answer it in one tap
  (a merge card asks before merging, as in the app);
- read the project chat and any thread, live, and reply;
- start a thread, and stop, retry, resolve or reopen one.

Settings, models, memory and new projects stay in the app.

## On a Mac

The app binary has the command built in:

```sh
/Applications/Meshvy.app/Contents/MacOS/Meshvy serve
```

It runs the same projects as the app, with the same API keys (from the
keychain) and the same CLI sign-ins. **Quit the app first**: two copies
running the same projects would each overwrite the other's messages. A second
`meshvy serve` on the same projects refuses to start.

To keep it running after you log out of the session you started it in, use a
LaunchAgent, `~/Library/LaunchAgents/ai.meshvy.serve.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>ai.meshvy.serve</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/Meshvy.app/Contents/MacOS/Meshvy</string>
    <string>serve</string>
    <string>--url</string><string>https://mac-mini.your-tailnet.ts.net</string>
    <string>--notify</string><string>https://ntfy.sh/a-long-random-topic</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>/tmp/meshvy-serve.log</string>
</dict>
</plist>
```

```sh
launchctl load ~/Library/LaunchAgents/ai.meshvy.serve.plist
```

The pairing link is in `/tmp/meshvy-serve.log`.

## On Linux

`meshvy-serve` is the same server without the app. Build it with Swift 6.1 or
later:

```sh
swift build -c release --product meshvy-serve
sudo cp .build/release/meshvy-serve /usr/local/bin/
```

API keys come from the environment (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`,
`GEMINI_API_KEY`, `XAI_API_KEY`, `OPENROUTER_API_KEY`). Vendor CLIs
(`claude`, `codex`, `agy`, `grok`) work if they are installed and signed in
as the user the server runs as.

Projects live in `~/.local/share/Meshvy/Projects`. Copy a project's folder
from a Mac's `~/Library/Application Support/Meshvy/Projects` to move it, and
make sure its folders (the repositories it works in) exist at the same paths,
or edit `folders` in its `project.json`.

A systemd unit, `/etc/systemd/system/meshvy.service`:

```ini
[Unit]
Description=Meshvy
After=network-online.target

[Service]
User=meshvy
EnvironmentFile=/etc/meshvy.env
ExecStart=/usr/local/bin/meshvy-serve --url https://vps.your-tailnet.ts.net --notify https://ntfy.sh/a-long-random-topic
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

`journalctl -u meshvy` shows the pairing link.

## Reaching it from your phone

By default the server listens on `127.0.0.1:7420`, so nothing but the machine
itself can reach it. The easiest safe way to reach it from your phone is
[Tailscale](https://tailscale.com): install it on the server and the phone,
then

```sh
tailscale serve --bg 7420
```

That gives the server an HTTPS address on your tailnet, such as
`https://mac-mini.your-tailnet.ts.net`, that only your devices can open.
Pass it as `--url` so the pairing link and notifications point there.

Other ways work too: `--host` with the machine's Tailscale IP (plain HTTP,
but only over the encrypted tailnet), or HTTPS from a reverse proxy such as
Caddy in front of `127.0.0.1:7420`. Don't put it on the open internet over
plain HTTP: the pairing token would cross the network readable.

## Pairing

On start, the server prints a link like

```
https://mac-mini.your-tailnet.ts.net/#pair=Qm9…
```

Open it on the phone. The page keeps the token and drops it from the address
bar; it is never sent in a URL, only in an `Authorization` header. Then use
Share → Add to Home Screen so it opens like an app.

The token is kept in `~/.meshvy/serve-token` (readable only by you), so
phones stay paired across restarts. To unpair every phone, start once with
`--new-token`. Wrong tokens from one address are refused for ten minutes
after ten tries.

## Notifications

`--notify URL` posts to that URL whenever a project's notification settings
(Project settings → Notifications) would have shown a notification on the
Mac: a question, a thread that needs you or is ready for review, and so on.
The body is the message, with `Title`, `Click`, `Priority` and `Tags`
headers, which is [ntfy](https://ntfy.sh)'s format: subscribe to the topic in
the ntfy app and tapping a notification opens that thread. Pick a long random
topic name, since anyone who knows it can read it, or run your own ntfy
server.

## The API

Everything the phone does is plain JSON over HTTP, so a script can do it too.
Every call takes `Authorization: Bearer <token>`.

| Call | What it does |
| --- | --- |
| `GET /api/waiting` | Unanswered question cards in every project, newest first |
| `GET /api/projects` | Projects, with how many threads wait on you or are working |
| `GET /api/projects/{p}` | A project's chat and threads, with each one's status |
| `GET /api/projects/{p}/conversations/{c}` | A conversation's last 200 messages (`coordinator` is the project chat) |
| `POST /api/projects/{p}/conversations/{c}/decisions/{m}/answer` | `{"option": 0}` answers a card |
| `POST /api/projects/{p}/conversations/{c}/messages` | `{"text": "…"}` replies |
| `POST /api/projects/{p}/conversations/{c}/stop` · `retry` · `resolve` · `reopen` | As in the thread's menu |
| `POST /api/projects/{p}/threads` | `{"task": "…", "title": "…"}` starts a thread on the project's thread model |
| `GET /api/events` | Server-sent events: `change` with `{"project", "conversation"}` on every change |
