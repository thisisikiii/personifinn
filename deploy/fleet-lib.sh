# Shared steps for deploy scripts that run on the fleet Swarm manager (self-hosted GitHub runner).
# Source it: . deploy/fleet-lib.sh

# preflight <image name> <file>...: fail early, before anything changes in prod.
preflight() {
  img=$1; shift
  [ "$(docker info -f '{{.Swarm.ControlAvailable}}')" = true ] || { echo "::error::not a Swarm manager"; return 1; }
  curl -fsS --max-time 5 http://localhost:5000/v2/ >/dev/null || { echo "::error::registry localhost:5000 not reachable"; return 1; }
  docker network inspect fc-net >/dev/null || { echo "::error::network fc-net missing"; return 1; }
  for f in "$@"; do [ -r "$f" ] || { echo "::error::missing $f on $(hostname)"; return 1; }; done
  root=$(docker info -f '{{.DockerRootDir}}')
  free_gb=$(df -P -BG "$root" | awk 'NR==2{print int($4)}')
  echo "preflight ok: $(hostname), $root has ${free_gb} GB free"
  if [ "$free_gb" -lt 6 ]; then
    echo "low disk: pruning before the build"
    KEEP=1 sh deploy/prune.sh "$img"
    free_gb=$(df -P -BG "$root" | awk 'NR==2{print int($4)}')
    [ "$free_gb" -ge 3 ] || { echo "::error::only ${free_gb} GB free on $root after prune"; return 1; }
  fi
}

# healthy <url>: ask the service from inside the cluster network, up to about 2.5 minutes.
healthy() {
  for i in $(seq 1 30); do
    if docker run --rm --network fc-net curlimages/curl:8.11.1 -fsS --max-time 5 -o /dev/null "$1"; then
      echo "healthy: $1"; return 0
    fi
    sleep 5
  done
  echo "::error::not healthy: $1"; return 1
}

# rollback <service>...: put each service back on its previous spec (image) and wait.
rollback() {
  for s in "$@"; do
    echo "rolling back $s"
    docker service rollback --detach=false --quiet "$s" || true
    docker service ps --no-trunc "$s" | head -5
  done
}

# node_run <name> <constraint> <docker service create args...>: run a one-off container on one node through
# Swarm and print its output. Uses a one-replica service that never restarts: Swarm jobs (replicated-job,
# global-job) re-run many times on this cluster. Fails if the task did not complete within about 3 minutes.
node_run() {
  _n=$1; _c=$2; shift 2
  docker service create --detach --quiet --name "$_n" --replicas 1 --restart-condition none \
    --constraint "$_c" "$@" >/dev/null
  _s=""
  for _ in $(seq 1 90); do
    _s=$(docker service ps "$_n" --format '{{.CurrentState}}' | head -1)
    case "$_s" in Complete*|Failed*|Rejected*|Shutdown*) break ;; esac
    sleep 2
  done
  docker service logs --raw "$_n" 2>/dev/null
  docker service rm "$_n" >/dev/null 2>&1 || true
  case "$_s" in Complete*) return 0 ;; *) echo "$_n: $_s"; return 1 ;; esac
}
