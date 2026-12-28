#!/bin/bash
# Offline tests for the usbkey scripts (no root, no real devices needed).
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
FAILED=0

pass() { echo "ok   - $*"; }
fail() { echo "FAIL - $*" >&2; FAILED=1; }
check() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then pass "$msg"; else fail "$msg"; fi; }

# ---------------------------------------------------------------------------
# 1. usbkey-check (standalone PAM gate script), paths rewritten to a sandbox
# ---------------------------------------------------------------------------
mkdir -p "$TMP/check/etc" "$TMP/check/run/usbkey" "$TMP/check/dev/disk/by-uuid"
cp "$ROOT/src/lib/usbkey-check" "$TMP/check/check"
sed -i "s#/etc/usbkey#$TMP/check/etc#g; s#/run/usbkey#$TMP/check/run/usbkey#g; s#/dev/disk/by-uuid#$TMP/check/dev/disk/by-uuid#g" "$TMP/check/check"
C="$TMP/check/check"
E="$TMP/check/etc"; R="$TMP/check/run/usbkey"; D="$TMP/check/dev/disk/by-uuid"

check "check: fails when not enrolled" bash -c "! sh '$C'"
printf 'TEST-0000\n' >"$E/uuid"
: >"$E/enabled"
check "check: fails without the key mark" bash -c "! sh '$C'"
printf 'TEST-0000\n' >"$R/present"
check "check: fails when the device node is missing" bash -c "! sh '$C'"
: >"$D/TEST-0000"
check "check: succeeds with enabled + uuid + mark + device" sh "$C"
printf 'TEST-9999\n' >"$R/present"
check "check: fails on a mark for a different UUID" bash -c "! sh '$C'"
printf 'TEST-0000\n' >"$R/present"
rm -f "$E/enabled"
check "check: fails when disabled" bash -c "! sh '$C'"
: >"$E/enabled"
rm -f "$R/present"
ln -s /dev/null "$R/present"
check "check: fails on a symlinked mark" bash -c "! sh '$C'"

# ---------------------------------------------------------------------------
# 2. PAM apply/strip (common helpers) in a sandbox
# ---------------------------------------------------------------------------
export USBKEY_PAM_DIR="$TMP/pam"
mkdir -p "$USBKEY_PAM_DIR"
printf '#%%PAM-1.0\nauth       required pam_unix.so\naccount    required pam_unix.so\n' >"$USBKEY_PAM_DIR/omarchy-lock-password"
printf '#%%PAM-1.0\nauth       include      greetd\naccount    include      greetd\n' >"$USBKEY_PAM_DIR/omarchy-login"
printf '#%%PAM-1.0\nauth       required pam_fprintd.so\naccount    required pam_unix.so\n' >"$USBKEY_PAM_DIR/omarchy-lock-fingerprint"
cp "$USBKEY_PAM_DIR/omarchy-lock-password" "$TMP/orig-password"
cp "$USBKEY_PAM_DIR/omarchy-login" "$TMP/orig-login"
cp "$USBKEY_PAM_DIR/omarchy-lock-fingerprint" "$TMP/orig-fingerprint"

# shellcheck source=/dev/null
USBKEY_PAM_DIR="$USBKEY_PAM_DIR" . "$ROOT/src/lib/usbkey-common.sh"
usbkey_pam_apply >/dev/null
check "pam: gate inserted at line 2 of omarchy-lock-password" test "$(sed -n 2p "$USBKEY_PAM_DIR/omarchy-lock-password")" = "$USBKEY_PAM_LINE"
check "pam: gate inserted at line 2 of omarchy-login" test "$(sed -n 2p "$USBKEY_PAM_DIR/omarchy-login")" = "$USBKEY_PAM_LINE"
check "pam: gate inserted in the fingerprint service too" grep -qF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/omarchy-lock-fingerprint"
check "pam: gate comes before pam_unix" bash -c "grep -n 'usbkey-check' '$USBKEY_PAM_DIR/omarchy-lock-password' | cut -d: -f1 | grep -qx 2"
check "pam: original auth line is kept" grep -qF 'required pam_unix.so' "$USBKEY_PAM_DIR/omarchy-lock-password"
check "pam: backup made" test -f "$USBKEY_PAM_DIR/omarchy-lock-password.usbkey.bak"
usbkey_pam_apply >/dev/null
check "pam: idempotent (one gate line)" test "$(grep -cF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/omarchy-lock-password")" = 1

