#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
repeats="${1:-3}"
corpus="${DICTATE_BENCH_CORPUS:-$PWD/bench/corpus}"
model="${DICTATE_BENCH_MODEL:-v2}"
if [ -z "${DICTATE_BENCH_CORPUS:-}" ] && ! ls bench/corpus/*.wav >/dev/null 2>&1; then
    scripts/make_corpus.sh
fi
mkdir -p bench/results
stamp=$(date +%Y%m%d-%H%M%S)
out="$PWD/bench/results/$stamp.jsonl"
log="$PWD/bench/results/$stamp.log"
flags=(-c release -Xswiftc -enable-testing --scratch-path .build/bench)

echo "Building (log: $log)"
swift build --build-tests "${flags[@]}" >"$log" 2>&1 || { tail -20 "$log"; exit 1; }
for i in $(seq 1 "$repeats"); do
    echo "Run $i/$repeats: $(ls "$corpus"/*.wav | wc -l | tr -d ' ') clips from $corpus, model $model"
    DICTATE_BENCH=1 DICTATE_BENCH_RUN="$i" DICTATE_BENCH_OUT="$out" DICTATE_BENCH_CORPUS="$corpus" DICTATE_BENCH_MODEL="$model" \
        swift test "${flags[@]}" --skip-build --filter replayCorpus >>"$log" 2>&1 || { tail -20 "$log"; exit 1; }
done

python3 - "$out" <<'PY'
import json, statistics, sys
from collections import defaultdict

rows = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
runs = [r for r in rows if r.get("summary")]
clips = [r for r in rows if not r.get("summary")]
print(f"\n{len(runs)} runs -> {sys.argv[1]}\n")
print(f"{'metric':22} {'median':>9} {'min':>9} {'max':>9}")
for key in ["clips_run", "clips_errored", "corpus_wer", "first_commit_p50_ms", "first_commit_p90_ms",
            "final_latency_p50_ms", "final_latency_p90_ms", "preview_rewrites", "clips_committed_live",
            "prefix_violations", "committed_false_terminators", "final_false_terminators",
            "final_punct_fixes", "weirdness_score", "stalls", "committed_rewrites", "preview_failures"]:
    values = [r[key] for r in runs if r.get(key) is not None]
    if not values:
        print(f"{key:22} {'n/a':>9}")
        continue
    f = "{:9.4f}" if key == "corpus_wer" else "{:9.0f}"
    print(f"{key:22} " + " ".join(f.format(v) for v in (statistics.median(values), min(values), max(values))))

def median(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else float("nan")

groups = defaultdict(list)
for c in clips:
    groups[c["id"].split("-")[0]].append(c)
print(f"\nPer category, pooled over runs:\n{'category':10} {'clips':>5} {'WER':>7} {'commit p50':>10} {'final p50':>9} {'final max':>9} {'rewrites/run':>12} {'errors':>6}")
for name, cs in sorted(groups.items()):
    wer = sum(c["final_word_errors"] for c in cs) / max(1, sum(c["ref_words"] for c in cs))
    finals = [c["final_latency_ms"] for c in cs if c["final_latency_ms"] is not None]
    print(f"{name:10} {len(cs) // len(runs):5} {wer:7.3f} {median(c['first_commit_ms'] for c in cs):10.0f} "
          f"{median(finals):9.0f} {max(finals, default=float('nan')):9.0f} "
          f"{sum(c['preview_rewrites'] for c in cs) / len(runs):12.1f} {sum(c['error'] is not None for c in cs):6}")
PY
