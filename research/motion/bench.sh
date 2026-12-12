#!/bin/bash
# A temporary copy keeps instrumentation and fixture execution out of every app build.
set -euo pipefail
cd "$(dirname "$0")/../.."
work="$(mktemp -d /tmp/chatrun-metrics.XXXXXXXX)"
echo "Results in $work"
cp -R macos/ChatRun/{Package.swift,Sources,Tests} "$work/"
main="$work/Sources/ChatRun/main.swift"
sed -i '' -e 's/NSPasteboard.general/probeBoard/g' \
    -e 's/status: statusSurface)/status: statusSurface, defaults: probeDefaults)/' \
    -e '/^    func applicationDidFinishLaunching.*{/a\
        startProbe()\
    }\
    private func unusedLaunch() {
' "$main"
# A sleeping/locked display can leave every test window occluded. This switch
# exercises layer submission with an ordered-in window in that case only.
if [[ ${FORCE_VISIBLE:-0} == 1 ]]; then
    sed -i '' 's/ \&\& workspace?.occlusionState.contains(.visible) == true//' "$main"
fi
cat research/motion/Benchmark.swift >> "$main"
export MOTION_DIR="$work"
export SERVER_PID="$(pgrep -x WindowServer | head -1 || true)"
for kind in base motion; do
    if [[ $kind == base ]]; then
        swift build --package-path "$work" -c release -Xswiftc -DBASELINE_WORKSPACE
        modes=(base)
    else
        swift build --package-path "$work" -c release
        modes=(off sweep aurora)
    fi
    binary="$(swift build --package-path "$work" -c release --show-bin-path)/ChatRun"
    stat -f '%z bytes' "$binary"
    for mode in "${modes[@]}"; do
        for i in $(seq 1 "${REPEATS:-3}"); do
            "$binary" "$mode" "$i" | tee "$work/$mode-$i.log"
        done
    done
done