# An Omarchy update rewrites the file and adds a new module; strip must keep it.
printf '#%%PAM-1.0\nauth       required pam_unix.so\nsession    optional pam_new_omarchy.so\n' >"$USBKEY_PAM_DIR/omarchy-lock-password"
usbkey_pam_strip >/dev/null
check "pam: strip removes nothing from a rewritten file" bash -c "! grep -qF 'usbkey-check' '$USBKEY_PAM_DIR/omarchy-lock-password' && grep -qF pam_new_omarchy.so '$USBKEY_PAM_DIR/omarchy-lock-password'"

usbkey_pam_apply >/dev/null
echo 'session    optional pam_upstream.so' >>"$USBKEY_PAM_DIR/omarchy-lock-password"
usbkey_pam_strip >/dev/null
check "pam: strip removes the gate from all services" bash -c "! grep -rqF 'usbkey-check' '$USBKEY_PAM_DIR'"
check "pam: strip keeps a line added later by upstream" grep -qF pam_upstream.so "$USBKEY_PAM_DIR/omarchy-lock-password"
check "pam: strip removes backups" bash -c "! ls '$USBKEY_PAM_DIR'/*.bak 2>/dev/null"
check "pam: login matches the original" diff -u "$TMP/orig-login" "$USBKEY_PAM_DIR/omarchy-login"
check "pam: fingerprint matches the original" diff -u "$TMP/orig-fingerprint" "$USBKEY_PAM_DIR/omarchy-lock-fingerprint"
# Omarchy's own last-line "1a" edge: gate added to a file with no #%PAM-1.0
printf 'auth required pam_unix.so\n' >"$USBKEY_PAM_DIR/omarchy-login"
usbkey_pam_apply >/dev/null
check "pam: inserts at top when no PAM header" test "$(head -n1 "$USBKEY_PAM_DIR/omarchy-login")" = "$USBKEY_PAM_LINE"
usbkey_pam_strip >/dev/null

# ---------------------------------------------------------------------------
# 3. usbkey-verify hash + remove logic in a sandbox
# ---------------------------------------------------------------------------
mkdir -p "$TMP/v/etc" "$TMP/v/run/usbkey" "$TMP/v/dev" "$TMP/v/state"
cp "$ROOT/src/lib/usbkey-verify" "$TMP/v/verify"
sed -i "s#/usr/local/lib/usbkey/usbkey-common.sh#$ROOT/src/lib/usbkey-common.sh#" "$TMP/v/verify"
export USBKEY_ETC="$TMP/v/etc" USBKEY_RUN="$TMP/v/run/usbkey" USBKEY_DEV_DIR="$TMP/v/dev"
export USBKEY_STATE_DIR="$TMP/v/state"
printf 'TEST-KEY-DATA' >"$TMP/v/key"
KEY_SHA=$(sha256sum "$TMP/v/key" | awk '{print $1}')
cat >"$USBKEY_ETC/config" <<EOF
UUID=TEST-0000
KEYFILE=/usbkey.key
KEY_SHA256=$KEY_SHA
LUKS_DEV=/dev/fake
LUKS_SLOT=1
INITRAMFS_HOOK=encrypt
EOF
: >"$USBKEY_ETC/enabled"
: >"$USBKEY_DEV_DIR/TEST-0000"
# shellcheck source=/dev/null
. "$TMP/v/verify"
usbkey_config_load

check "verify: config loads" test "$USB_UUID:$USB_LUKS_SLOT" = "TEST-0000:1"
check "verify: good keyfile hash accepted" check_keyfile "$TMP/v/key"
printf 'TAMPERED' >"$TMP/v/bad"
if check_keyfile "$TMP/v/bad" >/dev/null 2>&1; then
  fail "verify: tampered keyfile rejected"
else
  pass "verify: tampered keyfile rejected"
fi

