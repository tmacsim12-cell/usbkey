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
mkdir -p "$TMP/v/etc" "$TMP/v/run/usbkey" "$TMP/v/dev"
cp "$ROOT/src/lib/usbkey-verify" "$TMP/v/verify"
sed -i "s#/usr/local/lib/usbkey/usbkey-common.sh#$ROOT/src/lib/usbkey-common.sh#" "$TMP/v/verify"
export USBKEY_ETC="$TMP/v/etc" USBKEY_RUN="$TMP/v/run/usbkey" USBKEY_DEV_DIR="$TMP/v/dev"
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
rc=0; remove_key force || rc=$?
check "verify: second remove is a no-op (rc 0)" test "$rc" = 0
touch "$USBKEY_DEV_DIR/TEST-0000" "$USBKEY_RUN/present"
rc=0; remove_key force || rc=$?
check "verify: forced remove clears the mark and returns 10" test "$rc" = 10
check "verify: forced remove cleared the mark" test ! -e "$USBKEY_RUN/present"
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
