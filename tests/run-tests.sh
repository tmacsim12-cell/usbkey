#!/bin/bash
# Offline tests for the usbkey scripts (no root, no real devices needed).
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
FAILED=0
ORIG_PATH=$PATH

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
# Generic Arch support: PAM candidates, autologin adapters, boot cmdline
# ---------------------------------------------------------------------------
gen_rc=0
gen="$TMP/generic"
mkdir -p "$gen/pam" "$gen/sddm/conf.d" "$gen/gdm" "$gen/lightdm/conf.d" "$gen/bin" \
  "$gen/cmdline.d" "$gen/limine" "$gen/loader" "$gen/kernel" "$gen/state" "$gen/run"
printf '#%%PAM-1.0\nauth required pam_unix.so\n' >"$gen/pam/sddm"
printf '#%%PAM-1.0\nauth required pam_unix.so\n' >"$gen/pam/swaylock"
printf '#%%PAM-1.0\nauth include greetd\n' >"$gen/pam/greetd"
USBKEY_PAM_DIR="$gen/pam" USBKEY_STATE_DIR="$gen/state" USBKEY_RUN="$gen/run" \
  USBKEY_SDDM_CONF="$gen/sddm/sddm.conf" USBKEY_SDDM_CONF_DIR="$gen/sddm/conf.d" \
  USBKEY_SDDM_GATE_DROPIN="$gen/sddm/conf.d/99-usbkey-gate.conf" \
  USBKEY_GDM_CONFIG="$gen/gdm/custom.conf" \
  USBKEY_LIGHTDM_CONF="$gen/lightdm/lightdm.conf" USBKEY_LIGHTDM_CONF_DIR="$gen/lightdm/conf.d" \
  USBKEY_LIGHTDM_GATE_DROPIN="$gen/lightdm/conf.d/99-usbkey-gate.conf" \
  USBKEY_KERNEL_CMDLINE="$gen/kernel/cmdline" USBKEY_CMDLINE_DIR="$gen/cmdline.d" \
  USBKEY_CMDLINE_DROPIN="$gen/cmdline.d/50-usbkey.conf" \
  USBKEY_LIMINE_DROPIN_DIR="$gen/limine" USBKEY_LIMINE_DROPIN="$gen/limine/usbkey.conf" \
  USBKEY_LIMINE_CONF="$gen/limine.conf" \
  USBKEY_GRUB_DEFAULT="$gen/grub-default" USBKEY_GRUB_CFG="$gen/grub.cfg" \
  USBKEY_LOADER_DIRS="$gen/loader" USBKEY_GREETD_CONFIG="$gen/greetd.toml" \
  bash -c '
    set -e
    . "$1/src/lib/usbkey-common.sh"
    usbkey_pam_apply >/dev/null
    grep -qF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/sddm"
    grep -qF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/swaylock"
    grep -qF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/greetd"
    ! grep -qsF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR/login"
    usbkey_pam_strip >/dev/null
    ! grep -rqF "$USBKEY_PAM_CHECK" "$USBKEY_PAM_DIR"

    # SDDM autologin: detected, disabled by drop-in, restored by removing it.
    printf "[Autologin]\nUser=alice\nSession=plasma\n" >"$USBKEY_SDDM_CONF"
    export USBKEY_DISPLAY_MANAGER=sddm
    usbkey_autologin_active
    usbkey_autologin_disable
    ! usbkey_autologin_active
    grep -qx "User=" "$USBKEY_SDDM_GATE_DROPIN"
    usbkey_autologin_restore
    [ ! -e "$USBKEY_SDDM_GATE_DROPIN" ]

    # GDM autologin: edit with backup, restore original.
    printf "[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=alice\n" >"$USBKEY_GDM_CONFIG"
    export USBKEY_DISPLAY_MANAGER=gdm
    usbkey_autologin_active
    usbkey_autologin_disable
    ! usbkey_autologin_active
    grep -qx "AutomaticLoginEnable=false" "$USBKEY_GDM_CONFIG"
    [ -f "$USBKEY_STATE_DIR/gdm-custom.autologin" ]
    usbkey_autologin_restore
    grep -qx "AutomaticLoginEnable=true" "$USBKEY_GDM_CONFIG"
    [ ! -e "$USBKEY_STATE_DIR/gdm-custom.autologin" ]

    # LightDM autologin: detected, disabled by drop-in, restored.
    printf "[Seat:*]\nautologin-user=alice\n" >"$USBKEY_LIGHTDM_CONF"
    export USBKEY_DISPLAY_MANAGER=lightdm
    usbkey_autologin_active
    usbkey_autologin_disable
    ! usbkey_autologin_active
    grep -qx "autologin-user=" "$USBKEY_LIGHTDM_GATE_DROPIN"
    usbkey_autologin_restore
    [ ! -e "$USBKEY_LIGHTDM_GATE_DROPIN" ]

    # Generic greetd: remove [initial_session], keep the rest.
    printf "[default_session]\ncommand = \"greeter\"\n[initial_session]\ncommand = \"login\"\n" >"$USBKEY_GREETD_CONFIG"
    usbkey_greetd_has_autologin
    usbkey_greetd_remove_initial
    ! usbkey_greetd_has_autologin
    grep -q "\\[default_session\\]" "$USBKEY_GREETD_CONFIG"

    # Boot cmdline: GRUB, kernel cmdline, Limine drop-in, loader entry.
    printf "GRUB_TIMEOUT=2\nGRUB_CMDLINE_LINUX_DEFAULT=\"quiet splash\"\n" >"$USBKEY_GRUB_DEFAULT"
    printf "root=UUID=root quiet\n" >"$USBKEY_KERNEL_CMDLINE"
    printf "title Arch\noptions root=UUID=root rw quiet\n" >"$USBKEY_LOADER_DIRS/arch.conf"
    printf "timeout: 1\n/+Arch\n  cmdline: root=UUID=root rw quiet\n" >"$USBKEY_LIMINE_CONF"
    PARAMS="rd.luks.key=LUUKS=/usbkey.key:UUID=USB1 rd.luks.options=LUUKS=keyfile-timeout=20s"
    usbkey_boot_add_params "$PARAMS"
    grep -q "quiet splash rd.luks.key=LUUKS=/usbkey.key:UUID=USB1" "$USBKEY_GRUB_DEFAULT"
    grep -q "rd.luks.options=LUUKS=keyfile-timeout=20s" "$USBKEY_CMDLINE_DROPIN"
    grep -q "root=UUID=root quiet$" "$USBKEY_KERNEL_CMDLINE"
    grep -q "rd.luks.options=LUUKS=keyfile-timeout=20s" "$USBKEY_LOADER_DIRS/arch.conf"
    grep -q "rd.luks.options=LUUKS=keyfile-timeout=20s" "$USBKEY_LIMINE_DROPIN"
    grep -q "cmdline: root=UUID=root rw quiet$" "$USBKEY_LIMINE_CONF"
    usbkey_boot_remove_params "$PARAMS"
    [ ! -e "$USBKEY_CMDLINE_DROPIN" ]
    [ ! -e "$USBKEY_LIMINE_DROPIN" ]
    ! grep -q "rd.luks" "$USBKEY_GRUB_DEFAULT"
    grep -q "quiet splash" "$USBKEY_GRUB_DEFAULT"
    ! grep -q "rd.luks" "$USBKEY_KERNEL_CMDLINE"
    ! grep -q "rd.luks" "$USBKEY_LOADER_DIRS/arch.conf"
    ! grep -q "rd.luks" "$USBKEY_LIMINE_CONF"
    grep -q "cmdline: root=UUID=root rw quiet" "$USBKEY_LIMINE_CONF"
  ' _ "$ROOT" || gen_rc=$?
