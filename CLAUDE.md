# odioctl — notes for contributors (human or AI)

System control for odio: `odioctl upgrade|components|dac|web|pwa-url`.
Extracted from odios' `installer/ansible/roles/upgrade/files/odio_upgrade.py`,
since rewritten in Go.

## Rules of the house

- **Go, stdlib only.** `go.mod` requires nothing (hence no `go.sum`); a
  dependency is a decision, not a convenience. The package ships
  as per-arch `.deb`s on apt.odio.love for a Raspberry Pi appliance (armhf is
  GOARM=6 so one binary runs from the Zero up). Subprocesses (`curl | bash`,
  `sudo -n`, `systemctl --user`) stay exec'd.
- **No legacy from before odioctl; its own, yes.** Nothing of the
  `odio-upgrade` era: no backfill of rc1–rc3 shapes, no dpkg reconstruction, no
  `odio-upgrade` compat CLI — `state.Parse` refuses those as `*SchemaError`
  (exit 2). But a state.json an earlier odios wrote in odioctl's time is read,
  what it lacks given the value it meant: a missing `audioserver` is
  `pulseaudio`, the only server there was; missing MPD paths are `""`,
  install.sh's defaults.
- **state.json's schema is odioctl's, spelled once: `state.State`.** Its tags
  are the keys, `state:"optional"` what an earlier odios did not write (the
  value `defaults()` gives), and a run is the same struct without the history.
  odios' `write_state.yml` pipes what its run installed to `odioctl state
  record` (`state.ParseRun`, strict: a field odioctl does not know is
  refused), which keeps the release history and the file's 0660 (the postinst owns `/var/lib/odio` 2770 and `/var/cache/odio`
  2775, root:odio); `read_state.yml` reads it back through `odioctl state show`,
  normalized. The web UI's toggles write it too (`state.Write`). A re-run
  never prompts, so `apply` hands install.sh back what it asked at install
  (`AUDIOSERVER`, `MPD_MUSIC_DIRECTORY`, `MPD_CONF_PATH`); the paths end up in
  its extra-vars JSON run as root, hence `state.validPath` on both sides.
- **The login banner is `odioctl motd`**, not odios' shell script: it reads
  upgrades.json through `upgrade.ReadReport` like everything else, where the
  script spawned a python3 at every login. odios keeps only the `~/.profile`
  hook. It never fails (exit 0): what is missing is left out.
- **Test seams are explicit**: swappable package vars (`manifest.Fetch`,
  `upgrade.runInstall`, `upgrade.runDisable`, `upgrade.fetchRelease`,
  `upgrade.RunRetry`/`RunStale`/`RunRetryMax`, `dac.RebootFlag`) and injected
  funcs (`web.Runners`). odio-api is a peer, not a seam: tests point
  `Config.OdioAPI` at an `httptest` fake of it.
  Tests live in the package they test and swap the seam with `t.Cleanup`;
  never reach around a seam to mock deeper.
- **The `cli` package only parses argv.** Command behavior lives in the owning
  package as `RunX(stdout, stderr, …) int` funcs (`upgrade.RunCheck`,
  `dac.RunSet`, `components.RunList`).
- **Keep stdout strings of `upgrade apply/check` stable** — odios CI greps
  them (`smart-upgrade: …`, `Upgrading to … via …`, `(dry-run, not invoking)`).
- **The DAC block goes first in config.txt**, before the file's own overlays:
  `vc4-kms-v3d` disables snd_bcm2835's legacy HDMI card, and a `dtparam=audio=on`
  after it brings that dead card back for PulseAudio to pick (vchi timeouts).
  The firmware loads a HAT's EEPROM overlay before config.txt; the block's
  empty `dtoverlay=`, ahead of any other directive, suppresses it, so the
  DAC picked is the only one loaded and `dtparam=` lands on the base DTB.
  The block only ever says `audio=off`. The Pi's own audio is not a
  catalog entry: Reset gives the file back (`dac.Onboard` is only how an
  `audio=on` reads, 0.4.0's onboard block included).
- **`data/sudoers/odioctl` is generated** from `dac.Catalog` by
  `go generate ./dac` (one explicit line per DAC id, no wildcards).
  Re-run it after touching the catalog; `dac/sudoers_test.go` fails on drift.
- `odioctl web` is **socket-activated**: the sockets are the units that get
  enabled, and systemd passes those running from fd 3 on (`sd_listen_fds`,
  see `web.SystemdListeners` — hand-rolled, no go-systemd for fifteen lines).
  `odioctl-web.socket` holds port 8021, `odioctl-web-proxy.socket` a Unix
  socket at `%t/odioctl-web.sock`, mode 0600, for odio-api's reverse proxy;
  odios enables one or both, and is moving to the proxy alone. The service
  has no `Requires=` on either and runs `--systemd-only`: with no fd passed
  it exits 2 instead of binding, so a bare `systemctl start` cannot reopen
  8021. Without that flag it binds for itself (`--bind`/`--port`, plus
  `--socket` for the Unix one), so the dev loop is unchanged.
- Privilege model: `odioctl web` runs as the odios target user (systemd --user)
  and edits state.json directly; only `config.txt` writes escalate through
  `sudo -n odioctl dac set <id>` / `dac unset`. The reboot the DAC change
  waits for ("Reboot now" on its banner, `POST /reboot`) is `systemctl
  reboot` as that user: odios' polkit rule (`10-allow-shutdown.rules`) lets
  the target user reboot through logind, no sudo, no D-Bus library — the
  same grant odio-api's power buttons use. That POST is answered *before*
  it runs (`handler.reboot`, not `h.form`): odio goes down the moment
  logind takes the request, the connection with it, so the notice must be
  on the wire first; a refusal shows on the banners through the stream
  (`App.RebootError`). Upgrades are never run by the
  web process, nor started or watched by it: odio-api owns the run
  (`upgrade/odioapi.go`). "Apply now" is `POST /upgrade/start` to odio-api
  (`upgrade.StartRun`, its 409 being "already running"), and that
  token-checked POST is the only place a run is ever asked for — a render
  observes. odio-api tracks `odio-upgrade.service` whoever started it (its
  own button, a shell) and relays the progress odios' `odio_progress`
  callback streams to its socket; `odioctl web` subscribes once, from
  startup (`App.Follow`), to its `/events?types=upgrade.info,upgrade.progress`
  on lo (`Config.OdioAPI`, never through the browser: the card stays our
  markup, port 8021 too), each connection starting from `GET /upgrade`'s
  run (`upgrade.FollowRun`), and only once `GET /server` says the upgrade
  backend is on (`backends.upgrade`; off, nothing is subscribed to and the
  card says so). It reconnects across odio-api's own restart
  (an upgrade of it, mid-run) keeping the run as it was, and only after
  `RunStale` calls it unknown, at once while it never answered (no run to
  keep): no Apply button then, nothing says whether one is on. Before that
  first word the card says "Reaching odio-api…", not that it is not
  answering. Retries are `RunRetry` while an outage is young, then double
  up to `RunRetryMax` (from the first one when the backend is off: only a
  restart of odio-api changes it). Mid-run, odio-api's keepalive (sent
  after 30s without an event) re-reads `GET /upgrade`: a missed end cannot
  pin the card. `web` keeps the policy: a run leaving `running` is its end
  (note, and the `components` rows it installed), even when an outage
  hid it; a `failed` one says what failed when its playbook's `end` line
  did (odios' `odio_progress`: the step and the first failed task, relayed
  as `upgrade.progress`, before a unit's end or after a shell's), "Failed."
  without one — never asked of systemd, which may hold another run's.
  The playbook's last step re-runs `check`, so upgrades.json settles by itself.
- **Two groups, on purpose.** `odio` is odios' state group (read/write on
  `/var/lib/odio`), and odios puts the installing user in it too. `odioctl` is
  the one the sudoers fragment grants root to, created empty by the postinst
  and joined only by the target user. Never key a sudoers rule on `odio`:
  that would make every state reader a root user. Rules say `%:odioctl`
  (`group_plugin=system_group.so`): matched against `/etc/group`, not the
  caller's group vector, which a `--user` manager started before the
  membership landed never has. sudo-rs has no plugin but reads `/etc/group`
  itself: the postinst rewrites the fragment to plain `%odioctl` there. `apply --progress` sets `XDG_RUNTIME_DIR` to
  the target user's itself, sudo's `env_keep` is not relied on.
- **upgrades.json is the contract with odio-ui and `upgrade apply`.** `check`
  sets `upgrade_available` on a version bump, on `pending_components`
  (enabled-but-not-installed, see `components.Pending`) *or* on
  `pending_removals` (disabled-but-installed, `components.RemovalsOf`); the
  web UI calls `upgrade.Refresh` after every toggle (from the cached
  manifest, fetching only when nothing is cached for the target tag — a
  toggle is not a network check, and a cache is never re-stamped with
  another tag) so the badge lights up and `apply` does not refuse.
  The `Report` struct's field order and json tags are the wire format.
- **A disable waits for `apply`, like an enable.** The toggle only adds the
  exclusion: a role in both `roles` (its version) and `roles_excluded` is
  `Removing`, a feature likewise; re-enabling just clears it. `apply`
  gathers the removals before any run and hands them to odios'
  `disable.yml` (stop the units, the role's hook, replay odio_api), from
  the target release's archive (`manifest.ArchiveURL`, named as odios'
  `release.yml` does), downloaded and extracted into a temp dir
  (`upgrade.fetchRelease`, stdlib, `os.Root`: only files and directories,
  nothing out of it — it runs as root): `target_user` and the names only,
  odios derives the rest from state.json, so a removal must stay in
  `roles`/`features` until it ran. One order: the disable first, then
  install.sh, never for a removal alone. On success odioctl, not
  odios, drops the removed names from state.json (a role's features with
  it, not excluded) and refreshes upgrades.json; on failure they stay
  pending. The names are checked (`componentName`): they end up in a path
  odios reads as root.
- **The catalog is the target manifest's `catalog`, and only it**
  (`components.roleInfo`/`featureInfo`): the roles, their version
  (`Manifest.RoleVersion`), their features (nested under their parent),
  description, group, opt-in, required and archs come from the release, so a
  new odios role or feature needs no odioctl release. The manifest's `roles` is
  there for the odioctl that predate this and is never read: what odios holds
  out of its catalog (`<role>_catalog: false`, pipewire) does not ship here. Only `Actions` are odioctl's (`roleActions`/`featureActions`).
  The label is the catalog's too, the name capitalized when it has none
  (`components.nameLabel`: shairport_sync reads Shairport-sync). Without a cached
  manifest (no check yet) what state.json names is listed and nothing toggles:
  nothing says what is required. The tests' catalog is `components/release_test.go`.
  A role whose `archs` exclude this odio's (`components.arch`, from GOARCH) is
  hidden unless state.json's `roles` has it, and cannot be enabled.
- **The audio server is a choice, not two roles** (`components.AudioserverOf`):
  state.json's `audioserver` picks pulseaudio or pipewire, neither is listed
  nor toggled as a role (`components set audioserver NAME`, the select heading
  the web's Audio group). PulseAudio is always offered, PipeWire once the
  catalog lists it, and whichever is picked or installed here, so an odio can
  always go back. Another server installed than the picked one is a switch:
  pending (`role:<picked>`), and `apply` then runs every role.
- **The target release is decided in one place: `check`.** `apply` never picks
  a release of its own on odio (`odio-upgrade.service` is a frozen sudoers
  argv, no `--version`), it follows upgrades.json — read once through
  `upgrade.ReadReport`, the only decoder of that file, and no report means
  nothing to apply (only `--force`/`--version` run without one). Where that
  file lives is `state.UpgradesPathFor(statePath)` for `check`, `apply` and
  `web` alike, so a custom `--state` never splits them. A test odio is steered by
  pointing `check` at a pre-release — `--version pr-84` or
  `ODIOCTL_ODIOS_VERSION` (`/etc/default/odioctl`, wired into both `--user`
  units: the web process refreshes upgrades.json on every toggle). Never add a
  *release* URL override reachable from the environment — the tag is interpolated into
  a `b0bbywan/odios` release path, which is what keeps a rogue value to picking
  another odios release instead of a manifest of its own; `manifest.IsReleaseTag`
  is that boundary and `apply` re-checks it, because upgrades.json is
  group-writable and its tag ends up in a `curl … | bash` run as root. The tag
  and the version are two strings: `pr-84` publishes `2026.7.0rc2-9-gcad916c`,
  hence `target_tag` next to `latest` in upgrades.json.
- **The web UI is server-rendered HTML over htmx, the way odio-api's is** —
  no JSON API, no script of our own. `web/static/htmx.min.js` and
  `htmx-sse.js` are odio-api's copies (same version, keep them so). The
  body opens `GET /events` (`sse-connect`) on load and keeps it. The page
  is the `web.sections` table — `banners`, `upgrade`, `components`, `dac`,
  each a name, a template `<name>.gohtml` and a view func — rendered in that
  order by `RenderPage` and sent as named events by the stream: all of them
  on connect, then only what a change named. Every mutation ends in
  `Changes.Changed(names…)`, which marks those names dirty on every
  `Subscriber` (one per stream): a section's name, or `modal-<key>` for the
  modal of a finished action. Each section's root carries
  `sse-swap="<name>" hx-swap="outerHTML"` and replaces itself; a modal
  listens to its own id, so only a page showing it takes its end. Name what
  a change touches and nothing more: an unrelated section re-sent resets
  what the user was doing in it (the DAC select). Forms are `hx-post` with
  `hx-target="#notice"`, nothing else (no script, no page): the answer to
  a POST is the notice alone (`web.RenderNotice`: the ok/err banner, and an
  action's modal out of band into `#modal`), the state follows on the
  stream. `GET /` is the only page render. Never put `hx-target`/`hx-swap` on an ancestor of a
  section: htmx inherits them and the stream's swaps would follow. Markup
  lives in `web/templates/*.gohtml` (`html/template`: composition via
  `{{range}}`/`{{if}}`/`{{template}}` stays in the templates, Go builds view
  models only, escaping is the engine's), styling in `web/static/style.css`
  which hand-mirrors odio-ui's look (go-odio-api: forest zinc palette, lime
  accent) so both pages on odio feel like one product — keep it in sync,
  no Tailwind. No redirects, no query-string state. Every URL in the
  templates is relative to the page's `<base href>` (never `/…`): odio-api
  serves the page under `/ui/admin/`. The one exception is the logo's link
  to odio-ui, derived from odio-api (`web.uiLink`): `/ui` on its origin
  through the proxy, else the browser's host at `Config.OdioAPI`'s port.
  `X-Forwarded-Prefix`/`-Host`/`-For` are
  believed on the Unix socket only (`web.originOf`, tagged per connection by
  `markProxied`), never on port 8021, where the page stays as it was.
