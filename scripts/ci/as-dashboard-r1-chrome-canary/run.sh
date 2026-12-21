#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
readonly REPO='Kome-Lab/Autostream-ControlPanel'
readonly WORKFLOW='.github/workflows/as-dashboard-r1-chrome-canary.yml'
# Contemporaneous R1 context only; this canary neither checks out nor runs that product.
readonly R1_CONTEXT='8232e03559f49988d28d679565fe875a58929a0d'
readonly CHROME_VERSION='158.0.8127.88'
readonly CHROME_ZIP_SHA256='59e3b43f8b3aaa292238fbdcfb36a93127debd53e212510dcdc2cc8812b4b57e'
readonly SNAPSHOT='20261219T223927Z'
readonly SECURITY_SNAPSHOT='20261219T175301Z'
readonly PACKAGES_SHA256='34654540f4d7598f5588880fc5e8546071bfb09df2d4bae0e5a4fda8943dd116'
readonly DRIVER="$(cd -- "$(dirname -- "$0")" && pwd -P)"
cid=''
finish() {
  local rc=$?
  if [[ "$cid" =~ ^[0-9a-f]{64}$ ]] && ! docker rm -f "$cid" >/dev/null 2>&1; then
    printf '%s\n' 'AS_CHROME_CANARY_CLEANUP_UNCONFIRMED' >&2
    rc=1
  fi
  printf '%s\n' 'AS_R1_DASHBOARD=0/2_NOT_RUN'
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
die() { printf 'AS_CHROME_CANARY_BLOCKED: %s\n' "$1" >&2; exit 1; }
[[ "$#" == 1 && "$1" == chrome-only && "${AS_CANARY_MODE:-}" == chrome-only ]] || die 'chrome-only mode required'
[[ "${GITHUB_REPOSITORY:-}" == "$REPO" && "${GITHUB_REF:-}" == refs/heads/main &&
   "${GITHUB_WORKFLOW_REF:-}" == "$REPO/$WORKFLOW@refs/heads/main" &&
   "${GITHUB_WORKFLOW_SHA:-}" =~ ^[0-9a-f]{40}$ &&
   "${GITHUB_EVENT_NAME:-}" == workflow_dispatch && "${GITHUB_RUN_ATTEMPT:-}" == 1 &&
   "${GITHUB_ACTOR:-}" == Jumala9163 && "${GITHUB_TRIGGERING_ACTOR:-}" == Jumala9163 &&
   "${RUNNER_KIND:-}" == github-hosted && "${RUNNER_OS:-}" == Linux && "${RUNNER_ARCH:-}" == X64 &&
   "${AS_ALLOW_PUBLIC_PREPARATION:-}" == true &&
   "${AS_APPROVAL_REF:-}" =~ ^AS-[A-Za-z0-9-]{6,64}$ ]] || die 'owner, workflow, runner, or public-preparation scope mismatch'
[[ "${GITHUB_RUN_ID:-}" =~ ^[0-9]+$ && -d "${RUNNER_TEMP:-}" &&
   -n "${GITHUB_STEP_SUMMARY:-}" ]] || die 'missing Actions execution identity'
for tool in docker git curl python3 sha256sum timeout; do
  command -v "$tool" >/dev/null || die "missing runner tool: $tool"
done
[[ "$(git -C "$DRIVER" rev-parse --verify HEAD)" == "$GITHUB_WORKFLOW_SHA" ]] || die 'driver differs from the workflow commit'
scratch="$(mktemp -d "$RUNNER_TEMP/as-chrome-canary.XXXXXXXX")"
context="$scratch/context"
mkdir -p "$context" "$scratch/docker-config"
unset DOCKER_HOST DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH
export DOCKER_CONFIG="$scratch/docker-config"
[[ "$(docker context inspect default --format '{{.Endpoints.docker.Host}}')" == unix:///var/run/docker.sock ]] ||
  die 'Docker context is not the standard local runner daemon'
# Explicit inclusion list: this image cannot acquire the product source or r1 fixture.
for file in Dockerfile inside.sh; do
  [[ -f "$DRIVER/$file" && ! -L "$DRIVER/$file" ]] || die 'invalid canary staging file'
  cp -- "$DRIVER/$file" "$context/"
done
curl --proto '=https' --tlsv1.2 --silent --show-error --fail --max-time 180 \
  "https://storage.googleapis.com/chrome-for-testing-public/$CHROME_VERSION/linux64/chrome-linux64.zip" \
  --output "$context/chrome.zip" || die 'fixed official Chrome ZIP unavailable'
printf '%s  %s\n' "$CHROME_ZIP_SHA256" "$context/chrome.zip" | sha256sum --check --status || die 'Chrome ZIP digest differs'
docker build --platform linux/amd64 --target chrome-canary --iidfile "$scratch/iid" \
  --build-arg "DEBIAN_SNAPSHOT=$SNAPSHOT" \
  --build-arg "DEBIAN_SECURITY_SNAPSHOT=$SECURITY_SNAPSHOT" \
  --build-arg "DEBIAN_PACKAGES_SHA256=$PACKAGES_SHA256" \
  --file "$context/Dockerfile" "$context" >"$scratch/prep.log" 2>&1 || die 'pinned public preparation or package manifest failed'
image="$(cat -- "$scratch/iid")"
[[ "$image" =~ ^sha256:[0-9a-f]{64}$ ]] || die 'unexpected local image identity'
cid="$(docker create --name "as-chrome-canary-$GITHUB_RUN_ID" --network none \
  --user 1000:1000 --cap-drop ALL --security-opt no-new-privileges:true \
  --pids-limit 512 --cpus 2 --memory 6g --shm-size 512m --init \
  --entrypoint /usr/bin/env "$image" -i PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 HOME=/home/node \
  "AS_EXPECT_CHROME=$CHROME_VERSION" /bin/bash /opt/as/inside.sh chrome-only)"
[[ "$cid" =~ ^[0-9a-f]{64}$ ]] || die 'unexpected container identity'
docker inspect "$cid" | python3 -c '
import json, sys
c = json.load(sys.stdin)[0]
h = c["HostConfig"]
n = c["NetworkSettings"]
expected_argv = ["-i", "PATH=/usr/local/bin:/usr/bin:/bin", "LANG=C.UTF-8", "HOME=/home/node",
                 "AS_EXPECT_CHROME=158.0.8127.88", "/bin/bash", "/opt/as/inside.sh", "chrome-only"]
checks = (h["NetworkMode"] == "none", set(n.get("Networks") or {}) <= {"none"},
          not h["Privileged"], not h.get("CapAdd"), h.get("CapDrop") == ["ALL"],
          not h.get("Binds"), not h.get("PortBindings"), not h.get("PublishAllPorts"),
          not c["Mounts"], not h.get("PidMode"), h.get("IpcMode") != "host",
          not h.get("Devices"), h.get("SecurityOpt") == ["no-new-privileges:true"],
          c["Config"]["User"] == "1000:1000", c["Config"]["Entrypoint"] == ["/usr/bin/env"],
          c["Config"]["Cmd"] == expected_argv)
if not all(checks):
    raise SystemExit("AS_CHROME_CANARY_BLOCKED: runtime inspect mismatch")
' || die 'runtime isolation not proven before start'

# Keep raw Chrome and package output on this ephemeral runner, not in public Actions logs.
if ! timeout -k 5s 80s docker start --attach "$cid" >"$scratch/runtime.log" 2>&1; then
  stage=RUNTIME_UNCONFIRMED
  grep -Fxq 'AS_FAIL_ISOLATION' "$scratch/runtime.log" && stage=ISOLATION || :
  grep -Fxq 'AS_FAIL_VERSION' "$scratch/runtime.log" && stage=VERSION || :
  grep -Fxq 'AS_FAIL_SANDBOX' "$scratch/runtime.log" && stage=SANDBOX || :
  grep -Fxq 'AS_FAIL_NO_USABLE_SANDBOX' "$scratch/runtime.log" && stage=NO_USABLE_SANDBOX || :
  if grep -Fxq 'AS_DIAG_APPARMOR_MENTION' "$scratch/runtime.log"; then
    printf '%s\n' 'AS_DIAG_APPARMOR_MENTION (not a confirmed cause)'
  fi
  die "$stage"
fi
[[ "$(docker inspect -f '{{.State.Status}} {{.State.ExitCode}}' "$cid")" == 'exited 0' ]] || die 'Chrome canary container did not exit normally'
[[ "$(grep -Fxc 'AS_CHROME_CANARY_PASS isolation=PASS version=158.0.8127.88 seccomp=YES dashboard=0/2_NOT_RUN' "$scratch/runtime.log" || :)" == 1 ]] ||
  die 'exact Chrome canary terminal receipt missing'
docker rm "$cid" >/dev/null || die 'owned stopped container could not be removed'
cid=''
image_snapshot="${ImageVersion:-UNREPORTED}"
[[ "$image_snapshot" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || image_snapshot=UNREPORTED
{
  printf '%s\n' 'Chrome sandbox canary: PASS. Dashboard: 0/2 NOT_RUN.'
  printf 'Platform: GitHub-hosted ubuntu-24.04 / linux-amd64. R1 reference: %s.\n' "$R1_CONTEXT"
  printf 'Chrome: %s, ZIP SHA-256: %s. Debian manifest SHA-256: %s.\n' "$CHROME_VERSION" "$CHROME_ZIP_SHA256" "$PACKAGES_SHA256"
  printf 'Image snapshot (reported by runner): %s. Container image ID: %s.\n' "$image_snapshot" "$image"
} | tee -a "$GITHUB_STEP_SUMMARY"
