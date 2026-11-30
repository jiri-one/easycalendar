#!/usr/bin/env bash
set -euo pipefail

db=easycalendar-test-db
dav=easycalendar-test-dav
network=easycalendar-test-net
volume=easycalendar-test-pg
admin=easycalendar-test-admin
proxy=easycalendar-test-caddy
proxy_url=http://127.0.0.1:18143
postgres=docker.io/library/postgres:17-alpine
image=registry.gitlab.com/davical-project/davical-go:latest
dsn="postgres://postgres:easycalendar-test-db@$db:5432/davical?sslmode=disable"
url=http://127.0.0.1:18142
scheduling=${ENABLE_SCHEDULING:-false}
[[ "$scheduling" == true || "$scheduling" == false ]]

run_admin() {
  podman run --rm --name "$admin" --network "$network" -e TZ=Europe/Prague \
    --entrypoint /davical-admin "$image" -dsn "$dsn" "$@"
}

wait_for() {
  for ((attempt=0; attempt<60; attempt++)); do
    if "$@" >/dev/null 2>&1; then return; fi
    sleep 1
  done
  printf 'Timed out waiting for %s\n' "$1" >&2
  return 1
}

start() {
  if ! podman network exists "$network"; then podman network create "$network" >/dev/null; fi
  if ! podman volume exists "$volume"; then podman volume create "$volume" >/dev/null; fi
  if podman container exists "$db"; then
    podman start "$db" >/dev/null
  else
    podman run -d --name "$db" --network "$network" -v "$volume:/var/lib/postgresql/data" \
      -e POSTGRES_PASSWORD=easycalendar-test-db -e POSTGRES_DB=davical "$postgres" >/dev/null
  fi
  wait_for podman exec "$db" pg_isready -h 127.0.0.1 -U postgres -d davical
  if [[ "$(podman exec "$db" psql -U postgres -d davical -Atc "SELECT to_regclass('public.caldav_data')")" == "" ]]; then
    run_admin db init
  fi
  if [[ "$(podman exec "$db" psql -U postgres -d davical -Atc "SELECT 1 FROM usr WHERE username='easycalendar'")" == "" ]]; then
    run_admin user create easycalendar -password easycalendar-local -home-calendar=false -email attendee@example.invalid
  else
    run_admin user modify easycalendar -email attendee@example.invalid >/dev/null
  fi
  for name in personal work; do
    if [[ "$(podman exec "$db" psql -U postgres -d davical -Atc "SELECT 1 FROM collection WHERE dav_name='/easycalendar/$name/'")" == "" ]]; then
      run_admin collection create easycalendar "$name" -displayname "${name^}"
    fi
  done
  if [[ "$scheduling" == true ]] &&
     [[ "$(podman exec "$db" psql -U postgres -d davical -Atc "SELECT 1 FROM usr WHERE username='easycalendar-organizer'")" == "" ]]; then
    run_admin user create easycalendar-organizer -password easycalendar-organizer-local -email organizer@example.invalid
  fi
  if podman container exists "$dav" &&
     [[ "$(podman inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$dav" | rg '^ENABLE_SCHEDULING=')" != "ENABLE_SCHEDULING=$scheduling" ]]; then
    podman stop -t 5 "$dav" >/dev/null
    podman rm "$dav" >/dev/null
  fi
  if podman container exists "$dav"; then
    podman start "$dav" >/dev/null
  else
    podman run -d --name "$dav" --network "$network" -p 127.0.0.1:18142:8080 \
      -e "DATABASE=$dsn" -e TZ=Europe/Prague -e "ENABLE_SCHEDULING=$scheduling" \
      -e "BASE_URL=$url" "$image" >/dev/null
  fi
  wait_for curl --noproxy '*' -fsS -u easycalendar:easycalendar-local -X PROPFIND -H 'Depth: 0' "$url/easycalendar/"
  if [[ "$scheduling" == true ]]; then
    wait_for curl --noproxy '*' -fsS -u easycalendar-organizer:easycalendar-organizer-local \
      -X PROPFIND -H 'Depth: 0' "$url/easycalendar-organizer/"
    run_admin grant add -collection /easycalendar-organizer/.in/ easycalendar schedule-deliver-reply >/dev/null
  fi
  printf '%s\n' "$url"
}

start_proxy() {
  local config
  config="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/Caddyfile"
  if podman container exists "$proxy"; then
    podman start "$proxy" >/dev/null
  else
    podman run --rm -d --name "$proxy" --network "$network" \
      -p 127.0.0.1:18143:8080 -v "$config:/etc/caddy/Caddyfile:ro" \
      docker.io/library/caddy:2 >/dev/null
  fi
  wait_for curl --noproxy '*' -fsS -u easycalendar:easycalendar-local -X PROPFIND \
    -H 'Depth: 0' "$proxy_url/easycalendar/"
  printf '%s\n' "$proxy_url"
}

stop() {
  for container in "$proxy" "$dav" "$db"; do
    if podman container exists "$container"; then podman stop -t 5 "$container" >/dev/null; fi
  done
}

reset() {
  stop
  for container in "$dav" "$db" "$admin"; do
    if podman container exists "$container"; then podman rm "$container" >/dev/null; fi
  done
  if podman volume exists "$volume"; then podman volume rm "$volume" >/dev/null; fi
  if podman network exists "$network"; then podman network rm "$network" >/dev/null; fi
  start
}

case "${1:-}" in
  start) start ;;
  proxy) start_proxy ;;
  stop) stop ;;
  reset) reset ;;
  *) printf 'Usage: %s {start|proxy|stop|reset}\n' "$0" >&2; exit 2 ;;
esac
