#!/usr/bin/env bash
# Installs Choreo Agent Manager 1.0.0 on a local k3d cluster `amp-local`, in the same Docker as the POC (the POC's
# containers reach its gateway through the Docker host). Idempotent: an existing cluster is started, not reinstalled.
#
#   ./agent-manager/install.sh        # 15-20 minutes the first time
#
# The installer runs in Agent Manager's own quick-start container (its tested toolchain: bash 5, k3d, kubectl,
# helm), so the host needs only Docker. Then ./agent-manager/setup.sh registers the Card Offer Agent.
set -euo pipefail

AMP_VERSION="${AMP_VERSION:-1.0.0}"
IMAGE="ghcr.io/wso2/amp-quick-start:v${AMP_VERSION}"
CONSOLE="${AMP_CONSOLE:-http://console.amp.localhost:8080}"
API="${AMP_API:-http://api.amp.localhost:8080/api/v1}"
STATE="$(cd "$(dirname "$0")" && pwd)/state"
# k3d writes host.k3d.internal (the Docker host: the cluster's image registry, the POC's ports) into the node's
# /etc/hosts only when it starts the cluster itself; a plain `docker start` loses it, and image pulls then fail.
host_entry() {
  local gw; gw=$(docker network inspect k3d-amp-local -f '{{(index .IPAM.Config 0).Gateway}}')
  docker exec k3d-amp-local-server-0 sh -c "grep -q ' host.k3d.internal\$' /etc/hosts || echo '$gw host.k3d.internal' >> /etc/hosts"
}
save_ip() { mkdir -p "$STATE"; docker inspect -f '{{(index .NetworkSettings.Networks "k3d-amp-local").IPAddress}}' k3d-amp-local-server-0 > "$STATE/node-ip"; }

log() { printf '\033[0;34m[agent-manager]\033[0m %s\n' "$*"; }
die() { printf '\033[0;31m[agent-manager] %s\033[0m\n' "$*" >&2; exit 1; }
command -v docker >/dev/null || die "Docker is required"

ready() { local s; s=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$API/health" || true); [[ $s != 000 && $s != 5* ]]; }   # 401 without a token is up
wait_ready() {
  for _ in $(seq 1 120); do ready && return 0; sleep 5; done
  die "Agent Manager did not become ready at $API (docker exec k3d-amp-local-server-0 kubectl get pods -A)"
}

if docker inspect k3d-amp-local-server-0 >/dev/null 2>&1; then
  if ! ready; then
    log "Starting the existing Agent Manager cluster"
    # k3s keeps the node IP it was installed with and exits if the container comes back on another one, which
    # happens when the load balancer starts first and takes it (e.g. after a Docker VM restart). Pin it back.
    NET=k3d-amp-local; SRV=k3d-amp-local-server-0; LB=k3d-amp-local-serverlb
    want=$(cat "$STATE/node-ip" 2>/dev/null || true)
    have=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" "$SRV" 2>/dev/null || true)
    if [[ -n $want && $have != "$want" ]]; then
      log "Moving the cluster node back to $want"
      docker stop "$LB" "$SRV" >/dev/null
      docker network disconnect "$NET" "$SRV"; docker network disconnect "$NET" "$LB"
      docker network connect --ip "$want" "$NET" "$SRV"; docker network connect "$NET" "$LB"
    fi
    docker start "$SRV" >/dev/null; sleep 5; docker start "$LB" >/dev/null
    wait_ready
  fi
  save_ip; host_entry
  log "Agent Manager is up: $CONSOLE (admin / admin)"
  exit 0
fi

log "Installing Agent Manager ${AMP_VERSION} with ${IMAGE} (15-20 minutes)"
# The image's entrypoint grants its user the docker socket's group, then opens an interactive shell; its last
# line is swapped for one that runs the installer. `su -c` does not read the image's profile, which is what puts
# /usr/local/bin (k3d, kubectl, helm) on PATH. K3D_FIX_DNS=0: k3d's DNS fix points the node at the Docker host
# gateway, which resolves nothing on Colima.
docker run --rm --name amp-quick-start \
  -v /var/run/docker.sock:/var/run/docker.sock \
  --network=host \
  --entrypoint /bin/bash \
  "$IMAGE" \
  -c 'sed -i "s|^exec su - wso2-amp\$|exec su - wso2-amp -c \"PATH=/usr/local/bin:\\\$PATH K3D_FIX_DNS=0 ./install.sh\"|" /entrypoint.sh && exec /entrypoint.sh'

wait_ready
save_ip; host_entry
log "Agent Manager is installed: $CONSOLE (admin / admin)"
