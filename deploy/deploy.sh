#!/bin/sh
# Build, push and deploy Personifinn to the fleet Swarm. Called by the pipeline's deploy job on the
# self-hosted runner on the manager rizqime. Rolls back on a failed health check.
set -eu
cd "$(dirname "$0")/.."
. deploy/fleet-lib.sh

TAG=$(git rev-parse --short=12 HEAD)
PF_IMAGE=localhost:5000/personifinn-app:$TAG
export PF_IMAGE

preflight personifinn-app
docker build --pull -t "$PF_IMAGE" .
docker push "$PF_IMAGE"
docker stack deploy --detach=false -c deploy/stack.yml personifinn
healthy http://personifinn_app:8080/healthz || { rollback personifinn_app; exit 1; }
echo "deployed $PF_IMAGE"
