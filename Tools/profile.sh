#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
make .build/profile
mkdir -p .build/profiles/cpu
run() {
    local name=$1
    shift
    env "$@" .build/profile paddle dense > ".build/profiles/cpu/$name.log" 2>&1
}
run old DET_LIMIT=1280 REC_LIMIT=2048
run wide REC_LIMIT=2048
run tall DET_LIMIT=1280
run cpu
run trace OCR_TRACE=1
run grouped DET_LIMIT=1280 REC_LIMIT=2048 OCR_GROUP=1
