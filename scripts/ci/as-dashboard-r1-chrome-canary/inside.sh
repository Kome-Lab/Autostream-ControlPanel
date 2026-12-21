#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
fail() { printf 'AS_FAIL_%s\n' "$1" >&2; exit 1; }
[[ "$#" == 1 && "$1" == chrome-only && ! -e /case && ! -e /workspace ]] || fail ISOLATION
[[ "$(id -u)" == 1000 && "$(id -g)" == 1000 && ! -e /var/run/docker.sock && ! -e /run/docker.sock &&
   -z "${GITHUB_TOKEN:-}" && -z "${ACTIONS_RUNTIME_TOKEN:-}" ]] || fail ISOLATION
shopt -s nullglob
interfaces=(/sys/class/net/*)
[[ "${#interfaces[@]}" == 1 && "${interfaces[0]}" == /sys/class/net/lo ]] || fail ISOLATION
awk 'NR > 1 { bad=1 } END { exit bad }' /proc/net/route || fail ISOLATION
awk '$NF != "lo" { bad=1 } END { exit bad }' /proc/net/ipv6_route || fail ISOLATION
grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/self/status || fail ISOLATION
[[ "$(node --version)" == v26.5.0 ]] || fail ISOLATION
cd /tmp
export AUTOSTREAM_BROWSER_PATH=/opt/as/chrome-linux64/chrome
export XDG_RUNTIME_DIR
XDG_RUNTIME_DIR="$(mktemp -d /tmp/as-dashboard-runtime.XXXXXXXX)"
timeout -k 3s 10s "$AUTOSTREAM_BROWSER_PATH" --version >/tmp/as-chrome-version.stdout 2>/tmp/as-chrome-version.stderr || fail VERSION
node --input-type=module - /tmp/as-chrome-version.stdout <<'JS' || fail VERSION
import {readFileSync,statSync} from 'node:fs';
const path=process.argv[2];
const bounded=statSync(path).size<=4096;
const raw=bounded?readFileSync(path,'utf8'):'';
const withoutFinalLf=raw.replace(/\n$/,'');
const tail=/[ \t\r\n]$/.test(withoutFinalLf)?'YES':'NO';
const normalized=withoutFinalLf.replace(/[ \t\r\n]+$/,'');
const strict=/^Google Chrome(?: for Testing)? ([0-9]{1,5}(?:\.[0-9]{1,5}){3})$/.exec(normalized);
const token=/(?:^|[ \t])([0-9]{1,5}(?:\.[0-9]{1,5}){3})$/.exec(normalized)?.[1]??'UNRECOGNIZED';
const good=bounded&&strict?.[1]==='158.0.8127.88'&&process.env.AS_EXPECT_CHROME==='158.0.8127.88';
console.log('AS_DIAG stage=VERSION result='+(good?'MATCH':'MISMATCH')+' parsed='+token+' trailing_whitespace='+(bounded?tail:'UNKNOWN'));
process.exitCode=good?0:12;
JS
profile="$(mktemp -d /tmp/as-dashboard-canary.XXXXXXXX)"
if ! timeout -k 5s 40s "$AUTOSTREAM_BROWSER_PATH" --headless --lang=en-US --disable-background-networking \
  --disable-component-update --no-first-run --user-data-dir="$profile" \
  --dump-dom chrome://sandbox/ >/tmp/as-sandbox.html 2>/tmp/as-sandbox.stderr; then
  grep -iq 'apparmor' /tmp/as-sandbox.stderr && printf '%s\n' 'AS_DIAG_APPARMOR_MENTION' || :
  grep -iq 'no usable sandbox' /tmp/as-sandbox.stderr && fail NO_USABLE_SANDBOX
  fail SANDBOX
fi
node --input-type=module - <<'JS' || fail SANDBOX
import { readFileSync } from 'node:fs';
const raw = readFileSync('/tmp/as-sandbox.html', 'utf8').replace(/<script\b[^>]*>[\s\S]*?<\/script>/gi, '');
const adequate = /<[^>]+\bid=["']evaluation["'][^>]*>\s*You are adequately sandboxed\.\s*</i.test(raw);
const seccomp = /<td[^>]*>\s*Seccomp-BPF sandbox\s*<\/td>\s*<td[^>]*>\s*Yes\s*<\/td>/i.test(raw);
if (!adequate || !seccomp) process.exit(1);
JS
printf '%s\n' 'AS_CHROME_CANARY_PASS isolation=PASS version=158.0.8127.88 seccomp=YES dashboard=0/2_NOT_RUN'
exit 0
