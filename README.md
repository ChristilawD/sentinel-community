# Sentinel — battery-backed homelab watchdog

A tiny watchdog that lives on an **old Android phone** and watches your
homelab for you. Every 2 minutes it pings your router, server, NAS —
whatever you list — and checks HTTP endpoints. When something goes
down (and stays down for two checks in a row), you get an
[ntfy](https://ntfy.sh) push notification. When it recovers, you get
one more. No repeat spam while it's down.

**Why a phone?** Because it has a battery. Your monitoring stack
(Grafana, Uptime Kuma, Beszel…) all runs on the very machines it
watches — when the server dies or the power blips, the watcher dies
with it and you hear nothing. A retired phone in a drawer sips power,
rides out outages on its battery, and is still awake to tell you the
router just vanished. It watches the things that watch everything
else.

It runs as a supervised deployment under
[HomeDroid](https://github.com/) on the phone, so it restarts itself
after a reboot — proven on a Galaxy Note 9, including a full reboot
test. But Sentinel itself is one POSIX shell script with no
dependencies beyond `curl` and `ping`: it also runs in Docker or on
any Linux box / Raspberry Pi.

## How it behaves

- Checks every `INTERVAL` seconds (default 120)
- A target is declared **DOWN** after `FAIL_THRESHOLD` consecutive
  failed checks (default 2) → one high-priority notification
- First successful check after that → one "is back" notification
- Healthy targets are silent; state lives in small files so restarts
  don't re-alert
- Announces itself ("Sentinel online") on every start, so a reboot
  you didn't expect is also a notification

## Prerequisites

- [ ] An old Android phone (anything that still holds a charge;
      Android 10+ known good) **or** any Linux/Docker host
- [ ] The phone on your LAN Wi-Fi, ideally with a **static/reserved
      IP** so you can always reach its dashboard
- [ ] The [ntfy app](https://ntfy.sh) on your main phone (or use
      your own ntfy server)
- [ ] A list of what to watch: router, server, NAS, Pi, dashboards…

> ⚠️ **Old-phone battery safety.** Inspect the battery first: if the
> phone is swollen, the screen is lifting, or it gets hot while
> charging, retire it properly — don't run it 24/7. Use the charge
> limit / battery-protection setting if the phone has one (80% is
> plenty), keep the screen off, and give it some air. A watchdog is
> no good if it's a fire hazard.

## Setup — HomeDroid on the phone (the proven recipe)

### 1. Install HomeDroid

- [ ] Install the HomeDroid app on the old phone and open it
- [ ] Note the dashboard address it shows (`http://<phone-ip>:8800`)
- [ ] In your router, reserve that IP for the phone's MAC address
- [ ] In Android settings, exempt HomeDroid from battery
      optimization ("Never sleeping apps" / unrestricted battery),
      or Android may doze it and checks will stall
- [ ] Turn on **Wake on LAN** if you want the phone to also wake
      your server later

#### Battery guard — do this one, it matters

A Sentinel phone lives plugged in 24/7, and an old lithium battery
held at 100% charge around the clock ages fast: swelling, heat, and
a much shorter safe life. HomeDroid's **Battery guard** module caps
the charge level so the battery rests at a partial charge instead —
the phone still has plenty of reserve to ride out an outage, without
cooking itself the other 99% of the time.

- [ ] In the HomeDroid dashboard (`http://<phone-ip>:8800`), open
      **Modules**
- [ ] Find **Battery guard** and enable it (install it first if it
      shows as not installed)
- [ ] Set the charge limit to **80%** — a good balance of outage
      reserve vs. battery longevity
- [ ] Leave the phone plugged in; Battery guard manages the rest.
      Expect the charge level to hover at or below the limit rather
      than sitting at 100%
- [ ] Verify after an hour or so: battery level at/below the limit,
      phone cool to the touch, Sentinel still checking on schedule

No Battery guard module on your build? Use the phone's own battery
protection instead (Samsung: *Settings → Battery → Battery
protection → Maximum (80%)*; Pixel: *Adaptive charging / charge
limit*). Either way, don't run an old phone at a constant 100% —
and re-check the battery for swelling every few months regardless.

### 2. Configure Sentinel

- [ ] Copy `sentinel.conf.example` to `sentinel.conf`
- [ ] Set `NTFY_TOPIC` to a long, unguessable string — on public
      ntfy.sh the topic is a shared secret: anyone who knows it can
      read your alerts and send fake ones
- [ ] Edit the `TARGET=` lines to your LAN: name, type (`ping` or
      `http`), address. Example:

  ```
  TARGET=router|ping|192.168.1.1
  TARGET=server|ping|192.168.1.10
  TARGET=dashboard|http|http://192.168.1.10:8080/
  ```

### 3. Create the deployment

HomeDroid deployments run in an Alpine userland. Sentinel needs
`curl` (and `ping`, which is usually already there). This exact
recipe is the one proven in production:

- [ ] Open the HomeDroid dashboard → **Deployments → New**
- [ ] Name: `Sentinel`
- [ ] Upload `sentinel.sh` and `sentinel.conf`
- [ ] Runtime: **Python** (yes, really — it's the runtime that gives
      you a shell + apk; the script itself is plain `sh`)
- [ ] Build command: `apk add --no-cache curl`
- [ ] Start command: `sh sentinel.sh`
- [ ] Port: `8899` (dummy — Sentinel doesn't listen; HomeDroid just
      wants a number)
- [ ] Deploy, then watch the deployment log: you should see
      `sentinel starting` and a check line per target

### 4. Subscribe to alerts

- [ ] Install the ntfy app on your main phone
- [ ] Subscribe to your topic (same string as `NTFY_TOPIC`; server
      `ntfy.sh` unless you self-host)
- [ ] You should already have the "Sentinel online" notification
      from step 3

### 5. Test it

- [ ] **Test notification:** stop the deployment, run
      `sh sentinel.sh --test-notify` (or just restart it and watch
      for "online")
- [ ] **Down alert:** temporarily point a target at a dead address
      (e.g. `192.168.1.250` if nothing lives there), or stop a
      service you watch. Within ~2 cycles (default ≤4 minutes) you
      should get one DOWN alert — and no repeats
- [ ] **Recovery:** fix the target; next cycle brings "is back"
- [ ] **Reboot test:** reboot the phone. HomeDroid should bring the
      dashboard and the Sentinel deployment back on its own, and
      you'll get a fresh "Sentinel online" — that's your proof it
      survives power blips unattended

## Alternative: Docker (Pi / server)

No spare phone? Same script, containerized. You lose the battery,
but it still watches from a different box than your main stack.

- [ ] `cp sentinel.conf.example sentinel.conf` and edit it
- [ ] `docker compose up -d --build`
- [ ] `docker logs -f sentinel` to watch checks
- [ ] Subscribe to the topic as in step 4 above

Host networking is used so ping/HTTP see your LAN as the host does.

## Alternative: plain Linux / systemd

- [ ] Copy `sentinel.sh` + `sentinel.conf` somewhere, e.g.
      `/opt/sentinel/`
- [ ] Make sure `curl` and `ping` are installed
- [ ] Run it under systemd:

  ```ini
  # /etc/systemd/system/sentinel.service
  [Unit]
  Description=Sentinel homelab watchdog
  After=network-online.target

  [Service]
  WorkingDirectory=/opt/sentinel
  ExecStart=/bin/sh /opt/sentinel/sentinel.sh
  Restart=always
  RestartSec=10

  [Install]
  WantedBy=multi-user.target
  ```

- [ ] `systemctl enable --now sentinel`

## Configuration reference

Full annotated example: [`sentinel.conf.example`](sentinel.conf.example).
Environment variables override the file.

| Setting | Default | Meaning |
|---|---|---|
| `NTFY_SERVER` | `https://ntfy.sh` | ntfy server (self-hosting supported) |
| `NTFY_TOPIC` | — (required) | Alert topic; treat as a password |
| `NTFY_TOKEN` | empty | Access token for protected topics |
| `INTERVAL` | `120` | Seconds between check cycles |
| `FAIL_THRESHOLD` | `2` | Consecutive failures before DOWN alert |
| `SENTINEL_NAME` | `Sentinel` | Name in notification titles |
| `TARGET=name\|type\|addr` | — | One per target; `ping` or `http`; optional 4th field = expected HTTP status |

Useful modes: `sh sentinel.sh --once` (single cycle),
`--test-notify`, `--check-config` (validate and print config).

State files (`state/<name>.state`, `state/<name>.fails`) and
`sentinel.log` are written next to the working directory
(`$SENTINEL_HOME` if set).

## Security notes

- **LAN only.** Sentinel makes outbound connections (ntfy) and checks
  LAN addresses. Nothing listens; never port-forward anything for it.
  Keep the HomeDroid dashboard itself off the internet too.
- **Your ntfy topic is a shared secret** on the public server. Make
  it long and random, don't commit your real `sentinel.conf` to a
  public repo (it's in `.gitignore`), and consider
  [self-hosting ntfy](https://docs.ntfy.sh/install/) with auth +
  `NTFY_TOKEN` if you want it fully private.
- Alerts reveal hostnames/IPs of your LAN to whoever can read the
  topic — another reason the topic stays secret.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| Deployment log: `curl: not found` | Build command missing — set `apk add --no-cache curl` and redeploy |
| Deployment serves files instead of running | Runtime auto-detected as static — set runtime **Python**, start `sh sentinel.sh` |
| No notifications | Topic mismatch between config and app; check `--test-notify`; confirm phone has internet (ntfy is outbound HTTPS) |
| Checks stall / gaps in log | Android battery optimization dozing HomeDroid — set it to never sleep / unrestricted |
| Dashboard unreachable sometimes | Wi-Fi doze or IP changed — reserve the phone's IP; check it's on the main SSID, not a guest/IoT network that can't see your targets |
| Target always DOWN but it's up | It may drop ICMP (some PCs/firewalls do) — use an `http` check against a real service instead of ping |
| DOWN alert for a brief reboot | Raise `FAIL_THRESHOLD` to 3, or accept it — that's the watchdog doing its job |
| Config errors on start | Run `sh sentinel.sh --check-config`; errors name the exact key/line |

## Tests

```sh
sh tests/test_sentinel.sh
```

Spins up a fake ntfy endpoint and verifies threshold alerting, no
repeat alerts, recovery, silent-when-healthy, and config validation.

## License

MIT — see [LICENSE](LICENSE).
