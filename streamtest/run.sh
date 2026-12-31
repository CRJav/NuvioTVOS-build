#!/bin/bash
# run.sh KIND : plain | scribble | zombie | sim. Each combination is a process of its own; a crash ends only that one.
cd "$(dirname "$0")"; K=$1; B=$RUNNER_TEMP/streamtest; touch "$RUNNER_TEMP/tests-started"; P=(); T=25
if [ "$K" = sim ]; then
  D=$(xcrun simctl list devices available -j | ruby -rjson -e 'JSON.parse(STDIN.read)["devices"].each { |r, l| puts l[0]["udid"] if r.include?("tvOS") && l[0] }' | tail -1)
  echo "STREAM simulator $D"; xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" | tail -1
  xcrun -sdk appletvsimulator swiftc -O -g -target arm64-apple-tvos18.0-simulator -o "$B" streamtest.swift || exit 3
  P=(xcrun simctl spawn "$D")
else
  swiftc -O -g -o "$B" streamtest.swift || exit 3
fi
[ "$K" = scribble ] && export MallocScribble=1 MallocPreScribble=1
[ "$K" = zombie ] && { export NSZombieEnabled=YES; T=15; }
one(){ # PORT CLOSE HOW WORKERS
  local c=0; "${P[@]}" "$B" "$1" "$2" "$3" "$T" "$4" > "$RUNNER_TEMP/one.txt" 2>&1 || c=$?
  if [ $c = 0 ] && grep -q 'NO CRASH' "$RUNNER_TEMP/one.txt"; then grep 'NO CRASH' "$RUNNER_TEMP/one.txt" | sed "s/^/$K w$4 /"; return 0; fi
  echo "$K w$4 STREAM $1 $2 $3: CRASH exit $c, $(grep -c ' at ' "$RUNNER_TEMP/one.txt") thousand connections before"
  grep -v ' at ' "$RUNNER_TEMP/one.txt" | tail -5 | cut -c1-500; return 1; }
bad=0
for w in 1 4; do
  for m in "closed none" "closed self" "closed timed" "open self" "open timed"; do one $m app $w || bad=1; done
done
if [ $bad = 1 ]; then
  for h in gated nohalf late shared; do for m in self timed; do for w in 1 4; do one closed $m $h $w || true; done; done; done
fi
echo "$K finished, crash seen: $bad"; exit $bad
