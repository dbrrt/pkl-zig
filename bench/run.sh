#!/bin/sh
# Time the Pkl bindings of several languages. Prints binding,workload,milliseconds.
#
#   bench/run.sh            every language
#   bench/run.sh zig go     only these
#
# Builds run first and together. Measurements run one at a time.
set -eu
cd "$(dirname "$0")/.."
langs=${*:-zig go rs swift js py}
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT

build() {
  case $1 in
    zig) zig build ;;
    go) (cd bench/go && go build -o bench .) ;;
    rs) cargo build --quiet --release --locked --manifest-path bench/rs/Cargo.toml ;;
    swift) swift build --quiet -c release --package-path bench/swift ;;
    js) npm ci --silent --ignore-scripts --prefix bench/js ;;
    py)
      [ -x bench/py/.venv/bin/python ] || python3 -m venv bench/py/.venv
      if command -v uv >/dev/null; then
        uv pip install --quiet --python bench/py/.venv/bin/python -r bench/py/requirements.txt
      else
        bench/py/.venv/bin/pip install --quiet -r bench/py/requirements.txt
      fi ;;
    *) echo "unknown language: $1" >&2; return 1 ;;
  esac
}

run() {
  case $1 in
    zig) zig build bench 2>&1 ;;
    go) bench/go/bench ;;
    rs) bench/rs/target/release/bench ;;
    swift) bench/swift/.build/release/Bench ;;
    js) node bench/js/run.mjs ;;
    py) bench/py/.venv/bin/python bench/py/run.py ;;
  esac
}

for lang in $langs; do
  (build "$lang" >"$logs/$lang" 2>&1 || touch "$logs/$lang.failed") &
done
wait

echo "binding,workload,ms"
for lang in $langs; do
  if [ -e "$logs/$lang.failed" ]; then
    echo "skipped $lang: the build failed" >&2
    tail -n 5 "$logs/$lang" >&2
    continue
  fi
  run "$lang" || echo "failed: $lang" >&2
done
