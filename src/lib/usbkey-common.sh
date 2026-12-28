# shellcheck shell=bash
# Shared paths and helpers for usbkey. Sourced by the root-side helpers.
#
# Everything is plain bash + util-linux + cryptsetup so it fits an Omarchy
# system without extra packages.

USBKEY_ETC=${USBKEY_ETC:-/etc/usbkey}
USBKEY_RUN=${USBKEY_RUN:-/run/usbkey}
USBKEY_LIB=${USBKEY_LIB:-/usr/local/lib/usbkey}
USBKEY_DEV_DIR=${USBKEY_DEV_DIR:-/dev/disk/by-uuid}
USBKEY_RULES_FILE=${USBKEY_RULES_FILE:-/etc/udev/rules.d/90-usbkey.rules}
USBKEY_PAM_DIR=${USBKEY_PAM_DIR:-/etc/pam.d}
USBKEY_STATE_DIR=${USBKEY_STATE_DIR:-/var/lib/usbkey}
USBKEY_GREETD_CONFIG=${USBKEY_GREETD_CONFIG:-/etc/greetd/config.toml}
USBKEY_KEYFILE_NAME=usbkey.key
USBKEY_LOG_NAME=usbkey.log

# PAM services that get the USB gate. omarchy-lock-password is the Quickshell
# lock screen, omarchy-login is the greetd login (greeter sign-in); the
# fingerprint service is gated too when it exists. TTY login stays untouched
# as the emergency way in.
USBKEY_PAM_REQUIRED=(omarchy-lock-password omarchy-login)
USBKEY_PAM_OPTIONAL=(omarchy-lock-fingerprint)
USBKEY_PAM_CHECK=/usr/local/lib/usbkey/usbkey-check
USBKEY_PAM_LINE="auth       requisite pam_exec.so quiet $USBKEY_PAM_CHECK"

usbkey_log() {
  logger -t usbkey -- "$*" 2>/dev/null || true
}

usbkey_now() {
  date --iso-8601=seconds 2>/dev/null || date -Iseconds
}

# Persistent state lives in /var/lib/usbkey (root-owned, 0700): it has to
# survive reboots, unlike /run/usbkey. The per-boot presence flag stays in /run.
usbkey_state_ensure() {
  [[ -d $USBKEY_STATE_DIR ]] || mkdir -p -m 700 -- "$USBKEY_STATE_DIR" || return 1
  chmod 700 -- "$USBKEY_STATE_DIR" 2>/dev/null || true
}

usbkey_require_password_pending() {
  [[ -f $USBKEY_STATE_DIR/require-password ]]
}

# Remember that the flash drive was pulled out: the next boot with the drive
# must make the user type their password instead of logging in automatically.
usbkey_require_password_set() {
  local ts=${1:-$(usbkey_now)}
  usbkey_state_ensure || return 1
  printf '%s\n' "$ts" >"$USBKEY_STATE_DIR/require-password" || return 1
  chmod 600 -- "$USBKEY_STATE_DIR/require-password" 2>/dev/null || true
}

usbkey_require_password_clear() {
  rm -f -- "$USBKEY_STATE_DIR/require-password"
}

usbkey_key_state_get() {
  local state=absent
  [[ -f $USBKEY_STATE_DIR/key-state ]] && IFS= read -r state <"$USBKEY_STATE_DIR/key-state" || true
  printf '%s\n' "${state:-absent}"
}

usbkey_key_state_set() {
  usbkey_state_ensure || return 1
  printf '%s\n' "$1" >"$USBKEY_STATE_DIR/key-state" || return 1
  chmod 600 -- "$USBKEY_STATE_DIR/key-state" 2>/dev/null || true
}

# Queue the removal for /usbkey.log (the drive is gone right now, so the line
# is appended the next time the drive is mounted) and arm the password gate.
usbkey_record_removal() {
  local ts=${1:-$(usbkey_now)}
  usbkey_state_ensure || return 1
  printf '%s\n' "$ts" >>"$USBKEY_STATE_DIR/pending-removal" || return 1
  chmod 600 -- "$USBKEY_STATE_DIR/pending-removal" 2>/dev/null || true
  usbkey_key_state_set absent || return 1
  usbkey_require_password_set "$ts" || return 1
}

