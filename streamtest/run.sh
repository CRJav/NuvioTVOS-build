#!/bin/bash
# run.sh KIND : plain | scribble | zombie | sim. Round 4. Each "one" below is a process of its own; a crash ends only that one.
# Today's order of calls ("app") is the control beside every candidate, on the same port kind. Controls run first and the
# candidates last, so that the newest crash reports, which the job prints in full, are the candidates' if they have any.
# Exit code: 0 only when nothing crashed. The controls are expected to crash, so 1 is the expected exit code.
cd "$(dirname "$0")"; K=$1; W=${RUNNER_TEMP:-/tmp}; B=$W/streamtest; touch "$W/tests-started"; : > "$W/pids.txt"; P=(); T=20
if [ "$K" = sim ]; then
  L=$(xcrun simctl list devices available -j | ruby -rjson -e 'JSON.parse(STDIN.read)["devices"].each { |r, l| puts "#{l[0]["udid"]} #{r}" if r.include?("tvOS") && l[0] }' | tail -1)
  D=${L%% *}; echo "STREAM simulator $L"; xcrun simctl boot "$D"; xcrun simctl bootstatus "$D" | tail -1
  xcrun -sdk appletvsimulator swiftc -O -g -target arm64-apple-tvos18.0-simulator -o "$B" streamtest.swift || exit 3
  P=(xcrun simctl spawn "$D")
else
  swiftc -O -g -o "$B" streamtest.swift || exit 3
fi
[ "$K" = scribble ] && export MallocScribble=1 MallocPreScribble=1
[ "$K" = zombie ] && { export NSZombieEnabled=YES; T=12; }
long(){ if [ "$K" = zombie ]; then echo 12; else echo "$1"; fi; }   # zombies keep every object, so no long runs there
bad=0; control=0; cheap=0; candidate=0

one(){ # PORT CLOSE HOW WORKERS [PAUSE_MS] [SECONDS]
  local c=0 o="$W/one.txt" w="w$4 p${5:-0}" n
  "${P[@]}" "$B" "$1" "$2" "$3" "${6:-$T}" "$4" "${5:-0}" > "$o" 2>&1 || c=$?
  echo "$(sed -n 's/^STREAM pid //p' "$o" | head -1) $w $1 $2 $3" >> "$W/pids.txt"
  if [ $c = 0 ] && grep -q 'NO CRASH' "$o"; then
    echo "$K $w $(grep 'NO CRASH' "$o")"; grep 'came twice' "$o" | head -2; return 0
  fi
  n=$(awk '/^T /{c[$2]++; n++} END{printf "%d while a read or write was outstanding (r=%d w=%d), %d in all (i=%d d=%d f=%d e=%d)", c["r"]+c["w"], c["r"], c["w"], n, c["i"], c["d"], c["f"], c["e"]}' "$o")
  echo "$K $w STREAM $1 $2 $3: CRASH exit $c after closes: $n"
  grep -Ev '^T |^STREAM pid' "$o" | tail -5 | cut -c1-400
  bad=1
  case "$3" in
    app) control=$((control+1));;
    wait|nw) candidate=$((candidate+1)); echo "$K CANDIDATE CRASHED: $3 on $1 $2 $w";;
    *) cheap=$((cheap+1));;
  esac
  return 1; }

# The conditions round 3 left open: a silent server (a read waits, no byte arrives), and every second connection refused.
# 1. Today's order, the control, one and four connections at a time.
one quiet mid app 1; one quiet mid app 1; one quiet mid app 1 100; one quiet mid app 4; one mix mid app 1; one mix mid app 4
# 2. NWConnection on the same ports.
one quiet mid nw 1 100; one quiet mid nw 1 0 "$(long 40)"; one quiet mid nw 4 0 "$(long 60)"; one quiet mid nw 8 0 "$(long 40)"
one mix mid nw 1; one mix mid nw 4 0 "$(long 60)"
# 3. Closing only when nothing is outstanding, here forced after 0.25 s because the server is silent: one connection at
#    a time, without and with a pause between two connections.
one quiet mid wait 1 0 "$(long 60)"; one quiet mid wait 1 100 "$(long 60)"

# One line per crash report of this run: which process, the kind of fault, and the first frames of the thread that
# crashed. An address that is the time of day as a floating point number is said so.
sleep 25
W="$W" ruby -rjson -e 'lab = {}; File.readlines(ENV["W"] + "/pids.txt").each { |l| a = l.strip.split(" ", 2); lab[a[0]] = a[1] }
  since = File.mtime(ENV["W"] + "/tests-started")
  Dir[File.expand_path("~/Library/Logs/DiagnosticReports/*.ips")].select { |f| File.mtime(f) > since && File.basename(f).start_with?("streamtest") }.sort_by { |f| File.mtime(f) }.each { |f|
    r = JSON.parse(File.read(f).split("\n", 2)[1]); im = r["usedImages"] || []; e = r["exception"] || {}
    t = (r["threads"] || []).find { |x| x["triggered"] } || {}
    fr = (t["frames"] || []).first(5).map { |x| "#{(im[x["imageIndex"]] || {})["name"]} #{x["symbol"]}" }.join(" < ")
    v = (e["rawCodes"] || [])[1].to_i; v -= 2**64 if v >= 2**63; d = [v].pack("q").unpack("D")[0]
    tm = (d > 1.0e9 && d < 3.0e9) ? " ADDRESS-IS-CLOCK-TIME #{Time.at(d).utc.strftime("%H:%M:%S.%L")}" : ""
    puts "REPORT #{lab[r["pid"].to_s] || r["pid"]}: #{e["type"]} #{e["signal"]}#{tm} queue=#{t["queue"]} | #{fr}"[0, 700] }' || true
echo "$K finished, crash seen: $bad (today's order: $control runs crashed; serial or keep: $cheap; candidates wait or nw: $candidate)"
exit $bad
