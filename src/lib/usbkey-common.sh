# shellcheck shell=bash
# Shared paths and helpers for usbkey. Sourced by the root-side helpers.
#
# Plain bash + util-linux + cryptsetup + systemd, so it works on any Arch
# Linux install (Omarchy, EndeavourOS, CachyOS, plain Arch, ...) as well as
# the Omarchy-specific desktop layer.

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

# Boot configuration locations (overridable from tests).
USBKEY_KERNEL_CMDLINE=${USBKEY_KERNEL_CMDLINE:-/etc/kernel/cmdline}
USBKEY_CMDLINE_DIR=${USBKEY_CMDLINE_DIR:-/etc/cmdline.d}
USBKEY_CMDLINE_DROPIN=${USBKEY_CMDLINE_DROPIN:-$USBKEY_CMDLINE_DIR/50-usbkey.conf}
USBKEY_LIMINE_DROPIN_DIR=${USBKEY_LIMINE_DROPIN_DIR:-/etc/limine-entry-tool.d}
USBKEY_LIMINE_DROPIN=${USBKEY_LIMINE_DROPIN:-$USBKEY_LIMINE_DROPIN_DIR/usbkey.conf}
USBKEY_LIMINE_CONF=${USBKEY_LIMINE_CONF:-/boot/limine.conf}
USBKEY_GRUB_DEFAULT=${USBKEY_GRUB_DEFAULT:-/etc/default/grub}
USBKEY_GRUB_CFG=${USBKEY_GRUB_CFG:-/boot/grub/grub.cfg}
USBKEY_LOADER_DIRS=${USBKEY_LOADER_DIRS:-"/boot/loader/entries /efi/loader/entries"}
USBKEY_DRACUT_CONF=${USBKEY_DRACUT_CONF:-/etc/dracut.conf.d/50-usbkey.conf}

# Autologin configuration locations (overridable from tests).
USBKEY_SDDM_CONF=${USBKEY_SDDM_CONF:-/etc/sddm.conf}
USBKEY_SDDM_CONF_DIR=${USBKEY_SDDM_CONF_DIR:-/etc/sddm.conf.d}
USBKEY_SDDM_GATE_DROPIN=${USBKEY_SDDM_GATE_DROPIN:-$USBKEY_SDDM_CONF_DIR/99-usbkey-gate.conf}
USBKEY_GDM_CONFIG=${USBKEY_GDM_CONFIG:-/etc/gdm/custom.conf}
USBKEY_LIGHTDM_CONF=${USBKEY_LIGHTDM_CONF:-/etc/lightdm/lightdm.conf}
USBKEY_LIGHTDM_CONF_DIR=${USBKEY_LIGHTDM_CONF_DIR:-/etc/lightdm/lightdm.conf.d}
USBKEY_LIGHTDM_GATE_DROPIN=${USBKEY_LIGHTDM_GATE_DROPIN:-$USBKEY_LIGHTDM_CONF_DIR/99-usbkey-gate.conf}

