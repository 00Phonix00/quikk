#!/usr/bin/env bash
# Runs commands side by side, each a line of its own. What a failed one said last is shown on the
# page of the run, where nobody has to sign in to read it.
# Usage: run.sh <<< "command
# another command"
logs=$(mktemp -d)
n=0
while IFS= read -r line; do
  [ -z "${line// }" ] && continue
  n=$((n + 1))
  echo "$line" > "$logs/$n.command"
  ( bash -c "$line" > "$logs/$n.log" 2>&1 < /dev/null; echo $? > "$logs/$n.code" ) &
done
wait
bad=0
for i in $(seq "$n"); do
  echo "::group::$(cat "$logs/$i.command")"; cat "$logs/$i.log"; echo "::endgroup::"
  [ "$(cat "$logs/$i.code")" = 0 ] && continue
  bad=1
  text=$(tail -c 3500 "$logs/$i.log" | sed 's/%/%25/g' | tr -d '\r' | awk '{ printf "%s%%0A", $0 }')
  echo "::error title=$(cat "$logs/$i.command" | tr -d ',:' | cut -c1-80)::$text"
done
exit $bad