touch "$USBKEY_RUN/present"
rc=0; remove_key || rc=$?
check "verify: remove with device still present keeps the mark (rc 0)" test "$rc" = 0
check "verify: mark still there" test -f "$USBKEY_RUN/present"
rm -f "$USBKEY_DEV_DIR/TEST-0000"
rc=0; remove_key || rc=$?
check "verify: remove after device disappears returns 10" test "$rc" = 10
check "verify: mark cleared" test ! -e "$USBKEY_RUN/present"
check "verify: removal arms the one-time password requirement" test -f "$USBKEY_STATE_DIR/require-password"
check "verify: removal queues a pending USB log line" test -s "$USBKEY_STATE_DIR/pending-removal"
check "verify: removal records key state absent" test "$(cat "$USBKEY_STATE_DIR/key-state")" = absent
rc=0; remove_key force || rc=$?
check "verify: second remove is a no-op (rc 0)" test "$rc" = 0
rm -f "$USBKEY_STATE_DIR/require-password" "$USBKEY_STATE_DIR/pending-removal"
touch "$USBKEY_DEV_DIR/TEST-0000" "$USBKEY_RUN/present"
rc=0; remove_key force || rc=$?
check "verify: forced remove clears the mark and returns 10" test "$rc" = 10
check "verify: forced remove cleared the mark" test ! -e "$USBKEY_RUN/present"
check "verify: forced remove also arms the password requirement" test -f "$USBKEY_STATE_DIR/require-password"
rm -f "$USBKEY_STATE_DIR/require-password" "$USBKEY_STATE_DIR/pending-removal"
touch "$USBKEY_RUN/present"
rm -f "$USBKEY_ETC/enabled"
rc=0; remove_key force || rc=$?
check "verify: no removal signal when disabled" test "$rc" = 0
check "verify: disabled still clears stale mark (remove path)" test ! -e "$USBKEY_RUN/present"
: >"$USBKEY_ETC/enabled"

# verify_and_mark fails cleanly when the device is absent; no stale mark survives
touch "$USBKEY_RUN/present"
rm -f "$USBKEY_DEV_DIR/TEST-0000"
rc=0; verify_and_mark || rc=$?
check "verify: verify_and_mark fails when device absent" test "$rc" != 0
check "verify: verify_and_mark clears a stale mark" test ! -e "$USBKEY_RUN/present"

# State helpers: one-time password requirement and saved autologin backup.
usbkey_require_password_set "2026-01-02T03:04:05+03:00" >/dev/null
usbkey_require_password_pending && pass "state: password requirement detectable" || fail "state: password requirement detectable"
usbkey_require_password_clear
usbkey_require_password_pending && fail "state: password requirement cleared" || pass "state: password requirement cleared"
usbkey_record_removal "2026-01-02T03:04:05+03:00" >/dev/null
check "state: record_removal arms the gate" test -f "$USBKEY_STATE_DIR/require-password"
check "state: record_removal stores its timestamp" grep -qx '2026-01-02T03:04:05+03:00' "$USBKEY_STATE_DIR/pending-removal"

# USB log append: queued REMOVED line + INSERTED line, then no duplicate on a
# continuous boot. mount/findmnt are stubbed to point at a sandbox directory.
mkdir -p "$TMP/v/mnt"
: >"$TMP/v/mnt/usbkey.log"
findmnt() { return 0; }
mktemp() { printf '%s\n' "$TMP/v/mnt"; }
mount() { return 0; }
umount() { return 0; }
sync() { return 0; }
usbkey_key_state_set absent >/dev/null
printf '2026-01-02T03:04:05+03:00\n' >"$USBKEY_STATE_DIR/pending-removal"
append_usb_log "2026-01-02T04:00:00+03:00"
check "usb log: queued removal written (or write succeeded)" test -s "$TMP/v/mnt/usbkey.log"
check "usb log: REMOVED line comes from pending timestamp" grep -qx '2026-01-02T03:04:05+03:00 REMOVED' "$TMP/v/mnt/usbkey.log"
check "usb log: INSERTED line written" grep -qx '2026-01-02T04:00:00+03:00 INSERTED' "$TMP/v/mnt/usbkey.log"
check "usb log: pending removal cleared after write" test ! -e "$USBKEY_STATE_DIR/pending-removal"
check "usb log: key state becomes present" test "$(cat "$USBKEY_STATE_DIR/key-state")" = present
append_usb_log "2026-01-03T04:00:00+03:00"
check "usb log: no duplicate insertion when key stays present" test "$(wc -l <"$TMP/v/mnt/usbkey.log")" = 2
unset -f findmnt mktemp mount umount sync