# PAM services that can get the USB gate. Only files that exist are touched;
# the TTY login service (/etc/pam.d/login) is deliberately never gated so it
# remains the emergency way in. Covers Omarchy, common display managers and
# common lock screens on any Arch-based desktop.
USBKEY_PAM_LOGIN_CANDIDATES=(
  omarchy-lock-password omarchy-login
  greetd sddm sddm-autologin gdm-password gdm-autologin gdm-fingerprint gdm-smartcard
  lightdm lightdm-autologin ly cosmic-greeter regreet
)
USBKEY_PAM_LOCK_CANDIDATES=(
  omarchy-lock-fingerprint
  swaylock swaylock-effects hyprlock i3lock waylock gtklock
  xscreensaver xfce4-screensaver mate-screensaver cinnamon-screensaver
  gnome-screensaver kscreenlocker
)
USBKEY_PAM_REQUIRED=("${USBKEY_PAM_LOGIN_CANDIDATES[@]}")
USBKEY_PAM_OPTIONAL=("${USBKEY_PAM_LOCK_CANDIDATES[@]}")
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
  USB_LUKS_UUID=""
  USB_INITRAMFS_HOOK=""
  USB_INITRAMFS_KIND=""
  USB_BOOT_PARAMS=""
  [[ -f $USBKEY_ETC/config && ! -L $USBKEY_ETC/config ]] || return 1
  local key value
  while IFS='=' read -r key value; do
    case $key in
      UUID) USB_UUID=$value ;;
      KEY_SHA256) USB_KEY_SHA256=$value ;;
      LUKS_DEV) USB_LUKS_DEV=$value ;;
      LUKS_SLOT) USB_LUKS_SLOT=$value ;;
      LUKS_UUID) USB_LUKS_UUID=$value ;;
      INITRAMFS_HOOK) USB_INITRAMFS_HOOK=$value ;;
      INITRAMFS_KIND) USB_INITRAMFS_KIND=$value ;;
      BOOT_PARAMS) USB_BOOT_PARAMS=$value ;;
    esac
  done <"$USBKEY_ETC/config"
  USB_INITRAMFS_KIND=${USB_INITRAMFS_KIND:-$USB_INITRAMFS_HOOK}
  [[ -n $USB_UUID && -n $USB_KEY_SHA256 ]]
}

