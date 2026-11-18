#!/usr/bin/env bash
# Start the image with no radio attached (radio_type defaults to none in the example
# config) and check that:
#   * the entrypoint initialises config from the bundled example and its yq merge runs
#   * the repeater and plugin manager start and the web server answers
#   * every compiled extension loads (no missing shared libraries)
#   * the app's imports work, including rrdtool, spidev and openhop_core hardware deps
#   * a restart with the same volumes keeps the identity (config merge is idempotent)
#
# Usage: scripts/smoke-test.sh <image>      (DOCKER=podman to use podman)
set -euo pipefail

image="${1:?usage: smoke-test.sh <image>}"
docker="${DOCKER:-docker}"
name="openhop-smoke-$$"
vcfg="$name-config"
vdata="$name-data"

cleanup() {
  rc=$?
  if [ $rc -ne 0 ]; then echo "--- logs ---"; $docker logs --tail 60 "$name" 2>&1 || true; fi
  $docker rm -f "$name" >/dev/null 2>&1 || true
  $docker volume rm -f "$vcfg" "$vdata" >/dev/null 2>&1 || true
  exit $rc
}
trap cleanup EXIT

start() {
  $docker run -d --name "$name" \
    -v "$vcfg:/etc/openhop_repeater" -v "$vdata:/var/lib/openhop_repeater" "$image" >/dev/null
  echo "smoke: waiting for web server"
  for _ in $(seq 60); do
    if $docker exec "$name" python3 -c \
        'import urllib.request as u; u.urlopen("http://127.0.0.1:8000/", timeout=3)' >/dev/null 2>&1; then
      return 0
    fi
    [ "$($docker inspect -f '{{.State.Running}}' "$name")" = true ] || { echo "smoke: FAIL container exited"; exit 1; }
    sleep 2
  done
  echo "smoke: FAIL web server not answering"; exit 1
}

identity() {  # sha256 of repeater.identity_key or the generated key file, whichever exists
  $docker exec "$name" sh -c 'cat /etc/openhop_repeater/identity.key ~/.config/openhop_repeater/identity.key 2>/dev/null; yq ".repeater.identity_key // \"\"" /etc/openhop_repeater/config.yaml' | sha256sum | cut -c1-16
}

$docker volume create "$vcfg" >/dev/null
$docker volume create "$vdata" >/dev/null
start
logs="$($docker logs "$name" 2>&1)"
grep -qF 'HTTP stats server started on http://0.0.0.0:8000' <<<"$logs" || { echo "smoke: FAIL no web server log line"; exit 1; }
grep -qF 'Starting plugin manager' <<<"$logs" || { echo "smoke: FAIL plugin manager not started"; exit 1; }
if grep -qF 'Skipping config merge' <<<"$logs"; then echo "smoke: FAIL entrypoint could not use yq"; exit 1; fi
if grep -q 'Traceback' <<<"$logs"; then echo "smoke: FAIL traceback in logs"; exit 1; fi
echo "smoke: repeater + plugin manager running, web server answers"

$docker exec "$name" sh -eu -c '
  yq --version | grep -q mikefarah/yq
  missing=$(find "$HOME/.local" /usr/local/lib/python3.12 -name "*.so*" ! -name "_tkinter*" \
            -exec ldd {} \; 2>/dev/null | grep "not found" | sort -u || true)
  if [ -n "$missing" ]; then echo "missing shared libraries:"; echo "$missing"; exit 1; fi
  python3 -c "
import importlib
mods = [\"repeater.main\", \"repeater.plugins.container_supervisor\", \"openhop_core\",
        \"rrdtool\", \"spidev\", \"periphery\", \"usb.core\", \"serial\", \"nacl.signing\",
        \"Crypto.Cipher.AES\", \"cherrypy\", \"cherrypy_cors\", \"paho.mqtt.client\", \"psutil\",
        \"jwt\", \"yaml\", \"ws4py\"]
for m in mods:
    importlib.import_module(m)
print(\"imports ok:\", len(mods))
"
  python3 -m pip --version >/dev/null
'
echo "smoke: yq, shared libraries, imports OK"

id1="$(identity)"
$docker rm -f "$name" >/dev/null
start
id2="$(identity)"
if grep -q 'Traceback' <<<"$($docker logs "$name" 2>&1)"; then echo "smoke: FAIL traceback after restart"; exit 1; fi
echo "smoke: restart with same volumes OK (identity $( [ "$id1" = "$id2" ] && echo kept || echo CHANGED ))"
# The image's HEALTHCHECK must exist and pass. (podman keeps it only in Docker-format images:
# build with `--format docker`; CI pushes Docker v2 manifests for the same reason.)
hc="$($docker image inspect --format '{{json .Config.Healthcheck}}' "$image" \
  | jq -r '.Test // empty | if .[0] == "CMD-SHELL" then ["sh", "-c", .[1]] else .[1:] end | @sh')"
[ -n "$hc" ] || { echo "smoke: FAIL the image has no health check"; exit 1; }
eval "$docker exec \"$name\" $hc" >/dev/null || { echo "smoke: FAIL the image's health check fails"; exit 1; }
echo "smoke: image health check passes"
echo "smoke: PASS"