check "generic pam: gates sddm/swaylock/greetd and leaves login untouched" test "$gen_rc" = 0
check "generic autologin: sddm/gdm/lightdm/greetd adapters work" test "$gen_rc" = 0
check "generic boot cmdline: add/remove across grub, kernel cmdline, limine, loader" test "$gen_rc" = 0

# Check the boot editors separately with a non-existent cmdline.d so the
# kernel cmdline file is used, and a missing limine drop-in dir.
gen2_rc=0
gen2="$TMP/generic2"
mkdir -p "$gen2/loader"
printf "root=UUID=root rw\n" >"$gen2/kernel-cmdline"
printf "options root=UUID=root rw\n" >"$gen2/loader/arch.conf"
printf "cmdline: root=UUID=root rw\n" >"$gen2/limine.conf"
USBKEY_CMDLINE_DIR="$gen2/no-such-dir" USBKEY_CMDLINE_DROPIN="$gen2/no-such-dir/50.conf" \
  USBKEY_KERNEL_CMDLINE="$gen2/kernel-cmdline" \
  USBKEY_LIMINE_DROPIN_DIR="$gen2/limine-missing" USBKEY_LIMINE_DROPIN="$gen2/limine-missing/usbkey.conf" \
  USBKEY_LIMINE_CONF="$gen2/limine.conf" \
  USBKEY_GRUB_DEFAULT="$gen2/no-grub" USBKEY_LOADER_DIRS="$gen2/loader" \
  bash -c '
    set -e
    . "$1/src/lib/usbkey-common.sh"
    P="cryptkey=UUID=USB1:vfat:/usbkey.key"
    usbkey_boot_add_params "$P"
    grep -q "rw cryptkey=UUID=USB1:vfat:/usbkey.key" "$USBKEY_KERNEL_CMDLINE"
    grep -q "rw cryptkey=UUID=USB1:vfat:/usbkey.key" "$USBKEY_LIMINE_CONF"
    grep -q "rw cryptkey=UUID=USB1:vfat:/usbkey.key" "$USBKEY_LOADER_DIRS/arch.conf"
    [ ! -e "$USBKEY_CMDLINE_DROPIN" ]
    usbkey_boot_remove_params "$P"
    ! grep -q "cryptkey" "$USBKEY_KERNEL_CMDLINE"
    ! grep -q "cryptkey" "$USBKEY_LIMINE_CONF"
    ! grep -q "cryptkey" "$USBKEY_LOADER_DIRS/arch.conf"
  ' _ "$ROOT" || gen2_rc=$?
