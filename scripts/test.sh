#!/bin/bash
# Builds once, then runs the test classes at the same time.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
if ! swift build --build-tests >"$out/build" 2>&1; then grep -E "error" "$out/build" | sort -u | head -40; exit 1; fi
grep "warning:" "$out/build" | sort -u | head -20 || true
# Runs the relay on this Mac for the tests that go through it.
if [ -x relay/node_modules/.bin/wrangler ]; then
  (cd relay && WRANGLER_SEND_METRICS=false exec node_modules/.bin/wrangler dev --port 8799 --ip 127.0.0.1 </dev/null >"$out/relay" 2>&1) & relay=$!
  trap 'kill $relay 2>/dev/null || true' EXIT
  for _ in $(seq 60); do curl -s -o /dev/null http://127.0.0.1:8799/ && break; sleep 0.5; done
  export COLDOPEN_RELAY=ws://127.0.0.1:8799
else echo "note  relay not installed (npm install in relay/), so its test is skipped"; fi
pids=(); names=()
bin=$(swift build --show-bin-path)
for file in $(grep -rlE "final class [A-Za-z]+Tests" Tests); do
 bundle=$(basename "$(dirname "$file")")
 for class in $(grep -hoE "final class [A-Za-z]+Tests" "$file" | awk '{print $3}'); do
  # Not "swift test", which holds a lock that makes the classes queue up.
  xcrun xctest -XCTest "$bundle.$class" "$bin/$bundle.xctest" >"$out/$class" 2>&1 &
  pids+=($!); names+=("$class")
 done
done
status=0
for i in "${!pids[@]}"; do
  wait "${pids[$i]}" && code=0 || code=$?
  ran=$(grep -cE "^Test Case.* passed" "$out/${names[$i]}" || true)
  if [ $code -eq 0 ] && [ "$ran" -gt 0 ]; then echo "ok    ${names[$i]} ($ran tests)"
  else status=1; echo "FAIL  ${names[$i]}"; grep -E "error|Fatal" "$out/${names[$i]}" | cut -c1-400 | head -15; fi
done
rm -rf "$out"
exit $status
