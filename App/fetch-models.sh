#!/bin/bash
# Builds App/Models: the Kokoro voice model with this app's own three voices, English
# pronunciation data, and the speaker check. Downloads are pinned by checksum.
set -euo pipefail
cd "$(dirname "$0")"
base=https://github.com/k2-fsa/sherpa-onnx/releases/download
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/voice.tar.bz2" "$base/tts-models/kokoro-multi-lang-v1_0.tar.bz2"
# The whole archive is checked before it's opened, which covers the pronunciation files too.
echo "60703707bc05ccd48d60e1eb723f38b07d6e474795a0b6a588d7220400e0f7a4  $work/voice.tar.bz2" | shasum -a 256 -c
tar xjf "$work/voice.tar.bz2" -C "$work"; rm "$work/voice.tar.bz2"
curl -fsSL --retry 3 -o "$work/speaker.onnx" "$base/speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx"
k="$work/kokoro-multi-lang-v1_0"
shasum -a 256 -c <<SUMS
b40f62b166ac8164b0627ef48a0b358eda0985e272fb03ef5252e7206305da11  $k/model.onnx
1c5a5b983d3d50d8586d437a51f3faa2da7919ce76a013c081e65671a3447c29  $k/voices.bin
6ebb6bb288f20f3ae8d004d3c2ca27697da27c037d75e81a60e2a6a663f95425  $k/tokens.txt
ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b  $work/speaker.onnx
SUMS
rm -rf Models; mkdir -p Models/espeak-ng-data/lang/gmw
mv "$k/model.onnx" Models/voice.onnx; mv "$work/speaker.onnx" "$k/tokens.txt" Models/
# The first three of the model's 54 voices are replaced with ours (522,240 bytes each).
{ cat Voices/alden_warm.bin Voices/alden_velvet.bin Voices/alden_crisp.bin; tail -c +1566721 "$k/voices.bin"; } > Models/voices.bin
cp "$k"/espeak-ng-data/{phontab,phonindex,phondata,intonations,en_dict} Models/espeak-ng-data/
cp "$k"/espeak-ng-data/lang/gmw/en* Models/espeak-ng-data/lang/gmw/
du -sh Models
