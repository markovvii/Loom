set -eu -o pipefail
mkdir -p "$RUNNER_TEMP/chartlogs"
log="$RUNNER_TEMP/chartlogs/$1.txt"
if ! bash ../checks/compile.sh "$1" > "$log" 2>&1; then
  grep -aiE '(^error|error:|failed to|\.swift:[0-9]+:[0-9]+: error|Exception|Traceback|not found|missing|undefined (symbol|reference))' "$log" |cut -c1-245 |head -24 || true
  tail -29 "$log" |cut -c1-245
  exit 1
fi
tail -7 "$log" |cut -c1-240
