# Dictate replay benchmark: baseline

Every accuracy or latency change gets judged against these numbers. Rerun with one command:

```
scripts/bench.sh            # 3 runs; renders bench/corpus/ first if it is missing
```

| | |
| --- | --- |
| Date | 2026-12-17 |
| Machine | Apple M3, 8 cores, macOS 26.4.1. Load average about 3 from other desktop apps during the runs |
| Commit | `0ff211d`, plus the uncommitted harness files. `Sources/` unchanged |
| Model | Parakeet TDT 0.6B v2 CoreML (`~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v2-coreml`) |
| Results | `bench/results/20261217-162918.jsonl` (gitignored, local only) |

## Summary, median of 3 runs (min-max)

| Metric | Median | Spread |
| --- | --- | --- |
| clips run / errored | 30 / 0 | 30-30 / 0-0 |
| corpus WER | 2.81% | 2.64-2.81% |
| first_commit p50 | 1012 ms | 1011-1012 |
| first_commit p90 | 1219 ms | 1196-1229 |
| final_latency p50 | 62 ms | 59-70 |
| final_latency p90 | 92 ms | 85-94 |
| preview_rewrites (total) | 13 | 13-14 |
| clips with a live commit | 30 | 30-30 |
| committed text not a prefix of final | 0 | 0-0 |

A change has to move a number by more than its spread before it counts as a difference.

## Per category, pooled over the 3 runs

| Category | Clips | WER | first_commit p50 | final p50 | final max | rewrites/run |
| --- | --- | --- | --- | --- | --- | --- |
| clean | 6 | 1.5% | 842 ms | 52 ms | 82 ms | 0.7 |
| fast (240-280 wpm) | 4 | 0.0% | 750 ms | 74 ms | 88 ms | 0.3 |
| jargon | 5 | 7.5% | 1038 ms | 62 ms | 92 ms | 5.3 |
| long (> 15 s) | 4 | 3.3% | 918 ms | 81 ms | 104 ms | 1.0 |
| num | 5 | 3.3% | 1015 ms | 63 ms | 79 ms | 5.7 |
| pause | 6 | 0.0% | 1014 ms | 66 ms | 102 ms | 0.3 |

- Every long-category error is in long-01, in all 3 runs. The final text repeats "navigation menu and the color of the main buttons" at the 15 s chunk boundary. `ParakeetEngine.mergeOverlappingWords` requires an exact word overlap, and chunk 1 ends on a cut-off "button", so it appends the whole overlap again.
- Jargon errors: "Kubernetes" becomes "Cuba Needs", "PostgreSQL" becomes "PostgareSQL", "useEffect" becomes "use effect".
- Number errors: "March 3rd" becomes "March 3", and "December" is dropped from "December 12th".
- Fast synthetic speech stays clean. Sent straight to the engine at 340, 400, and 460 wpm, the 4 fast texts had errors in only 1 of 12 tries (fast-03 at 460 wpm). Measuring the cost of speaking fast needs real `user-*` recordings.

## Degraded corpus check

Pink noise mixed in at about 6 dB SNR, one run:

```
for w in bench/corpus/*.wav; do id=$(basename "$w" .wav)
  sox -n -r 16000 -c 1 -b 16 /tmp/noise.wav synth "$(soxi -D "$w")" pinknoise vol 0.4
  sox -m -v 0.8 "$w" -v 0.8 /tmp/noise.wav "$NOISY/$id.wav"; cp "bench/corpus/$id.txt" "$NOISY/"
done
DICTATE_BENCH_CORPUS="$NOISY" scripts/bench.sh 1
```

| Metric | Clean median | Noisy |
| --- | --- | --- |
| corpus WER | 2.81% | 5.45% |
| jargon WER | 7.5% | 28.4% |
| first_commit p90 | 1219 ms | 1573 ms |
| preview_rewrites | 13 | 31 |

## What the harness does

`Tests/DictateTests/ReplayBenchmark.swift` (`replayCorpus`, skipped unless `DICTATE_BENCH=1`) drives a real `DictationSession` with the real `ParakeetEngine`. `ReplayAudio` feeds each clip at wall-clock pace, in 20 ms taps, through the app's own `SpeechMeter` and `SampleBuffer`. Speech gating and silence trimming therefore match `AudioRecorder`. Each session is stopped with `finish()` as soon as the last sample has played, which includes the clip's 800 ms of trailing silence.

The session runs with the app's defaults: word-by-word commits, the Balanced mic gate, live preview on, no auto-stop, voice corrections on, and spoken formatting off. The build is release (`-c release -Xswiftc -enable-testing`) in `.build/bench`.

Per-clip fields in the JSONL:

- `first_commit_ms`: time from clip start to the first non-empty committed text, minus the 500 ms lead-in. When nothing commits live, it is the time the final text arrives (`committed_live` is then false).
- `final_latency_ms`: time from the end of clip playback until `finish()` returns the final text.
- `preview_rewrites`: count of preview updates that changed or removed a word already shown, compared after normalization.
- `committed_is_prefix_of_final`: whether the last committed text is a raw string prefix of the final text.
- `final_word_errors`: word-level Levenshtein distance after lowercasing, deleting punctuation, and splitting on whitespace. A clip that errored scores all of its reference words as errors.

## Corpus

`bench/corpus.tsv` has 30 rows over 4 voices (Samantha, Daniel, Karen, Moira). `scripts/make_corpus.sh` renders them with `say` and sox into `bench/corpus/`. Any other `.wav`/`.txt` pair in that folder also gets replayed, for example `user-*.wav` recordings of your own. They must be 16 kHz mono (`sox in.wav -r 16000 -c 1 -b 16 user-x.wav`). The id prefix before the first `-` names the category.

## History

| Date | Commit | Model | Corpus WER, median (min-max) | first_commit p50 | final p50 | rewrites | Notes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 2026-12-17 | `0ff211d` | v2 | 2.81% (2.64-2.81) | 1012 ms | 62 ms | 13 | Baseline above |
| 2026-12-17 | `1a11af7` | v2 | 1.49% (1.32-1.65) | 1012 ms | 82 ms | 13 | Chunk-seam merge fix. long WER 3.3% to 0%. Load average about 20 throughout, so latency is inflated. Clips under 15 s don't reach the merge, so their small WER shifts are live-commit timing noise |
