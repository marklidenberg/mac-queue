#!/bin/zsh
# - install-idle.sh <repo> [<seconds>]: install.sh, its `swift` one that builds, then waits till the queue is idle

set -e
export REAL_SWIFT=$(whence -p swift) IDLE_TIMEOUT=${2:-600}
bin=$(mktemp -d)
trap "rm -rf $bin" EXIT
cat > $bin/swift <<'SWIFT'
#!/bin/zsh
$REAL_SWIFT "$@" || exit
for ((i = 0; i < IDLE_TIMEOUT; i++)); do
  mac-queue status | grep -qv 'held by —  waiting —$' || exit 0
  sleep 1
done
echo "install-idle.sh: still busy after $IDLE_TIMEOUT s, nothing installed" >&2
exit 1
SWIFT
chmod +x $bin/swift
PATH=$bin:$PATH $1/install.sh
