#!/bin/bash
# Run the actual Swift adapters without launching FluidVoice or capturing audio.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir="$(mktemp -d "${TMPDIR:-/tmp}/gigaam-smoke.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
src=Sources/Fluid/Services/Meeting
say -v Milena -o "$dir/sample.aiff" 'Доброе утро. Сегодня мы обсуждаем поставки товаров на склад в Москве. Заказ номер сорок два.'
ffmpeg -loglevel error -i "$dir/sample.aiff" -ac 1 -ar 16000 -f f32le "$dir/sample.raw"
say -v Milena -o "$dir/remote.aiff" 'Добрый день. Я сегодня встречаюсь с клиентом и расскажу ему о наших планах.'
ffmpeg -loglevel error -i "$dir/remote.aiff" -ac 1 -ar 16000 -f f32le "$dir/remote.raw"
# Extract actual protocol contracts without linking FluidAudio or the UI.
{
    echo 'import AVFoundation'
    sed -n '/^nonisolated protocol MeetingLiveRecognizer:/,/^}/p' "$src/LiveTranscription/MeetingLiveTrackEngine.swift"
    sed -n '/^nonisolated protocol MeetingParakeetASRSession:/,/^}/p' "$src/Backend/MeetingParakeetNemotronRuntime.swift"
    sed -n '/^nonisolated struct ASRWordTiming {/,/^}/p' "$src/../TranscriptionProvider.swift"
    sed -n '/^nonisolated enum ModelPreparationPhase:/,/^}/p; /^nonisolated struct ModelPreparationProgress:/,/^}/p; /^protocol TranscriptionProvider {/,$p' "$src/../TranscriptionProvider.swift"
    echo 'struct ASRTranscriptionResult { let text: String }'
} > "$dir/Contracts.swift"
swiftc -parse-as-library -enable-upcoming-feature MemberImportVisibility -default-isolation MainActor "$dir/Contracts.swift" "$src/GigaAMWorker.swift" \
    "$src/GigaAMMeetingASR.swift" "$src/../GigaAMProvider.swift" tools/gigaam/Smoke.swift -o "$dir/test"
cp "${1:-tools/gigaam/worker.py}" "$dir/gigaam_worker.py"
"$dir/test" "$dir/sample.raw" "${1:-tools/gigaam/worker.py}" "$dir/remote.raw"
