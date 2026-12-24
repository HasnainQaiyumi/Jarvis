# Alden

A private, voice-first assistant for one iPhone: listens for its owner's voice, remembers notes word for word, does exact money sums and works offline. An original character with original voices.

- `Core/`: the logic, tested on Linux with `swift test --package-path Core`
- `App/`: the iPhone app. `App/fetch-models.sh` downloads the speech models; XcodeGen makes the project from `App/project.yml`
- `docs/PLAN.md`: the plan and its limits

Licensed under GPL-3.0 (see `LICENSE`), because it includes eSpeak NG through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 1.13.8. Voices are blended from [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) (Apache 2.0); the voice check uses a [WeSpeaker](https://github.com/wenet-e2e/wespeaker) model, with its marks tuned on real people from Google's [Speech Commands](https://arxiv.org/abs/1804.03209) recordings (CC BY 4.0, not included).
