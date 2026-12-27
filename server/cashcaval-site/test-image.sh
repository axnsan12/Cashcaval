#!/usr/bin/env bash
# Runs the site image the way the server does (read-only, no capabilities) and checks what it
# serves.
#
#   test-image.sh IMAGE [--full] [--api API_IMAGE]
#
# Without options it checks the pages, the callback, the IP echo, assetlinks.json and the redirects.
# --full also checks the web app and latest.json, which a deploy adds. --api also runs Cashcaval's server
# image as cashcaval-api on a network the two share, as the server does, and checks /api/ through
# nginx.
set -euo pipefail

image=$1
shift
full=
api_image=
while [ $# -gt 0 ]; do
  case $1 in
    --full) full=--full; shift ;;
    --api) api_image=$2; shift 2 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
done
name="cashcaval-site-test-$$"
api_name="cashcaval-api-test-$$"
network="cashcaval-test-$$"

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- site container log ---" >&2
    docker logs "$name" >&2 || true
    if [ -n "$api_image" ]; then
      echo "--- API container log ---" >&2
      docker logs "$api_name" >&2 || true
    fi
  fi
  docker rm --force "$name" "$api_name" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  exit "$status"
}
trap cleanup EXIT

network_options=()
if [ -n "$api_image" ]; then
  docker network create "$network" >/dev/null
  network_options=(--network "$network")
  # Test settings: a made-up client and a random key. The checks never reach Google.
  docker run --detach --name "$api_name" --network "$network" --network-alias cashcaval-api \
    --read-only --cap-drop ALL --security-opt no-new-privileges:true \
    --env CASHCAVAL_GOOGLE_CLIENT_ID=test.apps.googleusercontent.com \
    --env CASHCAVAL_GOOGLE_CLIENT_SECRET=test-secret \
    --env "CASHCAVAL_COOKIE_KEY=$(head -c 32 /dev/urandom | base64)" \
    "$api_image" >/dev/null
fi

docker run --detach --name "$name" "${network_options[@]}" --read-only --tmpfs /tmp \
  --cap-drop ALL --security-opt no-new-privileges:true --publish 127.0.0.1::8080 \
  "$image" >/dev/null
port=$(docker port "$name" 8080/tcp | head -n 1 | sed 's/.*://')
base="http://127.0.0.1:$port"

for _ in $(seq 1 30); do
  curl --silent --output /dev/null "$base/eb/ip" && break
  sleep 1
done

failed=0
fail() {
  echo "FAIL $1" >&2
  failed=1
}

# Prints "<status>|<content type>|<cache-control>|<location>" for a path.
head_of() {
  curl --silent --output /dev/null \
    --write-out '%{http_code}|%{content_type}|%header{cache-control}|%header{location}' \
    "${@:2}" "$base$1"
}

# expect PATH PATTERN [curl options]: the head_of line must match the shell pattern.
expect() {
  local got
  got=$(head_of "$1" "${@:3}")
  # shellcheck disable=SC2053
  [[ $got == $2 ]] || fail "$1: got $got, expected $2"
}

# body_has PATH TEXT: the body must contain TEXT. The body is read whole first: grep --quiet stops
# at the first match, and under pipefail a curl still writing into the closed pipe fails the check.
body_has() {
  local body
  body=$(curl --silent "$base$1")
  grep --quiet --fixed-strings -- "$2" <<< "$body" || fail "$1: no \"$2\" in the body"
}

expect / '200|text/html*|no-cache|'
body_has / 'href="/policy.html"'
expect /policy.html '200|text/html*|no-cache|'
body_has /policy.html 'drive.appdata'
body_has /policy.html 'id="terms"'
expect /faq.html '200|text/html*|no-cache|'
body_has /faq.html 'id="app-links"'
body_has /faq.html 'id="import-csv-data"'
body_has /policy.html 'id="app-scan"'
# The site's pages link to each other, to anchors and to files of the site. Every such target must exist.
for page in / /faq.html /policy.html; do
  expect "$page" '200|text/html*|no-cache|'
  for link in $(curl --silent "$base$page" | grep -oE '(href|src|poster)="/?[^":]*"' | sed -E 's/^[a-z]+="//; s/"$//' | sort -u); do
    target=${link%%#*} anchor=
    [[ $link == *#* ]] && anchor=${link#*#}
    # The web app is there only after a deploy.
    [[ $target == /app/* ]] && continue
    [ -n "$target" ] || target=$page
    expect "$target" '200|*'
    [ -z "$anchor" ] || body_has "$target" "id=\"$anchor\""
  done
done
expect /media/budgets.webm '200|video/webm*|no-cache|'
expect /media/budgets.webp '200|image/webp*|no-cache|'
expect /media.js '200|*javascript*|no-cache|'
expect /style.css '200|text/css*|no-cache|'
expect /home.js '200|*javascript*|no-cache|'
expect /privacy.html '301|*|*|*/policy.html'
expect /missing.html '404|*'

expect '/eb/callback?code=check&state=check' '200|text/html*|no-store|'
address=$(curl --silent --header 'X-Real-IP: 203.0.113.7' "$base/eb/ip")
[ "$address" = 203.0.113.7 ] || fail "/eb/ip: got \"$address\""
expect /.well-known/assetlinks.json '200|application/json*|*|'

expect '/addTransaction?amount=-4.50&title=Coffee' '302|*|*|*/app/addTransaction?amount=-4.50&title=Coffee'
expect /walletPage '302|*|*|*/app/walletPage'
expect /file '302|*|*|*/app/file'
expect /app '301|*|*|*/app/'

if [ "$full" = --full ]; then
  expect /app/ '200|text/html*|no-cache|'
  body_has /app/ '<base href="/app/">'
  expect /app/flutter_bootstrap.js '200|*javascript*|no-cache|'
  expect /app/sqlite3.wasm '200|application/wasm|no-cache|'
  # A route inside the web app falls back to its index.html.
  body_has '/app/budgetPage?budgetPk=1' '<base href="/app/">'
  expect /download/latest.json '200|application/json*|no-cache|'
  body_has /download/latest.json '"sha256"'
fi

if [ -n "$api_image" ]; then
  for _ in $(seq 1 20); do
    curl --silent --fail --output /dev/null "$base/api/health" && break
    sleep 0.5
  done
  expect /api/health '200|application/json*|no-store|'
  body_has /api/health '{"ok":true}'
  # Requests to the auth routes need the site's origin and X-Requested-With.
  expect /api/auth/google/token '403|application/json*|no-store|' --request POST
  site=(--header 'Origin: https://cashcaval.cvjd.me' --header 'X-Requested-With: XMLHttpRequest')
  expect /api/auth/google/token '401|application/json*|no-store|' --request POST "${site[@]}"
  expect /api/missing '404|application/json*|*|'
  docker exec "$api_name" /cashcaval-server --health || fail "the API's health check failed"
fi

[ "$failed" -eq 0 ] || exit 1
echo "The image serves every page it should."