# Print the active mkinitcpio HOOKS assignment(s) from the system config.
usbkey_mkinitcpio_hooks() {
  grep -hE '^[[:space:]]*HOOKS(\+)?=\(' \
    /etc/mkinitcpio.conf /etc/mkinitcpio.conf.d/*.conf 2>/dev/null || true
}

# Print the initramfs kind that can boot this root filesystem:
#   encrypt     mkinitcpio busybox encrypt hook
#   sd-encrypt  mkinitcpio systemd sd-encrypt hook
#   dracut      dracut (systemd-based by default, shell-based if systemd omitted)
usbkey_initramfs_kind() {
  local hooks
  hooks=$(usbkey_mkinitcpio_hooks)
  if grep -qE '(^|[[:space:](])sd-encrypt([[:space:])]|$)' <<<"$hooks"; then
    printf 'sd-encrypt\n'
    return 0
  fi
  if grep -qE '(^|[[:space:](])encrypt([[:space:])]|$)' <<<"$hooks"; then
    printf 'encrypt\n'
    return 0
  fi
  if command -v dracut >/dev/null 2>&1 || [[ -d ${USBKEY_DRACUT_CONF%/*} || -f /etc/dracut.conf ]]; then
    printf 'dracut\n'
    return 0
  fi
  return 1
}

# True when dracut is configured to omit the systemd module (shell-based initrd).
usbkey_dracut_uses_systemd() {
  local conf
  for conf in /etc/dracut.conf "${USBKEY_DRACUT_CONF%/*}"/*.conf; do
    [[ -f $conf ]] || continue
    if grep -qE '^[[:space:]]*omit_dracutmodules\+?=.*([[:space:]"])systemd([[:space:]"]|$)' "$conf"; then
      return 1
    fi
  done
  return 0
}

# ---------------------------------------------------------------------------
# PAM gates
# ---------------------------------------------------------------------------

# Add the USB gate to every supported PAM service that exists. Idempotent.
# Existing files are backed up once as <file>.usbkey.bak (only for emergency
# inspection; strip never restores the backup so later updates are kept).
usbkey_pam_apply() {
  local name file gated=0
  while IFS= read -r name; do
    file=$USBKEY_PAM_DIR/$name
    [[ -f $file && ! -L $file ]] || continue
    if grep -qF "$USBKEY_PAM_CHECK" "$file"; then
      gated=$((gated + 1))
      continue
    fi
    [[ -e $file.usbkey.bak ]] || cp -a -- "$file" "$file.usbkey.bak"
    if head -n1 -- "$file" | grep -q '^#%PAM-1.0'; then
      sed -i "1a\\$USBKEY_PAM_LINE" -- "$file"
    else
      sed -i "1i\\$USBKEY_PAM_LINE" -- "$file"
    fi
    echo "PAM gate added: $file"
    gated=$((gated + 1))
  done < <(printf '%s\n' "${USBKEY_PAM_LOGIN_CANDIDATES[@]}" "${USBKEY_PAM_LOCK_CANDIDATES[@]}")
  if (( gated == 0 )); then
    echo "usbkey: warning: no supported display manager or lock screen PAM service found; PAM gate skipped" >&2
  fi
  return 0
}

# Remove every line that references the USB check from the PAM services.
usbkey_pam_strip() {
  local name file
  while IFS= read -r name; do
    file=$USBKEY_PAM_DIR/$name
    if [[ -f $file && ! -L $file ]] && grep -qF "$USBKEY_PAM_CHECK" "$file"; then
      sed -i "\#$USBKEY_PAM_CHECK#d" -- "$file"
      echo "PAM gate removed: $file"
    fi
    rm -f -- "$file.usbkey.bak"
  done < <(printf '%s\n' "${USBKEY_PAM_LOGIN_CANDIDATES[@]}" "${USBKEY_PAM_LOCK_CANDIDATES[@]}")
}

# ---------------------------------------------------------------------------
# Autologin adapters (loopback to the next boot after a removal)
# ---------------------------------------------------------------------------

usbkey_greetd_has_autologin() {
  [[ -f $USBKEY_GREETD_CONFIG ]] &&
    grep -qE '^[[:space:]]*\[initial_session\][[:space:]]*$' "$USBKEY_GREETD_CONFIG"
}

usbkey_greetd_remove_initial() {
  local config=$USBKEY_GREETD_CONFIG tmp="${USBKEY_GREETD_CONFIG}.usbkey.new"
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { skip = 0 }
    /^[[:space:]]*\[/ {
      if (trim($0) == "[initial_session]") { skip = 1; next }
      skip = 0
    }
    !skip { print }
  ' "$config" >"$tmp" || { rm -f -- "$tmp"; return 1; }
  chmod --reference="$config" -- "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$config"
}

usbkey_sddm_has_autologin() {
  local files=() f
  [[ -f $USBKEY_SDDM_CONF ]] && files+=("$USBKEY_SDDM_CONF")
  for f in "$USBKEY_SDDM_CONF_DIR"/*.conf; do
    [[ -f $f ]] && files+=("$f")
  done
  (( ${#files[@]} )) || return 1
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { sec = ""; user = "" }
    /^[[:space:]]*\[/ { sec = trim($0); next }
    sec == "[Autologin]" && tolower($0) ~ /^[[:space:]]*user[[:space:]]*=/ {
      line = $0; sub(/^[^=]*=/, "", line); user = trim(line)
    }
    END { exit !(user != "") }
  ' "${files[@]}"
}

usbkey_gdm_has_autologin() {
  [[ -f $USBKEY_GDM_CONFIG ]] || return 1
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function val(line) { sub(/^[^=]*=/, "", line); return tolower(trim(line)) }
    BEGIN { sec = ""; enable = ""; timed = ""; user = "" }
    /^[[:space:]]*\[/ { sec = trim($0); next }
    sec == "[daemon]" {
      if ($0 ~ /^[[:space:]]*AutomaticLoginEnable[[:space:]]*=/) enable = val($0)
      if ($0 ~ /^[[:space:]]*AutomaticLogin[[:space:]]*=/) { line = $0; sub(/^[^=]*=/, "", line); user = trim(line) }
      if ($0 ~ /^[[:space:]]*TimedLoginEnable[[:space:]]*=/) timed = val($0)
    }
    END { exit !((enable == "true" || timed == "true") && user != "") }
  ' "$USBKEY_GDM_CONFIG"
}

usbkey_lightdm_has_autologin() {
  local files=() f
  [[ -f $USBKEY_LIGHTDM_CONF ]] && files+=("$USBKEY_LIGHTDM_CONF")
  for f in "$USBKEY_LIGHTDM_CONF_DIR"/*.conf; do
    [[ -f $f ]] && files+=("$f")
  done
  (( ${#files[@]} )) || return 1
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    BEGIN { sec = ""; user = "" }
    /^[[:space:]]*\[/ { sec = trim($0); next }
    sec ~ /^\[Seat/ && tolower($0) ~ /^[[:space:]]*autologin-user[[:space:]]*=/ {
      line = $0; sub(/^[^=]*=/, "", line); user = trim(line)
    }
    END { exit !(user != "") }
  ' "${files[@]}"
}

# Return 0 when $1 (greetd, sddm, gdm, lightdm) is the active display manager
# of this machine. Inactive display manager configs left over from package
# installs are ignored.
usbkey_dm_active() {
  local svc=$1 target
  if [[ -n ${USBKEY_DISPLAY_MANAGER:-} ]]; then
    [[ $USBKEY_DISPLAY_MANAGER == "$svc" || $USBKEY_DISPLAY_MANAGER == "$svc.service" ]]
    return
  fi
  if [[ -L /etc/systemd/system/display-manager.service ]]; then
    target=$(readlink -f -- /etc/systemd/system/display-manager.service 2>/dev/null || true)
    [[ ${target##*/} == "$svc.service" ]]
    return
  fi
  systemctl is-enabled "$svc.service" >/dev/null 2>&1
}

