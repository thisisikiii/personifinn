#!/bin/sh
# Remove old images of this app from every Swarm node, so no node fills its disk.
# Usage: sh deploy/prune.sh <image name> [<image name> ...]   e.g. sh deploy/prune.sh personifinn-app
# Runs on a Swarm manager (the self-hosted GitHub runner). KEEP (default 1) = how many unused tags to keep
# per node for a fast rollback, on top of the image the running containers use, which is never removed.
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <image name>..."; exit 2; }
KEEP=${KEEP:-1}
REPOS=""
for n in "$@"; do REPOS="$REPOS localhost:5000/$n"; done

# Script that runs on each node. A running container's image cannot be removed; neither can one a stopped
# container still points at (docker image rm without -f refuses), so those stay too.
NODE_SCRIPT='
set -u
for repo in $REPOS; do
  unused=0
  # docker image ls lists newest first.
  docker image ls "$repo" --format "{{.ID}} {{.Tag}}" | while read -r id tag; do
    if [ -n "$(docker ps -q --filter ancestor="$id")" ]; then echo "$(hostname) keep $repo:$tag (running)"; continue; fi
    unused=$((unused + 1))
    if [ "$unused" -le "$KEEP" ]; then echo "$(hostname) keep $repo:$tag (rollback)"; continue; fi
    docker image rm "$repo:$tag" >/dev/null 2>&1 && echo "$(hostname) removed $repo:$tag" || echo "$(hostname) skip $repo:$tag (in use)"
  done
done
docker image prune -f >/dev/null
echo "$(hostname) disk / $(df -h / | awk "NR==2{print \$5}") used"
'

NAME="prune-$(echo "$1" | tr -c 'a-z0-9\n' '-')-$(date +%s)"
# global-job = one task on every active node, then done. The node's Docker socket is mounted so the task
# can list and remove that node's images.
docker service create --detach=false --quiet --name "$NAME" --mode global-job \
  --restart-condition none \
  --mount type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock \
  --env "REPOS=$REPOS" --env "KEEP=$KEEP" \
  docker:29-cli sh -c "$NODE_SCRIPT" >/dev/null || true
docker service logs --raw "$NAME" 2>/dev/null | sort
docker service rm "$NAME" >/dev/null

# Build cache on this node (the builder) grows with every build. Keep 3 GB so the next build stays fast.
docker builder prune -f --keep-storage 3gb >/dev/null
echo "builder $(hostname): disk / $(df -h / | awk 'NR==2{print $5}') used"
