#!/bin/bash
set -euo pipefail

base="$HOME/Applications/MacInputSwitch"
label=local.mac-input-switch.login
domain="gui/$(id -u)"
agent="$HOME/Library/LaunchAgents/$label.plist"
helper=/Library/PrivilegedHelperTools/local.mac-input-switch.abko-access
rule=/private/etc/sudoers.d/mac-input-switch-login
account=$(id -un)

if [[ ! $account =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ || $(id -u) == 0 ]]; then
    printf '%s\n' 'Run this as the desktop user.' >&2
    exit 1
fi
if [[ ${1:-} == --remove && $# == 1 ]]; then
    "$base/Start-KeyboardRelay.command" --stop
    /bin/launchctl bootout "$domain/$label" 2>/dev/null || true
    /usr/bin/sudo /bin/rm -f "$rule" "$helper"
    /bin/rm -f "$agent"
    exit 0
fi
if [[ $# != 0 || ! -x "$base/bin/abko-access" || ! -x "$base/Start-KeyboardRelayAtLogin.command" ]]; then
    printf '%s\n' 'Install the project in ~/Applications/MacInputSwitch and run the normal relay once before installing login startup.' >&2
    exit 1
fi
if [[ -e $helper || -e $rule || -e $agent ]]; then
    printf '%s\n' 'Remove the previous login installation with --remove before reinstalling.' >&2
    exit 1
fi
/bin/launchctl print "$domain" >/dev/null
/usr/bin/sudo /bin/bash -s -- "$base/bin/abko-access" "$helper" "$rule" "$account" <<'INSTALL'
set -euo pipefail
source=$1 helper=$2 rule=$3 account=$4
[[ ! -e $helper && ! -e $rule ]]
temporary=$(mktemp /private/etc/sudoers.d/mac-input-switch.XXXXXX)
trap 'rm -f "$temporary"' EXIT
printf '%s ALL=(root) NOPASSWD: %s relay ACH105\n' "$account" "$helper" > "$temporary"
chown root:wheel "$temporary"
chmod 0440 "$temporary"
/usr/sbin/visudo -cf "$temporary"
if [[ ! -d ${helper%/*} ]]; then /usr/bin/install -d -o root -g wheel -m 0755 "${helper%/*}"; fi
/usr/bin/install -o root -g wheel -m 0755 "$source" "$helper"
if ! /usr/bin/install -o root -g wheel -m 0440 "$temporary" "$rule" || ! /usr/sbin/visudo -c; then
    rm -f "$rule" "$helper"
    exit 1
fi
INSTALL

rollback() {
    /bin/launchctl bootout "$domain/$label" 2>/dev/null || true
    /bin/rm -f "$agent"
    /usr/bin/sudo /bin/rm -f "$rule" "$helper"
}
trap rollback EXIT
mkdir -p "$HOME/Library/LaunchAgents"
if ! /usr/bin/sudo -n -l "$helper" relay ACH105 >/dev/null; then
    exit 1
fi
/usr/bin/plutil -create xml1 "$agent"
/usr/bin/plutil -insert Label -string "$label" "$agent"
/usr/bin/plutil -insert RunAtLoad -bool true "$agent"
/usr/bin/plutil -insert LimitLoadToSessionType -string Aqua "$agent"
/usr/bin/plutil -insert ProgramArguments -array "$agent"
index=0
for argument in /usr/bin/open -g -a Terminal "$base/Start-KeyboardRelayAtLogin.command"; do
    /usr/bin/plutil -insert "ProgramArguments.$index" -string "$argument" "$agent"
    index=$((index + 1))
done
/bin/launchctl bootstrap "$domain" "$agent"
trap - EXIT
printf '%s\n' 'Login startup installed. To test it now, stop the current relay and run the login launcher from the Mac desktop.'