usbkey_autologin_active() {
  usbkey_greetd_has_autologin && return 0
  usbkey_dm_active sddm && usbkey_sddm_has_autologin && return 0
  usbkey_dm_active gdm && usbkey_gdm_has_autologin && return 0
  usbkey_dm_active lightdm && usbkey_lightdm_has_autologin && return 0
  return 1
}

# Turn off every configured graphical autologin for this boot, saving what is
# needed to undo it. Returns 0 when no autologin remains configured.
usbkey_autologin_disable() {
  local state=$USBKEY_STATE_DIR

  if usbkey_greetd_has_autologin; then
    usbkey_state_ensure || true
    if [[ ! -e $state/greetd-config.autologin ]]; then
      cp -a -- "$USBKEY_GREETD_CONFIG" "$state/greetd-config.autologin" 2>/dev/null || true
      chmod 600 -- "$state/greetd-config.autologin" 2>/dev/null || true
    fi
    if command -v omarchy-system-login >/dev/null 2>&1; then
      omarchy-system-login --no-autologin >/dev/null 2>&1 || true
    fi
    if usbkey_greetd_has_autologin; then
      usbkey_greetd_remove_initial || return 1
    fi
    usbkey_greetd_has_autologin && return 1
  fi

  if usbkey_dm_active sddm && usbkey_sddm_has_autologin; then
    mkdir -p -- "$USBKEY_SDDM_CONF_DIR" || return 1
    printf '[Autologin]\nUser=\nRelogin=false\n' >"$USBKEY_SDDM_GATE_DROPIN" || return 1
    chmod 644 -- "$USBKEY_SDDM_GATE_DROPIN" 2>/dev/null || true
    usbkey_sddm_has_autologin && return 1
  fi

  if usbkey_dm_active gdm && usbkey_gdm_has_autologin; then
    usbkey_state_ensure || true
    if [[ ! -e $state/gdm-custom.autologin ]]; then
      cp -a -- "$USBKEY_GDM_CONFIG" "$state/gdm-custom.autologin" 2>/dev/null || true
      chmod 600 -- "$state/gdm-custom.autologin" 2>/dev/null || true
      printf '%s\n' "$USBKEY_GDM_CONFIG" >"$state/gdm-custom.path" 2>/dev/null || true
    fi
    local tmp="${USBKEY_GDM_CONFIG}.usbkey.new"
    awk '
      function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
      BEGIN { sec = "" }
      /^[[:space:]]*\[/ { sec = trim($0); print; next }
      sec == "[daemon]" && /^[[:space:]]*AutomaticLoginEnable[[:space:]]*=/ { print "AutomaticLoginEnable=false"; next }
      sec == "[daemon]" && /^[[:space:]]*TimedLoginEnable[[:space:]]*=/ { print "TimedLoginEnable=false"; next }
      { print }
    ' "$USBKEY_GDM_CONFIG" >"$tmp" || { rm -f -- "$tmp"; return 1; }
    chmod --reference="$USBKEY_GDM_CONFIG" -- "$tmp" 2>/dev/null || true
    mv -f -- "$tmp" "$USBKEY_GDM_CONFIG"
    usbkey_gdm_has_autologin && return 1
  fi

  if usbkey_dm_active lightdm && usbkey_lightdm_has_autologin; then
    mkdir -p -- "$USBKEY_LIGHTDM_CONF_DIR" || return 1
    printf '[Seat:*]\nautologin-user=\n' >"$USBKEY_LIGHTDM_GATE_DROPIN" || return 1
    chmod 644 -- "$USBKEY_LIGHTDM_GATE_DROPIN" 2>/dev/null || true
    usbkey_lightdm_has_autologin && return 1
  fi
  return 0
}

# Restore the autologin configuration saved by usbkey_autologin_disable.
usbkey_autologin_restore() {
  local state=$USBKEY_STATE_DIR restored=0 tmp target

  if [[ -f $state/greetd-config.autologin && -d ${USBKEY_GREETD_CONFIG%/*} ]]; then
    tmp="${USBKEY_GREETD_CONFIG}.usbkey.new"
    if cp -a -- "$state/greetd-config.autologin" "$tmp" &&
      chmod 644 -- "$tmp" &&
      mv -f -- "$tmp" "$USBKEY_GREETD_CONFIG"; then
      rm -f -- "$state/greetd-config.autologin"
      restored=1
    else
      rm -f -- "$tmp"
      usbkey_log "WARNING: could not restore greeter autologin from $state/greetd-config.autologin"
    fi
  fi

  if [[ -f $state/gdm-custom.autologin && -f $state/gdm-custom.path ]]; then
    target=$(<"$state/gdm-custom.path")
    if [[ -n $target && -d ${target%/*} ]]; then
      tmp="${target}.usbkey.new"
      if cp -a -- "$state/gdm-custom.autologin" "$tmp" &&
        chmod 644 -- "$tmp" &&
        mv -f -- "$tmp" "$target"; then
        rm -f -- "$state/gdm-custom.autologin" "$state/gdm-custom.path"
        restored=1
      else
        rm -f -- "$tmp"
        usbkey_log "WARNING: could not restore GDM autologin configuration"
      fi
    fi
  fi

  if [[ -f $USBKEY_SDDM_GATE_DROPIN ]]; then
    rm -f -- "$USBKEY_SDDM_GATE_DROPIN"
    restored=1
  fi
  if [[ -f $USBKEY_LIGHTDM_GATE_DROPIN ]]; then
    rm -f -- "$USBKEY_LIGHTDM_GATE_DROPIN"
    restored=1
  fi

  (( restored )) && usbkey_log "graphical autologin configuration restored"
  return 0
}

# ---------------------------------------------------------------------------
# Graphical session discovery and locking
# ---------------------------------------------------------------------------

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

usbkey_omarchy_shell_available() {
  [[ -x /usr/share/omarchy/bin/omarchy-shell || -x /usr/bin/omarchy-shell ]]
}

# Print "session<TAB>uid<TAB>user<TAB>home" for each active graphical
# (Wayland or X11) user session. Greeter and root sessions are skipped.
usbkey_active_session_list() {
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
    [[ $class == user && ( $type == wayland || $type == x11 ) && $state == active ]] || continue
    [[ -n $uid && -n $name ]] || continue
    [[ $name == root || $name == greeter ]] && continue
    home=$(getent passwd "$name" | cut -d: -f6) || continue
    [[ -n $home && -d /run/user/$uid ]] || continue
    printf '%s\t%s\t%s\t%s\n' "$sid" "$uid" "$name" "$home"
  done
}

# Print "uid<TAB>user<TAB>home" for each active graphical user session.
usbkey_active_sessions() {
  local sid uid name home
  while IFS=$'\t' read -r sid uid name home; do
    [[ -n $uid ]] || continue
    printf '%s\t%s\t%s\n' "$uid" "$name" "$home"
  done < <(usbkey_active_session_list)
}

# Session IDs of a user (for loginctl lock-session).
usbkey_session_ids_for_user() {
  loginctl list-sessions --no-legend 2>/dev/null | awk -v u="$1" '$3 == u { print $1 }'
}

# Ask the user's desktop to lock. Omarchy gets its shell lock; every other
# desktop gets the standard logind Lock signal.
usbkey_lock_session() {
  local uid=$1 name=$2 home=$3 sid
  if usbkey_omarchy_shell_available; then
    usbkey_shell_for_session "$uid" "$name" "$home" lock lock >/dev/null 2>&1 || true
  fi
  for sid in $(usbkey_session_ids_for_user "$name"); do
    loginctl lock-session "$sid" >/dev/null 2>&1 || true
  done
}

# Return 0 when the session is known to be locked. Omarchy reports its own
# state; other desktops may expose LockedHint through logind.
usbkey_session_is_locked() {
  local uid=$1 name=$2 home=$3 sid reply
  if usbkey_omarchy_shell_available; then
    reply=$(usbkey_shell_for_session "$uid" "$name" "$home" lock status 2>/dev/null || true)
    [[ $reply == *'"locked":true'* || $reply == *'"secure":true'* ]] && return 0
  fi
  for sid in $(usbkey_session_ids_for_user "$name"); do
    [[ $(loginctl show-session "$sid" -p LockedHint --value 2>/dev/null) == yes ]] && return 0
  done
  return 1
}

# ---------------------------------------------------------------------------
# Kernel command line management (generic Arch boot loaders)
# ---------------------------------------------------------------------------

# Append missing whitespace-separated tokens from $params to a cmdline value.
_usbkey_tokens_add() {
  local value=$1 params=$2 tok out=$1
  for tok in $params; do
    case " $out " in
      *" $tok "*) ;;
      *) out=${out:+$out }$tok ;;
    esac
  done
  printf '%s' "$out"
}

# Extract the tokens of $params that are missing from $value.
_usbkey_tokens_missing() {
  local value=$1 params=$2 tok out=""
  for tok in $params; do
    case " $value " in
      *" $tok "*) ;;
      *) out=${out:+$out }$tok ;;
    esac
  done
  printf '%s' "$out"
}

# Edit GRUB_CMDLINE_LINUX_DEFAULT in a file: action is add or remove.
usbkey_grub_edit_tokens() {
  local action=$1 params=$2 file=${3:-$USBKEY_GRUB_DEFAULT}
  [[ -f $file ]] || return 0
  local tmp="${file}.usbkey.new"
  awk -v action="$action" -v params="$params" '
    function addtokens(val,   n, p, i, v, m, out, j, keep) {
      n = split(params, p, " "); m = split(val, v, " "); out = ""
      for (i = 1; i <= m; i++) if (v[i] != "") out = (out == "" ? v[i] : out " " v[i])
      for (i = 1; i <= n; i++) {
        keep = 1
        for (j = 1; j <= m; j++) if (v[j] == p[i]) keep = 0
        if (keep) out = (out == "" ? p[i] : out " " p[i])
      }
      return out
    }
    function remtokens(val,   n, p, i, v, m, out, j, keep, hit) {
      n = split(params, p, " "); m = split(val, v, " "); out = ""
      for (i = 1; i <= m; i++) {
        if (v[i] == "") continue
        hit = 0
        for (j = 1; j <= n; j++) if (v[i] == p[j]) hit = 1
        if (!hit) out = (out == "" ? v[i] : out " " v[i])
      }
      return out
    }
    /^[[:space:]]*GRUB_CMDLINE_LINUX_DEFAULT[[:space:]]*=/ {
      line = $0; sub(/^[^=]*=/, "", line)
      gsub(/^[ \t]+|[ \t]+$/, "", line)
      if (substr(line, 1, 1) == "\"" || substr(line, 1, 1) == "\047")
        val = substr(line, 2, length(line) - 2)
      else
        val = line
      val = (action == "add") ? addtokens(val) : remtokens(val)
      print "GRUB_CMDLINE_LINUX_DEFAULT=\"" val "\""
      found = 1
      next
    }
    { print }
    END {
      if (action == "add" && !found)
        print "GRUB_CMDLINE_LINUX_DEFAULT=\"" addtokens("") "\""
    }
  ' "$file" >"$tmp" || { rm -f -- "$tmp"; return 1; }
  chmod --reference="$file" -- "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$file"
}

# Insert missing tokens at the end of every line matching $regex in $file.
usbkey_lines_add_tokens() {
  local file=$1 regex=$2 params=$3
  [[ -f $file ]] || return 0
  local tmp="${file}.usbkey.new"
  awk -v regex="$regex" -v params="$params" '
    function addtokens(val,   n, p, i, v, m, out, j, keep) {
      n = split(params, p, " "); m = split(val, v, " "); out = ""
      for (i = 1; i <= m; i++) if (v[i] != "") out = (out == "" ? v[i] : out " " v[i])
      for (i = 1; i <= n; i++) {
        keep = 1
        for (j = 1; j <= m; j++) if (v[j] == p[i]) keep = 0
        if (keep) out = (out == "" ? p[i] : out " " p[i])
      }
      return out
    }
    $0 ~ regex {
      print addtokens($0)
      next
    }
    { print }
  ' "$file" >"$tmp" || { rm -f -- "$tmp"; return 1; }
  chmod --reference="$file" -- "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$file"
}

# Remove exact tokens from every line matching $regex in $file.
usbkey_lines_remove_tokens() {
  local file=$1 regex=$2 params=$3
  [[ -f $file ]] || return 0
  local tmp="${file}.usbkey.new"
  awk -v regex="$regex" -v params="$params" '
    function remtokens(val,   n, p, i, v, m, out, j, keep, hit) {
      n = split(params, p, " "); m = split(val, v, " "); out = ""
      for (i = 1; i <= m; i++) {
        if (v[i] == "") continue
        hit = 0
        for (j = 1; j <= n; j++) if (v[i] == p[j]) hit = 1
        if (!hit) out = (out == "" ? v[i] : out " " v[i])
      }
      return out
    }
    $0 ~ regex {
      print remtokens($0)
      next
    }
    { print }
  ' "$file" >"$tmp" || { rm -f -- "$tmp"; return 1; }
  chmod --reference="$file" -- "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$file"
}

# Add USB boot parameters to every generic boot configuration that exists.
usbkey_boot_add_params() {
  local params=$1 file dir
  [[ -n $params ]] || return 0

  if [[ -d $USBKEY_CMDLINE_DIR || -f $USBKEY_CMDLINE_DROPIN ]]; then
    mkdir -p -- "$USBKEY_CMDLINE_DIR" || return 1
    printf '%s\n' "$params" >"$USBKEY_CMDLINE_DROPIN" || return 1
    chmod 644 -- "$USBKEY_CMDLINE_DROPIN" 2>/dev/null || true
  elif [[ -f $USBKEY_KERNEL_CMDLINE ]]; then
    usbkey_lines_add_tokens "$USBKEY_KERNEL_CMDLINE" '^[^#]' "$params" || return 1
  fi

  if [[ -d $USBKEY_LIMINE_DROPIN_DIR ]]; then
    printf '# Managed by usbkey\nKERNEL_CMDLINE[default]+=" %s"\n' "$params" >"$USBKEY_LIMINE_DROPIN" || return 1
    chmod 644 -- "$USBKEY_LIMINE_DROPIN" 2>/dev/null || true
  elif [[ -f $USBKEY_LIMINE_CONF ]]; then
    usbkey_lines_add_tokens "$USBKEY_LIMINE_CONF" '^[[:space:]]*cmdline:' "$params" || return 1
  fi

  if [[ -f $USBKEY_GRUB_DEFAULT ]]; then
    usbkey_grub_edit_tokens add "$params" "$USBKEY_GRUB_DEFAULT" || return 1
  fi

  for dir in $USBKEY_LOADER_DIRS; do
    [[ -d $dir ]] || continue
    for file in "$dir"/*.conf; do
      [[ -f $file ]] || continue
      usbkey_lines_add_tokens "$file" '^[[:space:]]*options[[:space:]]' "$params" || return 1
    done
  done
}

# Remove USB boot parameters from every generic boot configuration.
usbkey_boot_remove_params() {
  local params=$1 file dir
  [[ -n $params ]] || return 0

  rm -f -- "$USBKEY_CMDLINE_DROPIN" 2>/dev/null || true
  if [[ -f $USBKEY_KERNEL_CMDLINE ]]; then
    usbkey_lines_remove_tokens "$USBKEY_KERNEL_CMDLINE" '^[^#]' "$params" || return 1
  fi

  rm -f -- "$USBKEY_LIMINE_DROPIN" 2>/dev/null || true
  if [[ -f $USBKEY_LIMINE_CONF ]]; then
    usbkey_lines_remove_tokens "$USBKEY_LIMINE_CONF" '^[[:space:]]*cmdline:' "$params" || return 1
  fi

  if [[ -f $USBKEY_GRUB_DEFAULT ]]; then
    usbkey_grub_edit_tokens remove "$params" "$USBKEY_GRUB_DEFAULT" || return 1
  fi

  for dir in $USBKEY_LOADER_DIRS; do
    [[ -d $dir ]] || continue
    for file in "$dir"/*.conf; do
      [[ -f $file ]] || continue
      usbkey_lines_remove_tokens "$file" '^[[:space:]]*options[[:space:]]' "$params" || return 1
    done
  done
}

# Rebuild initramfs images and boot loader configuration for a generic Arch
# install. $1 is the initramfs kind (encrypt, sd-encrypt, dracut).
usbkey_boot_rebuild() {
  local kind=${1:-} rc=0

  # Rebuild initramfs images first, then the boot loader configuration that
  # references them.
  case $kind in
    encrypt | sd-encrypt)
      if command -v mkinitcpio >/dev/null 2>&1; then
        mkinitcpio -P || rc=1
      fi
      ;;
    dracut)
      if command -v dracut >/dev/null 2>&1; then
        dracut --force --regenerate-all || rc=1
      fi
      ;;
  esac

  if [[ -f $USBKEY_GRUB_DEFAULT ]] && command -v grub-mkconfig >/dev/null 2>&1; then
    grub-mkconfig -o "$USBKEY_GRUB_CFG" || rc=1
  fi

  # limine-entry-tool regenerates /boot/limine.conf from drop-ins. Only call it
  # when the drop-in directory exists; otherwise it would overwrite the static
  # cmdline edits made directly in limine.conf.
  if [[ -d $USBKEY_LIMINE_DROPIN_DIR ]]; then
    if command -v limine-update >/dev/null 2>&1; then
      limine-update || rc=1
    elif command -v limine-mkinitcpio >/dev/null 2>&1; then
      limine-mkinitcpio || rc=1
    fi
  fi
  return "$rc"
}