check "generic boot cmdline: fallback kernel cmdline and static limine edit" test "$gen2_rc" = 0

# Key UUID extraction used by the initramfs wait hook.
check "usbkey-wait extracts UUID from cryptkey and rd.luks.key" bash -c '
  src=$(sed -n "/^key_uuid_from_arg()/,/^}/p" "$1/src/initcpio/hooks/usbkey-wait")
  eval "$src"
  [ "$(key_uuid_from_arg "UUID=AA11:vfat:/usbkey.key")" = AA11 ]
  [ "$(key_uuid_from_arg "LUUKS=/usbkey.key:UUID=BB22")" = BB22 ]
  [ "$(key_uuid_from_arg "/usbkey.key:UUID=CC33:UUID=LUUKS")" = CC33 ]
' _ "$ROOT"

# ---------------------------------------------------------------------------
# Windows profile (separate from the Arch profile)
# ---------------------------------------------------------------------------
for f in install.ps1 uninstall.ps1 usbkey.ps1 usbkey-watch.ps1 usbkey-pre.ps1 usbkey-first-login.ps1 usbkey-user-agent.ps1 lib/usbkey-common.ps1; do
  if [[ -f $ROOT/windows/$f ]]; then pass "windows files: $f present"; else fail "windows files: $f present"; fi
done
check "windows profile stores data under ProgramData\\usbkey, not /etc/usbkey" bash -c '
  ! grep -rqE --include='*.ps1' "/etc/usbkey|/var/lib/usbkey|/run/usbkey" "$1/windows"
