#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
make .build/profile
mkdir -p .build/profiles
run() {
    local name=$1
    shift
    env "$@" .build/profile paddle dense > ".build/profiles/$name.log" 2>&1
}
for mode in cpu both; do
    run old-$mode DET_LIMIT=1280 REC_LIMIT=2048 OCR_COREML=$mode
    run wide-$mode REC_LIMIT=2048 OCR_COREML=$mode
    run tall-$mode DET_LIMIT=1280 OCR_COREML=$mode
done
run cpu-only OCR_COREML=both OCR_UNITS=CPUOnly
for mode in cpu both det rec; do
    run "$mode" OCR_COREML=$mode
done
run plan OCR_PLAN=1 OCR_COREML=both OCR_TRACE=1
run trace OCR_TRACE=1
run grouped DET_LIMIT=1280 REC_LIMIT=2048 OCR_COREML=both OCR_GROUP=1
run fixed OCR_COREML=both OCR_FIXED_DENSE=1
run fixed-plan OCR_COREML=both OCR_FIXED_DENSE=1 OCR_PLAN=1
OCR_PLAN=1 .build/profile coreml dense > .build/profiles/canvas-plan.log 2>&1
.build/profile coreml dense > .build/profiles/canvas.log 2>&1
