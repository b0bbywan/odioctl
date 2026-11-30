#!/bin/bash
# Checks an installed odioctl package, as root, whatever installed it (CI runs
# it after apt on Debian/Ubuntu and after pacman on Arch): the CLI, the units,
# the groups and directories, the sudoers fragment and what it grants.
#
# $1 is the fragment expected for this system's sudo:
#   classic  keeps group_plugin and %:odioctl (Debian, Raspberry Pi OS, Arch)
#   sudo-rs  plain %odioctl, no plugin (Ubuntu 26.04's default sudo)
set -euo pipefail

flavor=${1:?usage: install-check.sh classic|sudo-rs}
fragment=/etc/sudoers.d/odioctl

echo "== CLI"
odioctl --version
odioctl upgrade apply --help >/dev/null 2>&1
state=$(mktemp)
cat >"$state" <<'EOF'
{"odios": "2026.5.0", "install_mode": "image", "target_user": "odio",
 "roles": {"mpd": "2026.5.0"}, "roles_excluded": [], "features": [],
 "features_excluded": [], "release_history": ["2026.5.0"]}
EOF
# `check` only ever fetches a github.com release manifest: assert the shipped
# binary refuses a tag that escapes that path: a non-zero exit, and why.
if out=$(odioctl upgrade check --state "$state" \
	--version '../../evil' --output /tmp/upgrades.json 2>&1); then
	echo "upgrade check accepted ../../evil as a tag" >&2
	exit 1
fi
grep -q 'not a release tag' <<<"$out"
odioctl upgrade apply --dry-run --force --state "$state"
odioctl upgrade verify --state "$state" --expected-version 2026.5.0
odioctl components --state "$state" list
odioctl dac list >/dev/null

echo "== units"
for unit in odio-upgrade.service odio-check-upgrade.service odio-check-upgrade.timer \
	odioctl-web.service odioctl-web.socket odioctl-web-proxy.socket; do
	test -f "/usr/lib/systemd/user/$unit"
done

echo "== groups and directories"
getent group odioctl odio >/dev/null
stat -c '%a %U:%G' /var/lib/odio | grep -qx '2770 root:odio'
stat -c '%a %U:%G' /var/cache/odio | grep -qx '2775 root:odio'

echo "== sudoers ($flavor)"
sudo -V | head -n1
stat -c '%a %U:%G' "$fragment" | grep -qx '440 root:root'
case $flavor in
classic)
	grep -q '^Defaults group_plugin=' "$fragment"
	grep -q '^%:odioctl ' "$fragment"
	;;
sudo-rs)
	if grep -v '^#' "$fragment" | grep -qE 'group_plugin|%:'; then
		echo "classic-only syntax left for sudo-rs" >&2
		exit 1
	fi
	;;
*)
	echo "unknown flavor: $flavor" >&2
	exit 2
	;;
esac
visudo -c >/dev/null
# A setting this sudo does not know is reported on every sudo run.
out=$(sudo -n true 2>&1)
[ -z "$out" ] || { echo "sudo complains: $out" >&2; exit 1; }

echo "== grants, fresh and stale group vectors"
# Stale: what a --user manager started before the membership landed has.
id odioctl-check >/dev/null 2>&1 || useradd -m odioctl-check
usermod -aG odioctl odioctl-check
fresh=$(id -G odioctl-check | tr ' ' ',')
stale=$(getent group users | cut -d: -f3)
for groups in "$fresh" "$stale"; do
	as_user() {
		setpriv --reuid=odioctl-check --regid=odioctl-check --groups="$groups" \
			sudo -n -l "$@" >/dev/null 2>&1
	}
	as_user /usr/bin/odioctl upgrade apply --progress
	as_user /usr/bin/odioctl dac unset
	as_user /usr/bin/odioctl dac set hifiberry-dac
	if as_user /usr/bin/odioctl dac set not-in-catalog; then
		echo "groups=$groups: an argv off the list is granted" >&2
		exit 1
	fi
done

echo "install-check ($flavor): OK"