- **`components.Action` = a command odio runs for the user**, so nobody
  needs a shell on it. `Argv` lives in odioctl's action tables and is never built from the
  request — only `{host}` (the name the browser reached odio by, so an
  OAuth callback lands here) and `{home}` (the target user's home: argv runs
  without a shell, so a `~` would stay literal) are substituted. The web
  process runs it as the target user (no sudo) and does *not* wait for it:
  such a command prints a URL and then keeps running until the user has
  followed it, so odioctl reads stdout only until the `https://` link. The
  output comes back in a modal: the POST response carries it and `Close` is a
  link to `/`, so it shows once. What persists is the row's own link while
  the process lives, then a Done badge or the failure with its exit code —
  the stream swaps the row and the modal in on the exit. Offered for
  installed components only. qbzd's `login` is the first one: it prints its
  Qobuz URL, then holds a one-shot listener for 300s waiting for the browser
  to come back to `{host}`. Tidal's runs upmpdcli's own `get_credentials.py`,
  whose link is followed on any device — no callback, hence `{home}` for the
  credentials path and no `{host}`. upmpdcli's `qobuz-init-oauth.py` prints
  the sign-in page twice (`LinkSkip` drops the localhost one) and exits,
  upmpdcli's port 49149 taking the redirect — hence `LinkOutlivesRun`: the
  link stays on the row, a Done badge would claim a login nobody has done.

## Dev loop

```
make lint    # gofmt + go vet
make test    # go test ./...
go run . web --bind 127.0.0.1 --state /tmp/state.json --config /tmp/config.txt
make deb     # cross-compiles amd64/armhf/arm64 and packages via nfpm
make arch    # Arch .pkg.tar.zst for x86_64/aarch64, same nfpm.yaml
```

## Layout

`versions`, `state`, `manifest`, `netinfo`, `fsutil`, `procutil`, `components`,
`dac` (+ `dac/gen`, the sudoers generator), `upgrade` (check/apply/verify),
`motd` (the login banner), `web`
(config, app — what the handlers hold — and one file per thing that lives
between requests: changes, actions, upgrades; components and dac for the
writes; render, server, socket + `templates/`, `static/`),
`cli`, `main.go` — that is also the import order, no cycles. `config/` holds
the ldflags-injected version. `data/` (systemd --user units, sudoers),
`debian/` (postinst, copyright — nfpm.yaml is the package recipe, for both
packagers), `packaging/arch/` (sysusers.d/tmpfiles.d: what the postinst does,
for the Arch package), `packaging/install-check.sh` (what CI asserts on an
installed package, after apt or pacman: CLI, units, groups, sudoers grants).
