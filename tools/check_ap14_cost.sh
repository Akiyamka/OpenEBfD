#!/usr/bin/env bash
set -euo pipefail

for ap14_tool in mktemp git sha256sum cut timeout podman cmp grep cat python3; do
  if ! command -v "$ap14_tool" >/dev/null 2>&1; then
    echo "AP14 cost: required host tool missing: $ap14_tool" >&2
    exit 127
  fi
done
if [[ ! -x ./tools/godot-container ]]; then
  echo 'AP14 cost: required tool missing: ./tools/godot-container' >&2
  exit 127
fi

ap14_tmp="$(mktemp -d /tmp/ap14-cost.XXXXXX)"
trap 'rm -rf "$ap14_tmp"' EXIT
git show HEAD:scripts/units/unit_combat.gd > "$ap14_tmp/unit_combat.gd"
git show HEAD:scripts/combat/combat_turret.gd > "$ap14_tmp/combat_turret.gd"
test "$(sha256sum "$ap14_tmp/unit_combat.gd" | cut -d' ' -f1)" \
  = "$(git show HEAD:scripts/units/unit_combat.gd | sha256sum | cut -d' ' -f1)"
test "$(sha256sum "$ap14_tmp/combat_turret.gd" | cut -d' ' -f1)" \
  = "$(git show HEAD:scripts/combat/combat_turret.gd | sha256sum | cut -d' ' -f1)"
ap14_image="$(./tools/godot-container image)"

ap14_run() {
  local ap14_label="$1" ap14_mode="$2"
  git status --porcelain=v1 --untracked-files=all > "$ap14_tmp/$ap14_label.$ap14_mode.before"
  timeout --foreground 900 podman run --rm --userns=keep-id --security-opt label=disable \
    --volume "$PWD:/workspace:ro" \
    --volume "$ap14_tmp/unit_combat.gd:/ap14_head/unit_combat.gd:ro" \
    --volume "$ap14_tmp/combat_turret.gd:/ap14_head/combat_turret.gd:ro" \
    --env AP14_LABEL="$ap14_label" --env AP14_MODE="$ap14_mode" \
    --workdir /workspace "$ap14_image" godot --headless --path /workspace \
    --script res://tests/perf/kobra_pitch_range_cost_run.gd \
    > "$ap14_tmp/$ap14_label.$ap14_mode.log" 2>&1
  git status --porcelain=v1 --untracked-files=all > "$ap14_tmp/$ap14_label.$ap14_mode.after"
  cmp "$ap14_tmp/$ap14_label.$ap14_mode.before" "$ap14_tmp/$ap14_label.$ap14_mode.after"
  if grep -Eq 'SCRIPT ERROR|Parse Error|ERROR:|FAIL:' "$ap14_tmp/$ap14_label.$ap14_mode.log"; then
    cat "$ap14_tmp/$ap14_label.$ap14_mode.log" >&2
    return 1
  fi
  grep -E "^$ap14_label " "$ap14_tmp/$ap14_label.$ap14_mode.log"
}

for ap14_label in ${AP14_SETS:-warm sustained1 sustained2}; do
  for ap14_mode in ${AP14_MODES:-classification single k20 mix100}; do
    ap14_run "$ap14_label" "$ap14_mode"
  done
done

if [[ -n "${AP14_SETS:-}${AP14_MODES:-}" ]]; then
  exit 0
fi

python3 - "$ap14_tmp" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
failed = False
for label in ('sustained1', 'sustained2'):
    classification = (root / f'{label}.classification.log').read_text()
    match = re.search(r'within\+5us: (\d)/7', classification)
    if match is None or int(match.group(1)) < 5:
        print(f'{label}: classification ceiling failed or result missing', file=sys.stderr)
        failed = True
    for mode in ('single', 'k20', 'mix100'):
        lines = (root / f'{label}.{mode}.log').read_text().splitlines()
        votes = [line for line in lines if line.startswith(f'{label} ') and '<=' in line]
        if not votes:
            print(f'{label} {mode}: no cost votes', file=sys.stderr)
            failed = True
        for line in votes:
            match = re.search(r'<=([0-9]+): (\d)/7$', line)
            if match is None or int(match.group(2)) < 5:
                print(f'{label} {mode}: ceiling failed: {line}', file=sys.stderr)
                failed = True
if failed:
    raise SystemExit('AP14 cost: a ceiling or control failed; report measurements to the human')
print('AP14 cost: sustained votes within stated ceilings')
PY
