#!/bin/bash
set -euo pipefail
runner=$(cd "$(dirname "$0")" && pwd)/run_simulator_tests.sh
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
mkdir -p "$testdir/bin" "$testdir/container/tmp"
export FIXTURE_CONTAINER="$testdir/container"
cat > "$testdir/bin/xcrun" <<'MOCK'
#!/bin/bash
case "$2" in
  get_app_container) echo "$FIXTURE_CONTAINER" ;;
  terminate) exit 0 ;;
  io)
    if [ "$FIXTURE_CASE" = smoke-blank ] || { [ "$FIXTURE_CASE" = smoke-retry ] && [ ! -e "$FIXTURE_CONTAINER/retried" ]; }; then
      printf 'blank' > "$5"
      if [ "$FIXTURE_CASE" = smoke-retry ]; then touch "$FIXTURE_CONTAINER/retried"; fi
    else
      printf 'PNG' > "$5"
    fi ;;
  launch)
    mode=autotest
    if [ "$6" = -autoSmoke ]; then mode=smoke; fi
    directory="$FIXTURE_CONTAINER/tmp/$mode"
    case "$FIXTURE_CASE" in
      partial) printf 'PASS first\n' > "$directory/result.txt"; exit 0 ;;
      timeout) exec /bin/sleep 60 ;;
      smoke-pass|smoke-blank|smoke-retry)
        for name in 00-login 01-history 02-detail 02a-origin 02b-taste 02c-ingredients 03-ocr 04-record 05-map-world 05a-map-pan 06-map-china 07-place 07a-map-detail 08a-syncing 08b-stopped 08-settings 08c-unchanged 09-seasonal 10-seasonal-starts 11-fruit-detail; do
          : > "$directory/now-$name"
        done
        for ((i=0; i<1000; i++)); do
          test -f "$directory/ack-11-fruit-detail" && break
          /bin/sleep 0.01
        done ;;
    esac
    printf 'RESULT: ALL PASS\n' > "$directory/result.txt"
    printf PASS > "$directory/done.txt"
    if [ "$FIXTURE_CASE" = crash ]; then exit 7; fi
    if [ "$FIXTURE_CASE" = fail ]; then printf FAIL > "$directory/done.txt"; fi
    ;;
esac
MOCK
cat > "$testdir/bin/swiftc" <<'MOCK'
#!/bin/bash
printf '#!/bin/bash\ngrep -q PNG "$1"\n' > "$3"
chmod +x "$3"
MOCK
cat > "$testdir/bin/sleep" <<'MOCK'
#!/bin/bash
/bin/sleep 0.01
MOCK
chmod +x "$testdir/bin/"*
export PATH="$testdir/bin:$PATH"
cd "$testdir"
for scenario in pass partial crash fail timeout smoke-missing smoke-pass smoke-blank smoke-retry; do
  export FIXTURE_CASE=$scenario
  mode=autotest
  case "$scenario" in smoke-*) mode=smoke ;; esac
  result=0
  bash "$runner" fixture "$mode" > "$scenario.log" 2>&1 || result=$?
  case "$scenario" in
    pass|smoke-pass|smoke-retry) test "$result" -eq 0 || { cat "$scenario.log"; exit 1; } ;;
    *) test "$result" -ne 0 || { echo "Incorrectly accepted $scenario"; exit 1; } ;;
  esac
  if [ "$scenario" = smoke-retry ]; then grep -q 'Invalid screenshot' "$scenario.log"; fi
  echo "PASS gate $scenario"
done
