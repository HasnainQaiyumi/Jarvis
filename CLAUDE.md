# Alden: notes for working on this

- `Core/` is plain Swift, tested on Linux: `swift test --package-path Core`. Put logic here so it can be tested.
- `App/` only compiles on GitHub's Macs (`xcode-27`). Every push that touches code builds the app and runs the simulator tests.
- The simulator and GitHub's Macs have no speech recogniser, no Apple Intelligence and no microphone. Say so rather than claiming those are tested.
- Keep sherpa-onnx at 1.13.8. 2.x silently skips numbers and unknown names.
- iOS bars the graphics chip in the background, so speech models run on the processor.
- Only the question itself may go online. Never memories, names or past talk.
- Nothing the owner says may be logged, only times and scores.
- Alden is an original character. Don't copy a film character's voice, name or look.
