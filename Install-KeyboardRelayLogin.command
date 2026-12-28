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
    /usr/bin/sudo /bin/bash -s -- "$rule" "$helper" "$account" <<'REMOVE'
set -euo pipefail
rule=$1 helper=$2 account=$3
if [[ -e $rule || -L $rule || -e $helper || -L $helper ]]; then
    if [[ ! -f $rule || -L $rule ]] ||
        ! /usr/bin/grep -Fxq -- "$account ALL=(root) NOPASSWD: $helper relay ACH105" "$rule"; then
        printf '%s\n' 'Remove login startup from the desktop account that installed it.' >&2
        exit 1
    fi
    /bin/rm -f "$rule" "$helper"
fi
REMOVE
    /bin/launchctl bootout "$domain/$label" 2>/dev/null || true
    /bin/rm -f "$agent" "$base/login-mouse"
    exit
fi
mouse='MX Master 4'
if [[ $# == 2 && $1 == --mouse && -n $2 && $2 != *$'\n'* ]]; then
    mouse=$2
    shift 2
fi
if [[ $# != 0 || ! -r "$base/build-relay-helper.sh" || ! -x "$base/Start-KeyboardRelayAtLogin.command" ]]; then
    printf '%s\n' 'Install the project in ~/Applications/MacInputSwitch before installing login startup.' >&2
    exit 1
fi
if [[ -e $helper || -e $rule || -e $agent ]]; then
    printf '%s\n' 'Remove the previous login installation with --remove before reinstalling.' >&2
    exit 1
fi
python=$(command -v python3 || true)
if [[ -x /opt/homebrew/bin/python3 ]]; then python=/opt/homebrew/bin/python3; fi
if [[ -z $python ]]; then
    printf '%s\n' 'Install Python 3.8 or newer.' >&2
    exit 1
fi
"$python" "$base/keyboard-relay.py" --validate-mouse --mouse "$mouse"
/bin/launchctl print "$domain" >/dev/null
mkdir -p "$base/bin"
output=$(mktemp "$base/bin/abko-access.XXXXXX")
trap 'rm -f "$output"' EXIT
/bin/bash "$base/build-relay-helper.sh" "$base" "$output"
checksum=$(/usr/bin/shasum -a 256 -- "$output")
/usr/bin/sudo /bin/bash -s -- "$output" "${checksum%% *}" "$helper" "$rule" "$account" <<'INSTALL'
set -euo pipefail
source=$1 expected=$2 helper=$3 rule=$4 account=$5
[[ ! -e $helper && ! -e $rule ]]
staging=$(/usr/bin/mktemp -d /private/var/tmp/mac-input-switch.XXXXXX)
temporary=
trap '/bin/rm -f "$staging/abko-access" "${temporary:-$staging/unused}"; /bin/rmdir "$staging"' EXIT
/usr/bin/install -o root -g wheel -m 0755 "$source" "$staging/abko-access"
checksum=$(/usr/bin/shasum -a 256 -- "$staging/abko-access")
if [[ "${checksum%% *}" != "$expected" ]]; then
    printf '%s\n' 'The HID helper changed before it could be installed.' >&2
    exit 1
fi
temporary=$(/usr/bin/mktemp /private/etc/sudoers.d/mac-input-switch.XXXXXX)
printf '%s ALL=(root) NOPASSWD: %s relay ACH105\n' "$account" "$helper" > "$temporary"
chown root:wheel "$temporary"
chmod 0440 "$temporary"
/usr/sbin/visudo -cf "$temporary"
if [[ ! -d ${helper%/*} ]]; then /usr/bin/install -d -o root -g wheel -m 0755 "${helper%/*}"; fi
/usr/bin/install -o root -g wheel -m 0755 "$staging/abko-access" "$helper"
if ! /usr/bin/install -o root -g wheel -m 0440 "$temporary" "$rule" || ! /usr/sbin/visudo -c; then
    rm -f "$rule" "$helper"
    exit 1
fi
INSTALL

rollback() {
    /bin/rm -f "$output"
    /bin/launchctl bootout "$domain/$label" 2>/dev/null || true
    /bin/rm -f "$agent" "$base/login-mouse"
    /usr/bin/sudo /bin/rm -f "$rule" "$helper"
}
trap rollback EXIT
mkdir -p "$HOME/Library/LaunchAgents"
if [[ $(/usr/bin/sudo -kn "$helper" relay ACH105 </dev/null) != STARTED ]]; then
    exit 1
fi
(umask 077; printf '%s\n' "$mouse" > "$base/login-mouse")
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
mv -f "$output" "$base/bin/abko-access"
/bin/launchctl bootstrap "$domain" "$agent"
trap - EXIT
printf '%s\n' 'Login startup installed. To test it now, stop the current relay and run the login launcher from the Mac desktop.'
