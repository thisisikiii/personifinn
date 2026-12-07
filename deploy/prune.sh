#!/bin/sh
# Remove old images of this app from every Swarm node, so no node fills its disk.
# Usage: sh deploy/prune.sh <image name> [<image name> ...]   e.g. sh deploy/prune.sh personifinn-app
# Runs on a Swarm manager (the self-hosted GitHub runner). Keeps, on every node, the image each Swarm service
# runs now and the one in its previous spec (the target of `docker service rollback`). Creation dates are not
# used: builds can give several tags the same date, so "newest first" is not reliable.
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <image name>..."; exit 2; }
REPOS=""
for n in "$@"; do REPOS="$REPOS localhost:5000/$n"; done

# Current and previous image of every service, digest removed (repo:tag@sha256:... -> repo:tag).
KEEP_REFS=$(for s in $(docker service ls -q); do
  docker service inspect "$s" --format \
    '{{.Spec.TaskTemplate.ContainerSpec.Image}} {{with .PreviousSpec}}{{.TaskTemplate.ContainerSpec.Image}}{{end}}'
done | tr ' ' '\n' | sed 's/@.*//' | grep . | sort -u | tr '\n' ' ')
echo "keep everywhere: $KEEP_REFS"

# Script that runs on each node. An image a container (running or stopped) still uses is kept as well.
NODE_SCRIPT='
set -u
node=$(docker info -f {{.Name}})
for repo in $REPOS; do
  # By image ID: on nodes that pulled by digest (Swarm does), the containerd image store cannot find
  # repo:tag. sort -u: it can also list one image twice.
  docker image ls "$repo" --format "{{.ID}} {{.Tag}}" | sort -u | while read -r id tag; do
    ref="$repo:$tag"
    case " $KEEP_REFS " in *" $ref "*) echo "$node keep $ref (service current or rollback)"; continue ;; esac
    if [ -n "$(docker ps -aq --filter ancestor="$id")" ]; then echo "$node keep $ref (a container uses it)"; continue; fi
    docker image rm "$id" >/dev/null 2>&1 && echo "$node removed $ref" || echo "$node skip $ref (could not remove)"
  done
done
docker image prune -f >/dev/null
echo "$node docker disk $(df -h / | awk "NR==2{print \$5}") used"
'

# One run per ready node (node_run in fleet-lib.sh). The node's Docker socket is mounted so the task can
# manage that node's images. In the task container, / sits on the node's Docker data disk.
. "$(dirname "$0")/fleet-lib.sh"
BASE="prune-$(date +%s)"
for id in $(docker node ls --format '{{.ID}} {{.Status}} {{.Availability}}' | awk '$2=="Ready" && $3=="Active"{print $1}'); do
  node_run "$BASE-$id" "node.id==$id" \
    --mount type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock \
    --env "REPOS=$REPOS" --env "KEEP_REFS=$KEEP_REFS" \
    docker:29-cli sh -c "$NODE_SCRIPT" || echo "node $id: prune did not finish"
done

# Build cache on this node (the builder) grows with every build. Keep 3 GB so the next build stays fast.
docker builder prune -f --keep-storage 3gb >/dev/null
echo "builder $(hostname): docker disk $(df -h "$(docker info -f '{{.DockerRootDir}}')" | awk 'NR==2{print $5}') used"
