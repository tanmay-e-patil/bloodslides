#!/bin/sh
set -eu

BLOOD="${BLOOD:-$HOME/.blood/bin/blood}"

if [ -z "${BLOOD_WASM_LD:-}" ]; then
    if command -v wasm-ld >/dev/null 2>&1; then
        BLOOD_WASM_LD="$(command -v wasm-ld)"
    elif [ -x "/opt/homebrew/Cellar/emscripten/6.0.13/libexec/llvm/bin/wasm-ld" ]; then
        BLOOD_WASM_LD="/opt/homebrew/Cellar/emscripten/6.0.13/libexec/llvm/bin/wasm-ld"
    else
        FOUND_LD="$(find /opt/homebrew /usr/local -name wasm-ld 2>/dev/null | head -n 1 || true)"
        if [ -n "$FOUND_LD" ]; then
            BLOOD_WASM_LD="$FOUND_LD"
        fi
    fi
fi

export BLOOD_WASM_LD
"$BLOOD" build bloodslides.web_demo \
    --target wasm32-unknown-unknown \
    --emit cdylib \
    --release \
    -o docs/bloodslides_engine.wasm

echo "Built docs/bloodslides_engine.wasm"
