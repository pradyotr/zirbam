# Zirbam

An iPhone app that answers questions **only from the sources you give it** — books, papers, articles — and quotes the exact passages with page references.

- Your library stays on your phone. Only the passages relevant to a question are sent to the LLM you choose.
- Bring your own API key for Claude or OpenAI.
- Session-only sources: use a PDF for one chat without adding it to your library.

Status: early development (step 0: project skeleton).

## Build

There is no local Xcode build. GitHub Actions builds an unsigned `Zirbam.ipa` (`.github/workflows/build.yml`), which is installed with AltStore.

Core logic tests (Linux/Docker):

```
docker run --rm -v "$PWD/Packages/ZirbamCore:/pkg" -w /pkg swift:5.10 swift test --scratch-path /tmp/build
```
