#!/bin/zsh
# - try.sh <repo> <name>: mac-queue built in /tmp/<name>/ — its socket, its defaults, its process name its own, its icon hidden

set -e
repo=${1:A} name=$2 dir=/tmp/$2
[[ -n $name && $name != mac-queue ]] || { echo "try.sh <repo> <name>, not mac-queue" >&2; exit 1 }
mkdir $dir
cp -R $repo/{Package.swift,Sources,Tests} $dir
main=$dir/Sources/mac-queue/main.swift
sed -i '' \
  -e "s|^let socketPath = .*|let socketPath = \"$dir/sock\"|" \
  -e "s|suiteName: \"com.marklidenberg.mac-queue\"|suiteName: \"$name-suite\"|" \
  -e "s|^        super.init()\$|&; item.isVisible = false|" $main

# - Each edit landed: else it takes the live socket

for edit in "$dir/sock" "$name-suite" "item.isVisible = false"; do
  grep -qF -- $edit $main || { echo "try.sh: main.swift changed, no place for: $edit" >&2; exit 1 }
done

swift build -c release --package-path $dir >&2
cp $dir/.build/release/mac-queue $dir/$name
echo $dir/$name