' _ "$ROOT"
check "windows enroll refuses non-USB and system disks" bash -c '
  grep -q "BusType -ne .USB." "$1/windows/usbkey.ps1" &&
  grep -q "IsSystem" "$1/windows/usbkey.ps1" &&
  grep -q "Clear-Disk" "$1/windows/usbkey.ps1"
' _ "$ROOT"
check "windows watcher logs events and arms require-password on removal" bash -c '
  grep -q "Invoke-UsbKeyInserted" "$1/windows/usbkey-watch.ps1" &&
  grep -q "Invoke-UsbKeyRemoval" "$1/windows/usbkey-watch.ps1" &&
  grep -q "require-password" "$1/windows/lib/usbkey-common.ps1" &&
  grep -q "usbkey.log" "$1/windows/lib/usbkey-common.ps1"
' _ "$ROOT"
check "windows pre/first-login gate autologin; user agent locks without key" bash -c '
  grep -q "Disable-UsbKeyAutologon" "$1/windows/usbkey-pre.ps1" &&
  grep -q "Set-UsbKeyState .gated." "$1/windows/usbkey-pre.ps1" &&
  grep -q "Restore-UsbKeyAutologon" "$1/windows/usbkey-first-login.ps1" &&
  grep -q "Remove-UsbKeyState .gated." "$1/windows/usbkey-first-login.ps1" &&
  grep -q "Lock-UsbKeyWorkstation" "$1/windows/usbkey-user-agent.ps1" &&
  grep -q "Restore-UsbKeyAutologon" "$1/windows/lib/usbkey-common.ps1"
' _ "$ROOT"
check "windows supports optional BitLocker StartupKey on the USB drive" bash -c '
  grep -q "StartupKey" "$1/windows/lib/usbkey-common.ps1" &&
  grep -q "UseBitLocker" "$1/windows/usbkey.ps1" &&
  grep -q "BitLockerStartupKeyId" "$1/windows/usbkey.ps1"
' _ "$ROOT"
check "windows install registers pre, watcher, first-login and user agent tasks" bash -c '
  grep -q "usbkey-pre" "$1/windows/install.ps1" &&
  grep -q "usbkey-watch" "$1/windows/install.ps1" &&
  grep -q "usbkey-first-login" "$1/windows/install.ps1" &&
  grep -q "usbkey-user-agent" "$1/windows/install.ps1" &&
  grep -q "AtStartup" "$1/windows/install.ps1" &&
  grep -q "AtLogOn" "$1/windows/install.ps1"
' _ "$ROOT"
PATH=$ORIG_PATH
if command -v pwsh >/dev/null 2>&1; then
  if pwsh -NoLogo -NoProfile -File "$ROOT/tests/test-windows.ps1" >/dev/null 2>&1; then
    pass "windows PowerShell tests (test-windows.ps1)"
  else
    fail "windows PowerShell tests (test-windows.ps1)"
  fi
elif command -v powershell >/dev/null 2>&1; then
  if powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File "$ROOT/tests/test-windows.ps1" >/dev/null 2>&1; then
    pass "windows PowerShell tests (test-windows.ps1)"
  else
    fail "windows PowerShell tests (test-windows.ps1)"
  fi
else
  pass "windows PowerShell tests skipped (no pwsh/powershell installed)"
fi

