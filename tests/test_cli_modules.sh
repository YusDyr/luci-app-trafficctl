#!/bin/bash
# The CLI loads only the modules a command names in NEEDS. A missing entry is
# an error only when that command runs, so the table is compared with the code.

# shellcheck source=tests/lib/ucode.sh
. "$(dirname "$0")/lib/ucode.sh"
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/lib/assert.sh"

OUT=$(python3 - "$UC_REPO/trafficctl/files/usr/sbin/trafficctl" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
s = re.sub(r'(?m)^\s*//.*$', '', s)
table = s[s.index('const NEEDS = {'):s.index('};', s.index('const NEEDS = {'))]
needs = {a or b: set(re.findall(r"'([a-z]+)'", l))
         for a, b, l in re.findall(r"(?:'([\w-]+)'|(\w+)): \[([^\]]*)\]", table)}
body = s[s.index('const commands = {'):s.index('\n};', s.index('const commands = {'))]
parts = re.split(r"(?m)^\t(?:'([\w-]+)'|(\w+)): ", body)[1:]
cmds = {}
for i in range(0, len(parts), 3):
    cmds[parts[i] or parts[i + 1]] = set(re.findall(
        r'(?<![\w.])(net|ctl|limit|shape|report|notify|cut|portfw|group|router|history)\.', parts[i + 2]))
for c in sorted(set(cmds) | set(needs)):
    if c not in needs or c not in cmds or needs[c] != cmds[c]:
        print(c, 'uses', sorted(cmds.get(c, [])), 'loads', sorted(needs.get(c, [])))
print(len(cmds) > 20)
PY
)
assert_eq "every command loads the modules it uses, and no other" "True" "$OUT"
assert_eq "no command: the usage" 2 "$(tctl > /dev/null 2>&1; echo $?)"
assert_eq "unknown command: the usage" 2 "$(tctl nope > /dev/null 2>&1; echo $?)"

# shellcheck disable=SC2154
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
