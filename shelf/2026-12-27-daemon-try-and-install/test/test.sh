#!/bin/zsh
# - Run from test/: a trial daemon alone, a HOME and a launchctl of its own — the live ones untouched

name=mq-booster-test dir=/tmp/mq-booster-test repo=${PWD:A}/../../../../mac-queue
fail() { echo "FAIL: $1" >&2; exit 1 }
clean() { kill $(jobs -p) 2>/dev/null; pkill -f "^$dir/$name"; sleep 0.5; rm -rf $dir; defaults delete $name; defaults delete $name-suite } 2>/dev/null
clean
trap clean EXIT
live=$(defaults read mac-queue 2>&1)
start() { $dir/$name daemon & daemon=$!; for i in {1..50}; do $dir/$name status >/dev/null 2>&1 && return; sleep 0.1; done; fail "the trial daemon not up" }

# - Tried: apart from the live one

../try.sh $repo $name >/dev/null || fail "try.sh"
start
[[ -S $dir/sock ]] || fail "no socket of its own"
sleep 1
defaults read $name | grep -q 'VisibleCC Item-0" = 0' || fail "the pitfall gone: a hidden icon no longer kept by process name"
[[ $(defaults read mac-queue 2>&1) == $live ]] || fail "the live defaults touched"

# - The pitfall: a restart

$dir/$name a --who holder -- sleep 60 2>/dev/null & holder=$!
sleep 1
$dir/$name a --who waiter -- true 2>/dev/null & waiter=$!
sleep 1
$dir/$name status | grep -q '^a .*held by holder  waiting waiter$' || fail "not held and waited for"
kill $daemon; wait $waiter; code=$?
[[ $code == 2 ]] || fail "the pitfall gone: the waiter exits $code"
start
kill -0 $holder || fail "the holder gone"
$dir/$name status | grep -q holder && fail "the pitfall gone: the holder remembered"
kill $holder

# - Installed: busy — nothing touched; idle — in

export HOME=$dir/home
mkdir -p $dir/bin $HOME/Library/LaunchAgents
print -r -- "#!/bin/sh
exec $dir/$name \"\$@\"" > $dir/bin/mac-queue
print -r -- "#!/bin/sh
echo \"\$1\" >> $dir/launchctl.log" > $dir/bin/launchctl
chmod +x $dir/bin/*
PATH=$dir/bin:$PATH
cp $repo/install.sh $dir
$dir/$name a --who holder -- sleep 60 2>/dev/null & holder=$!
sleep 1
../install-idle.sh $dir 3 >/dev/null 2>&1 && fail "installed while busy"
[[ ! -e $HOME/.local/bin/mac-queue && ! -e $dir/launchctl.log ]] || fail "touched while busy"
kill $holder
../install-idle.sh $dir 10 >/dev/null 2>&1 || fail "not installed while idle"
[[ -x $HOME/.local/bin/mac-queue && $(<$dir/launchctl.log) == $'bootout\nbootstrap' ]] || fail "not installed"
echo ok