# ---------------------------------------------------------------------------
# Initramfs kinds and generated boot parameters
# ---------------------------------------------------------------------------
bp_rc=0
bp_dir="$TMP/bootparams"
mkdir -p "$bp_dir/dracut" "$bp_dir/mkinitcpio"
printf 'quiet\n' >"$bp_dir/proc"
printf 'rd.luks.name=OTHER=root\n' >"$bp_dir/proc-rdname"
printf 'omit_dracutmodules+=" systemd "\n' >"$bp_dir/dracut/50-shell.conf"
USBKEY_PROC_CMDLINE="$bp_dir/proc" USBKEY_DRACUT_CONF="$bp_dir/dracut/50-usbkey.conf" \
  MKINITCPIO_DROPIN="$bp_dir/mkinitcpio/50-usbkey.conf" \
  bash -c '
    set -e
    . "$1/src/lib/usbkey-common.sh"
    die() { echo "die: $*" >&2; return 1; }
    eval "$(sed -n "/^build_boot_params()/,/^}/p" "$1/src/bin/usbkey")"
    eval "$(sed -n "/^write_mkinitcpio_dropin()/,/^}/p" "$1/src/bin/usbkey")"
    eval "$(sed -n "/^write_dracut_conf()/,/^}/p" "$1/src/bin/usbkey")"

    # busybox encrypt
    build_boot_params encrypt LUKS1 USB1 root
    [ "$BOOT_PARAMS" = "cryptkey=UUID=USB1:vfat:/usbkey.key" ]

    # sd-encrypt: adds rd.luks.name only when the current cmdline has none.
    build_boot_params sd-encrypt LUKS1 USB1 root
    case " $BOOT_PARAMS " in *" rd.luks.name=LUKS1=root "*) ;; *) exit 1 ;; esac
    case " $BOOT_PARAMS " in *" rd.luks.key=LUKS1=/usbkey.key:UUID=USB1 "*) ;; *) exit 1 ;; esac
    case " $BOOT_PARAMS " in *" rd.luks.options=LUKS1=keyfile-timeout=20s "*) ;; *) exit 1 ;; esac
    USBKEY_PROC_CMDLINE="$2/proc-rdname" build_boot_params sd-encrypt LUKS1 USB1 root
    case " $BOOT_PARAMS " in *" rd.luks.name="*) exit 1 ;; esac
    case " $BOOT_PARAMS " in *" rd.luks.key=LUKS1=/usbkey.key:UUID=USB1 "*) ;; *) exit 1 ;; esac

    # dracut with systemd (no omit_dracutmodules): systemd-cryptsetup syntax
    mkdir -p "$2/dracut-sd"
    USBKEY_DRACUT_CONF="$2/dracut-sd/50-usbkey.conf" build_boot_params dracut LUKS1 USB1 root
    case " $BOOT_PARAMS " in *" rd.luks.key=LUKS1=/usbkey.key:UUID=USB1 "*) ;; *) exit 1 ;; esac
    case " $BOOT_PARAMS " in *" rd.luks.options=LUKS1=keyfile-timeout=20s "*) ;; *) exit 1 ;; esac

    # shell-based dracut: keyfile:USB:LUKS + timeout
    USBKEY_DRACUT_CONF="$2/dracut/50-usbkey.conf" build_boot_params dracut LUKS1 USB1 root
    [ "$BOOT_PARAMS" = "rd.luks.key=/usbkey.key:UUID=USB1:UUID=LUKS1 rd.luks.key.tout=3" ]

    # mkinitcpio drop-in inserts usbkey-wait before encrypt...
    write_mkinitcpio_dropin
    HOOKS=(base udev block encrypt filesystems)
    . "$MKINITCPIO_DROPIN"
    [ "${HOOKS[*]}" = "base udev block usbkey-wait encrypt filesystems" ]
    # ...and before sd-encrypt, without duplicating an existing hook.
    HOOKS=(base systemd sd-encrypt filesystems usbkey-wait)
    . "$MKINITCPIO_DROPIN"
    [ "${HOOKS[*]}" = "base systemd usbkey-wait sd-encrypt filesystems" ]

    # dracut drop-in names the USB and vfat modules.
    write_dracut_conf
    grep -q "force_drivers" "$USBKEY_DRACUT_CONF"
    grep -q "usb_storage" "$USBKEY_DRACUT_CONF"
    grep -q "vfat" "$USBKEY_DRACUT_CONF"
  ' _ "$ROOT" "$bp_dir" || bp_rc=$?
check "boot params: encrypt, sd-encrypt, dracut systemd/shell variants" test "$bp_rc" = 0
check "mkinitcpio/dracut drop-ins: hook ordering and USB/vfat modules" test "$bp_rc" = 0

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
