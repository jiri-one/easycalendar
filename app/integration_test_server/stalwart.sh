#!/usr/bin/env bash
set -Eeuo pipefail

name=easycalendar-stalwart
sink=$name-smtp
sink_ip=10.89.246.3
image=docker.io/stalwartlabs/stalwart:v1
admin=admin:easycalendar-test-admin
attendee=attendee@example.test
attendee_password=easycalendar-local
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
state=$(cd "$here/.." && pwd)/build/stalwart-test
log=$state/stalwart.log
url=http://127.0.0.1:18146

wait_for() {
  for ((attempt=0; attempt<300; attempt++)); do
    if "$@" >/dev/null 2>&1; then return; fi
    sleep 0.2
  done
  printf 'Timed out waiting for %s\n' "$1" >&2
  tail -n 20 "$log" >&2 || true
  return 1
}

run() {
  log=$state/$1.log
  podman run -d --name "$name" --hostname mail.example.test --network "$name" \
    -v "$name:/var/lib/stalwart" -v "$state/config.json:/etc/stalwart/config.json:ro" \
    --image-volume=ignore --log-driver=k8s-file --log-opt="path=$log" \
    "${@:2}" "$image" >/dev/null
  wait_for podman exec "$name" curl -fsS -m 5 -o /dev/null http://127.0.0.1:8080/healthz/live
}

admin_jmap() {
  local response
  response=$(podman exec -i "$name" curl -fsS -u "$admin" -H 'Content-Type: application/json' \
    --data-binary @- http://127.0.0.1:8080/jmap/)
  if grep -qE '"not(Created|Updated|Destroyed)"|\["error",' <<<"$response"; then
    printf 'Stalwart setup failed: %s\n' "$response" >&2
    return 1
  fi
  printf '%s\n' "$response"
}

dav() {
  curl --noproxy '*' -fsS -o /dev/null -u "$attendee:$attendee_password" "$@"
}

configure() {
  local webui
  webui=$(admin_jmap <<<'{"using":["urn:ietf:params:jmap:core","urn:stalwart:jmap"],"methodCalls":[["x:Application/query",{},"0"]]}' |
    sed -n 's/.*"ids":\["\([^"]*\)".*/\1/p')
  # The iMIP sender submits internally with local_port == 0.
  # Recovery mode ignores Disabled unless ASN changes first.
  admin_jmap >/dev/null <<EOF
{"using":["urn:ietf:params:jmap:core","urn:stalwart:jmap"],"methodCalls":[
["x:NetworkListener/set",{"create":{"http":{"name":"http","bind":{"[::]:8080":true},"protocol":"http","useTls":false,"implicitTls":false}}},"listener"],
["x:Domain/set",{"create":{"domain":{"name":"example.test","certificateManagement":{"@type":"Manual"},"dkimManagement":{"@type":"Manual"},"dnsManagement":{"@type":"Manual"}}}},"domain"],
["x:SystemSettings/set",{"update":{"singleton":{"defaultHostname":"mail.example.test","defaultDomainId":"#domain"}}},"system"],
["x:Account/set",{"create":{
"attendee":{"@type":"User","name":"${attendee%@*}","domainId":"#domain","credentials":{"0":{"@type":"Password","secret":"$attendee_password"}}}}},"accounts"],
["x:MtaStageRcpt/set",{"update":{"singleton":{"allowRelaying":{"else":"local_port == 0 && sender == '$attendee' && rcpt == 'organizer@external.example.test'"}}}},"relaying"],
["x:MtaRoute/set",{"create":{"sink":{"@type":"Relay","name":"capture","host":"$sink_ip","port":2525}}},"sink"],
["x:MtaOutboundStrategy/set",{"update":{"singleton":{"route":{"match":{},"else":"'capture'"}}}},"route"],
["x:SpamSettings/set",{"update":{"singleton":{"enable":false,"spamFilterRulesUrl":null}}},"spam"],
["x:Asn/set",{"update":{"singleton":{"@type":"Dns","zoneIpV4":"invalid","zoneIpV6":"invalid","separator":"|","indexAsn":0}}},"asn-dns"],
["x:Asn/set",{"update":{"singleton":{"@type":"Disabled"}}},"asn"],
["x:Application/set",{"update":{"$webui":{"enable":false}}},"webui"],
["x:Http/set",{"update":{"singleton":{"rateLimitAuthenticated":null,"rateLimitAnonymous":null}}},"http"],
["x:Tracer/set",{"create":{"stdout":{"@type":"Stdout","enable":true,"level":"info","ansi":false,"buffered":false,"lossy":false,"multiline":false,"events":{},"eventsPolicy":"exclude"}}},"tracer"]
]}
EOF
}

start() {
  if podman container exists "$name" || podman container exists "$sink" ||
     podman network exists "$name" || podman volume exists "$name"; then
    printf '%s already exists. Stop the test server before starting again.\n' "$name" >&2
    return 1
  fi
  trap 'trap - ERR; stop' ERR
  mkdir -p "$state"
  printf '%s\n' '{"@type":"RocksDb","path":"/var/lib/stalwart/"}' >"$state/config.json"
  chmod 644 "$state/config.json"
  podman network create --internal --disable-dns --subnet 10.89.246.0/24 "$name" >/dev/null
  podman volume create "$name" >/dev/null
  # Python 3.12 removed smtpd.
  podman run -d --name "$sink" --network "$name" --ip "$sink_ip" \
    -v "$here/stalwart_sink.py:/sink.py:ro" -v "$state:/capture" \
    docker.io/library/python:3.11-slim python -u /sink.py >/dev/null
  wait_for podman exec "$sink" python -c 'import socket; socket.create_connection(("127.0.0.1", 2525), 1).close()'
  run recovery -e STALWART_RECOVERY_MODE=1 -e "STALWART_RECOVERY_ADMIN=$admin"
  configure
  podman rm -f -t 10 "$name" >/dev/null
  run stalwart -p 127.0.0.1:18146:8080
  local home="$url/dav/cal/${attendee/@/%40}/"
  wait_for dav -X PROPFIND -H 'Depth: 1' "$home"
  dav -X MKCALENDAR \
    -H 'Content-Type: application/xml' --data '<C:mkcalendar xmlns:C="urn:ietf:params:xml:ns:caldav" xmlns:D="DAV:"><D:set><D:prop><D:displayname>Work</D:displayname></D:prop></D:set></C:mkcalendar>' \
    "${home}work/"
  dav -X PROPPATCH \
    -H 'Content-Type: application/xml' --data '<D:propertyupdate xmlns:D="DAV:"><D:set><D:prop><D:displayname>Personal</D:displayname></D:prop></D:set></D:propertyupdate>' \
    "${home}default/"
  trap - ERR
  printf '%s\n' "$url"
}

stop() {
  for container in "$name" "$sink"; do
    if podman container exists "$container"; then podman rm -f -t 10 "$container" >/dev/null; fi
  done
  if podman volume exists "$name"; then podman volume rm "$name" >/dev/null; fi
  if podman network exists "$name"; then podman network rm "$name" >/dev/null; fi
  rm -rf -- "$state"
}

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  *) printf 'Usage: %s {start|stop}\n' "$0" >&2; exit 2 ;;
esac