# first-login helper in a sandbox: clear the flag and restore autologin.
fl_dir="$TMP/firstlogin"
mkdir -p "$fl_dir/etc" "$fl_dir/run/usbkey" "$fl_dir/state" "$fl_dir/greetd"
cp "$ROOT/src/lib/usbkey-first-login" "$fl_dir/first-login"
sed -i "s#/usr/local/lib/usbkey/usbkey-common.sh#$ROOT/src/lib/usbkey-common.sh#; s#usbkey_active_sessions | head -n1#printf 'session\\n'#; s#/usr/local/lib/usbkey/usbkey-udev add#true#; s#/usr/local/lib/usbkey/usbkey-check#true#" "$fl_dir/first-login"
: >"$fl_dir/etc/enabled"
cat >"$fl_dir/etc/config" <<EOF
UUID=TEST-0000
KEYFILE=/usbkey.key
KEY_SHA256=TEST
EOF
printf '2026-01-02T03:04:05+03:00\n' >"$fl_dir/state/require-password"
: >"$fl_dir/run/usbkey/gated"
cat >"$fl_dir/greetd/config.toml" <<'EOF'
[default_session]
command = "greeter"
[initial_session]
command = "login-session"
EOF
cp "$fl_dir/greetd/config.toml" "$fl_dir/state/greetd-config.autologin"
chmod 600 "$fl_dir/state/greetd-config.autologin"
printf '[default_session]\ncommand = "greeter"\n' >"$fl_dir/greetd/config.toml"
USBKEY_ETC="$fl_dir/etc" USBKEY_RUN="$fl_dir/run/usbkey" USBKEY_DEV_DIR="$fl_dir/dev" \
  USBKEY_STATE_DIR="$fl_dir/state" USBKEY_GREETD_CONFIG="$fl_dir/greetd/config.toml" \
  bash "$fl_dir/first-login"
check "first-login: clears the password requirement" test ! -e "$fl_dir/state/require-password"
check "first-login: restores autologin config" grep -q '\[initial_session\]' "$fl_dir/greetd/config.toml"
check "first-login: restored config is mode 644" test "$(stat -c %a "$fl_dir/greetd/config.toml")" = 644
check "first-login: backup removed after restore" test ! -e "$fl_dir/state/greetd-config.autologin"
check "first-login: gated marker removed" test ! -e "$fl_dir/run/usbkey/gated"

# Without the gated marker the requirement must not be cleared.
printf '2026-01-02T03:04:05+03:00\n' >"$fl_dir/state/require-password"
USBKEY_ETC="$fl_dir/etc" USBKEY_RUN="$fl_dir/run/usbkey" USBKEY_DEV_DIR="$fl_dir/dev" \
  USBKEY_STATE_DIR="$fl_dir/state" USBKEY_GREETD_CONFIG="$fl_dir/greetd/config.toml" \
  bash "$fl_dir/first-login"
check "first-login: ungated session keeps the password requirement" test -f "$fl_dir/state/require-password"

# ---------------------------------------------------------------------------
# 4. udev template + systemd units sanity
# ---------------------------------------------------------------------------
check "udev template has the three rules" test "$(grep -c '^ACTION==' "$ROOT/src/lib/90-usbkey.rules.in")" = 3
check "udev template mentions @UUID@ in add rule" grep -q 'ENV{ID_FS_UUID}=="@UUID@", RUN+=.*restart usbkey-udev.service' "$ROOT/src/lib/90-usbkey.rules.in"
check "udev template remove rule restarts the sync service" bash -c "grep -c 'restart usbkey-udev.service' '$ROOT/src/lib/90-usbkey.rules.in' | grep -qx 3"
check "udev service installed by install.sh" grep -q 'usbkey-udev.service' "$ROOT/install.sh"
check "udev service runs the wrapper sync" grep -q 'usbkey-udev sync' "$ROOT/src/systemd/usbkey-udev.service"
check "guard unit has condition on enabled" grep -q 'ConditionPathExists=/etc/usbkey/enabled' "$ROOT/src/systemd/usbkey-guard.service"
check "watch path unit points at watcher service" grep -q 'Unit=usbkey-pam-watch.service' "$ROOT/src/systemd/usbkey-pam-watch.path"
check "watch service runs repair --pam-only" grep -q 'ExecStart=/usr/local/bin/usbkey repair --pam-only' "$ROOT/src/systemd/usbkey-pam-watch.service"
check "pre-greetd unit is ordered before greetd" grep -q 'Before=greetd.service' "$ROOT/src/systemd/usbkey-pre.service"
check "pre-greetd script installed by install.sh" grep -q 'usbkey-pre' "$ROOT/install.sh"
check "first-login unit installed by install.sh" grep -q 'usbkey-first-login.service' "$ROOT/install.sh"
check "first-login service runs the helper" grep -q 'usbkey-first-login' "$ROOT/src/systemd/usbkey-first-login.service"
check "enroll enables pre-greetd and first-login units" bash -c "grep -q 'systemctl enable .*PRE_UNIT.*FIRST_LOGIN_UNIT' '$ROOT/src/bin/usbkey'"

