# stadhouder_example

A small, genuinely usable live chat room, built on the
[stadhouder](https://github.com/wvdveer/stadhouder) library - a demo of
what an application on top of stadhouder looks like, and a template for
starting a new one. Open the site in two or more browser tabs, pick a
name in each, and chat: messages, a typing indicator, and join/leave
notices all arrive in real time via long-polling.

The `ChatRoom` engine (`app/src/main.rs`) exercises the whole
`StadhouderStateEngine` surface a real application is likely to need:
connections joining and leaving (with a reason), broadcast messages, a
roster query, and a timer-driven "someone is typing" indicator that
demonstrates timer cancellation/rescheduling.

Builds and runs on both Windows and Linux. It compiles the `stadhouder`
library's `common`/`service` crate *source* into its own service binary
(Rust has no stable ABI for shipping a compiled library across toolchains
- see `tools/scripts/fetch-stadhouder.sh`), and uses a pre-built `client`
CGI binary for whichever OS it's running on.

## Layout

```
app/                  The chat app: Cargo.toml + src/main.rs (the
                      StadhouderStateEngine implementation), depending on
                      ../tools/downloads/stadhouder/src/{common,service}
site-assets/          chat.html - the browser UI, staged as the site's
                      landing page by copy-to-site.sh

tools/                Development-only tooling; nothing here ships
├── cgi-fileserver/   Local dev server: static files + real CGI execution
├── cron-sim/         Fires the staged app executable every SIMULATED
│                     minute, standing in for a real cron line
├── scripts/          Build/deploy/test glue (see below)
└── downloads/        Fetched release archives (gitignored)

dev_env/              Per-developer config overrides (only *.example committed)
site/                 Local staging area mirroring a real cPanel account
                      (gitignored; assembled by the scripts)
```

## What's in `tools/scripts/`

| Script                | Purpose                                                                |
|------------------------|-------------------------------------------------------------------------|
| `build-tools.sh`      | Builds the dev tools (cgi-fileserver, cron-sim)                        |
| `fetch-stadhouder.sh` | Downloads the stadhouder release package for this host OS              |
| `stage-stadhouder.sh` | Unpacks it into `tools/downloads/stadhouder/`                          |
| `fetch-keyscarf.sh`   | Downloads the KeyScarf release archive for this host OS                |
| `stage-keyscarf.sh`   | Unpacks the archive and overlays it onto `site/`                       |
| `copy-to-site.sh`     | Stages the app binary + the pre-built stadhouder `client` into `site/` |
| `start-site.sh`       | Serves `site/public_html` at `http://127.0.0.1:8080`, starts cron-sim  |
| `system-test.sh`      | Curl-driven smoke test of the chat protocol                            |

`fetch-stadhouder.sh` defaults to stadhouder's own release location, which
may not be published yet; point `dev_env/stadhouder.conf` (from its
`.example`) at a locally built package instead - see that file. Likewise
`fetch-keyscarf.sh` defaults to the official GitHub release; override via
`dev_env/keyscarf.conf`.

## Development quick start

```sh
tools/scripts/fetch-stadhouder.sh
tools/scripts/stage-stadhouder.sh

tools/scripts/build-tools.sh        # dev server + cron-sim
cd app && cargo build && cd ..

tools/scripts/copy-to-site.sh app/target/debug/stadhouder-example

# Identity provider: install KeyScarf into the site. Its wizard (at
# /keyscarf/setup/setup.html once the site is up) needs a disposable
# MySQL database to point it at.
tools/scripts/fetch-keyscarf.sh
tools/scripts/stage-keyscarf.sh
```

Then create `site/stadhouder/cfg/stadhouder.conf` (the `stadhouder/`,
`stadhouder/cfg/` and `stadhouder/state/` directories already exist once
`start-site.sh` has run once):

```
TEST_ENV=true
COOKIE_NAME=keyscarf_session
USER_ID_URL=/cgi-bin/keyscarf/api_session_check
USER_ID_JSON=data.id
```

(A missing config file is also valid - the app then trusts whatever name
a visitor types into the join screen, with no real identity check. The
above wires it up to a locally staged KeyScarf instead, the same way the
stadhouder repo's own test harness does.)

```sh
tools/scripts/start-site.sh         # serve http://127.0.0.1:8080
```

Open **http://127.0.0.1:8080/** in a couple of browser tabs and chat.

```sh
tools/scripts/system-test.sh        # in another terminal
```

Smoke check: `curl --data '{"kind":"status"}' http://127.0.0.1:8080/cgi-bin/stadhouder/client`
answers `{"ok":true,...,"data":{"service":"stadhouder",...}}` (the protocol's
own name - a fixed string from the stadhouder library, not this app).