# Read /etc/usbkey/config into USB_* variables. Returns 1 when the key is not
# configured (or the config is not a plain root-owned file).
usbkey_config_load() {
  USB_UUID=""
  USB_KEY_SHA256=""
  USB_LUKS_DEV=""
  USB_LUKS_SLOT=""
  USB_INITRAMFS_HOOK=""
  [[ -f $USBKEY_ETC/config && ! -L $USBKEY_ETC/config ]] || return 1
  local key value
  while IFS='=' read -r key value; do
    case $key in
      UUID) USB_UUID=$value ;;
      KEY_SHA256) USB_KEY_SHA256=$value ;;
      LUKS_DEV) USB_LUKS_DEV=$value ;;
      LUKS_SLOT) USB_LUKS_SLOT=$value ;;
      INITRAMFS_HOOK) USB_INITRAMFS_HOOK=$value ;;
    esac
  done <"$USBKEY_ETC/config"
  [[ -n $USB_UUID && -n $USB_KEY_SHA256 ]]
}

# Add the USB gate to the PAM services. Idempotent. Existing files are backed
# up once as <file>.usbkey.bak (only for emergency inspection; strip never
# restores the backup so later Omarchy changes to these files are kept).
usbkey_pam_apply() {
  local name file
  for name in "${USBKEY_PAM_REQUIRED[@]}"; do
    file=$USBKEY_PAM_DIR/$name
    [[ -f $file ]] || { echo "usbkey: PAM service file not found: $file" >&2; return 1; }
  done
  for name in "${USBKEY_PAM_REQUIRED[@]}" "${USBKEY_PAM_OPTIONAL[@]}"; do
    file=$USBKEY_PAM_DIR/$name
    [[ -f $file && ! -L $file ]] || continue
    if grep -qF "$USBKEY_PAM_CHECK" "$file"; then
      continue
    fi
    [[ -e $file.usbkey.bak ]] || cp -a -- "$file" "$file.usbkey.bak"
    if head -n1 -- "$file" | grep -q '^#%PAM-1.0'; then
      sed -i "1a\\$USBKEY_PAM_LINE" -- "$file"
    else
      sed -i "1i\\$USBKEY_PAM_LINE" -- "$file"
    fi
    echo "PAM gate added: $file"
  done
}

# Remove every line that references the USB check from the PAM services.
usbkey_pam_strip() {
  local name file
  for name in "${USBKEY_PAM_REQUIRED[@]}" "${USBKEY_PAM_OPTIONAL[@]}"; do
    file=$USBKEY_PAM_DIR/$name
    if [[ -f $file && ! -L $file ]] && grep -qF "$USBKEY_PAM_CHECK" "$file"; then
      sed -i "\#$USBKEY_PAM_CHECK#d" -- "$file"
      echo "PAM gate removed: $file"
    fi
    rm -f -- "$file.usbkey.bak"
  done
}

# Run omarchy-shell as the given user with the environment of their running
# graphical session. Root helpers (udev, boot guard) have none of this.
usbkey_shell_for_session() {
  local uid=$1 name=$2 home=$3
  shift 3
  runuser -u "$name" -- env -i \
    HOME="$home" USER="$name" LOGNAME="$name" \
    XDG_RUNTIME_DIR="/run/user/$uid" \
    OMARCHY_PATH=/usr/share/omarchy \
    PATH="/usr/share/omarchy/bin:/usr/local/bin:/usr/bin:/bin" \
    omarchy-shell "$@"
}

# Print "uid<TAB>user<TAB>home" for each active graphical (Wayland) user
# session. greeter and root sessions are skipped.
usbkey_active_sessions() {
  local sid list props k v name uid type class state home
  list=$(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}') || return 0
  for sid in $list; do
    name=""; uid=""; type=""; class=""; state=""
    props=$(loginctl show-session "$sid" -p Name -p User -p Type -p Class -p State 2>/dev/null) || continue
    while IFS='=' read -r k v; do
      case $k in
        Name) name=$v ;;
        User) uid=$v ;;
        Type) type=$v ;;
        Class) class=$v ;;
        State) state=$v ;;
      esac
    done <<<"$props"
    [[ $class == user && $type == wayland && $state == active ]] || continue
    [[ -n $uid && -n $name ]] || continue
    [[ $name == root || $name == greeter ]] && continue
    home=$(getent passwd "$name" | cut -d: -f6) || continue
    [[ -n $home && -d /run/user/$uid ]] || continue
    printf '%s\t%s\t%s\n' "$uid" "$name" "$home"
  done
}