# pre-greetd script in a sandbox: removal absent at boot, then disable
# autologin and save the original config.
pre_dir="$TMP/pre"
mkdir -p "$pre_dir/etc" "$pre_dir/run/usbkey" "$pre_dir/dev" "$pre_dir/state" "$pre_dir/bin" "$pre_dir/greetd"
cp "$ROOT/src/lib/usbkey-pre" "$pre_dir/pre"
sed -i "s#/usr/local/lib/usbkey/usbkey-common.sh#$ROOT/src/lib/usbkey-common.sh#; s#^PATH=.*#PATH=\"$pre_dir/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\"#" "$pre_dir/pre"
printf 'auth required pam_unix.so\n' >"$pre_dir/etc/omarchy-login"
: >"$pre_dir/etc/enabled"
cat >"$pre_dir/etc/config" <<EOF
UUID=TEST-0000
KEYFILE=/usbkey.key
KEY_SHA256=TEST
EOF
printf 'present\n' >"$pre_dir/state/key-state"
cat >"$pre_dir/greetd/config.toml" <<'EOF'
[default_session]
command = "greeter"
[initial_session]
command = "login-session"
EOF
cat >"$pre_dir/bin/omarchy-system-login" <<'EOF'
#!/bin/sh
if [ "$1" = "--no-autologin" ]; then
  sed -i '/^\[initial_session\]$/,/^$/d' "${USBKEY_GREETD_CONFIG:-/etc/greetd/config.toml}"
fi
EOF
chmod +x "$pre_dir/bin/omarchy-system-login"
USBKEY_ETC="$pre_dir/etc" USBKEY_RUN="$pre_dir/run/usbkey" USBKEY_DEV_DIR="$pre_dir/dev" \
  USBKEY_STATE_DIR="$pre_dir/state" USBKEY_GREETD_CONFIG="$pre_dir/greetd/config.toml" \
  bash "$pre_dir/pre"
check "pre: absent drive at boot records removal" test -f "$pre_dir/state/require-password"
check "pre: absent drive queued removal log" test -s "$pre_dir/state/pending-removal"
check "pre: autologin section removed for gated boot" bash -c "! grep -q '\[initial_session\]' '$pre_dir/greetd/config.toml'"
check "pre: original autologin config saved" grep -q '\[initial_session\]' "$pre_dir/state/greetd-config.autologin"
check "pre: gated marker created" test -f "$pre_dir/run/usbkey/gated"

# ---------------------------------------------------------------------------
# 5. syntax of all shell files
# ---------------------------------------------------------------------------
for f in "$ROOT/install.sh" "$ROOT/src/bin/usbkey" "$ROOT/src/lib"/usbkey-* "$ROOT/src/initcpio/hooks/usbkey-wait" "$ROOT/src/initcpio/install/usbkey-wait"; do
  if bash -n "$f" 2>/dev/null; then pass "syntax: ${f#"$ROOT"/}"; else fail "syntax: ${f#"$ROOT"/}"; fi
done
sh -n "$ROOT/src/lib/usbkey-check" && pass "syntax: usbkey-check (sh)" || fail "syntax: usbkey-check (sh)"

if (( FAILED )); then
  echo "SOME TESTS FAILED" >&2
  exit 1
fi
echo "ALL TESTS PASSED"
