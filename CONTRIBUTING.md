# Contributing

The tree is mid-rewrite; `PROTOCOL.md` and `DESIGN-FLOW.md` are the contract, not the old README.

## Before you open a PR

```
make checks          # swift build + all four check suites
make app             # tsc + vite build
make rust            # cargo check
```

`make checks` is the safety net. If you change the wire protocol, change it in all three mirrors — `Sources/SpeakEasyProtocol`, the Rust transport, `app/src/bridge.ts` — and update `PROTOCOL.md` in the same commit. The `protocol` suite exists to fail when the Swift side drifts, so a red check there means the mirrors disagree, not that the check is wrong.

## Two rules that look like style and aren't

- **No XCTest, no swift-testing.** Command Line Tools only on the target machine; those modules don't exist. Add cases to the harness under `Sources/SpeakEasyChecks` instead.
- **One renderer.** The canvas shows images the helper produced. Never re-implement markdown rendering in TypeScript — that's the drift the rewrite exists to remove.

Don't commit `app/src-tauri/target/`, `app/dist/`, `.build/`, or the copied helper in `app/src-tauri/resources/`; they're all ignored.
