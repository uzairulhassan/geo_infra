#!/usr/bin/env bash
set -euo pipefail

# Do not follow redirects. Only accept the expected login redirect.
valid_http() {
  case "$1:$2" in
    page:200) return 0 ;;
    login:302) [[ "$3" == "$4/login/" ]] ;;
    *) return 1 ;;
  esac
}

if [[ "${1:-}" == --test ]]; then
  valid_http page 200 '' ''
  valid_http login 302 http://localhost/login/ http://localhost
  for code in 000 301 302 400 401 403 404 500 502 503; do
    if valid_http page "$code" '' ''; then exit 1; fi
    if valid_http login "$code" http://localhost/error http://localhost; then exit 1; fi
  done
  echo "HTTP acceptance tests passed"
  exit 0
fi

probe() {
  local base=$1 path=$2 mode=$3 response status redirect
  response=$(curl --silent --max-time 5 --output /dev/null --write-out '%{http_code} %{redirect_url}' "$base$path") || return 1
  read -r status redirect <<< "$response"
  echo "$path HTTP $status"
  valid_http "$mode" "$status" "$redirect" "$base"
}

ready() {
  probe http://127.0.0.1:8000 / page &&
  probe http://127.0.0.1:8000 /login/ page &&
  probe http://127.0.0.1:8081 / login &&
  probe http://127.0.0.1:8081 /login/ page
}

for attempt in {1..60}; do
  if ready; then
    sleep 2
    if ready; then echo "Readiness confirmed twice"; exit 0; fi
  fi
  sleep 3
done
echo "Readiness deadline exceeded" >&2
exit 1
