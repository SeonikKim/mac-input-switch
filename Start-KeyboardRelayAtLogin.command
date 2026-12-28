#!/bin/bash
set -eu
umask 077

base="$HOME/Applications/MacInputSwitch"
python=$(command -v python3 || true)
if [[ -x /opt/homebrew/bin/python3 ]]; then python=/opt/homebrew/bin/python3; fi
if [[ -z $python ]]; then
    printf '%s\n' 'Install Python 3.8 or newer.' >&2
    exit 1
fi

if "$python" "$base/keyboard-relay.py" --status >/dev/null 2>&1; then exit 0; fi
language=en
if [[ -r $base/language ]] && [[ $(cat "$base/language") == ko ]]; then language=ko; fi
mouse='MX Master 4'
if [[ -s $base/login-mouse ]]; then IFS= read -r mouse < "$base/login-mouse"; fi
/usr/bin/nohup "$python" "$base/keyboard-relay.py" --login-relay --language "$language" --mouse "$mouse" \
    </dev/null >> "$base/KeyboardRelay.log" 2>&1 &
