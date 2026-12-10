# Zirbam

A personal iOS app: a "private brain" that answers questions **only from sources the user gives it** (books, papers, articles as PDFs) and quotes the relevant passages word for word with book/page references. First use case: Kashmiri Pandit cultural texts (Nilamata Purana, Rajatarangini, Toshkhani's *Rituals of the Kashmiri Pandits*). Not for the App Store yet.

## Design decisions (settled with the user; don't re-open without asking)

- **Mode A only for now:** everything stays on the phone (PDFs, extracted text, SQLite index). No backend. Only the passages relevant to a question are sent to the LLM the user picks, at question time.
- **LLM is not hardcoded.** Providers: Claude (Anthropic API) and OpenAI, using the user's own API keys. Key entry is made easy: "Get key" opens the provider's key page, "Paste" reads the clipboard, a test call validates it, it's stored in the Keychain. Model lists are fetched from the providers, not hardcoded.
  - "Log in with Claude" is not allowed by Anthropic's terms for third-party apps. "Sign in with ChatGPT" is deferred. iOS apps cannot drive the installed Claude/ChatGPT apps. Don't propose these.
  - Mode B (library as an MCP connector inside the Claude/ChatGPT apps) is a possible later phase; it needs a server.
- **Retrieval, not training.** "Teaching" = indexing. Answers must cite passages; quotes are verified against stored text (Claude: Citations API `cited_text`; OpenAI: app checks each quote as a substring). Unsupported sentences are flagged; "not in your sources" is a valid answer.
- **Library vs. session sources:** library sources are indexed permanently; session-only sources go straight into one chat and are never indexed, deleted when the chat ends.
- No official Anthropic/OpenAI Swift SDK exists: call both over HTTPS with `URLSession`.

## Build plan (steps from the plan agreed on 2026-12-10)

0. Project skeleton + CI + AltStore install ← done
1. Storage and search in ZirbamCore (SQLite FTS5; passages keep book/chapter/page/verse) ← done
2. Importing digital PDFs (PDFKit, cleanup, splitting, indexing, progress)
3. Providers and keys (Claude + OpenAI, streaming, Keychain, key screen)
4. Answer pipeline (query expansion → search → grounded answer → quote verification)
5. Chat screen (library + provider/model picker, citations open the PDF page highlighted)
6. Session-only sources
7. Scanned PDFs (Apple Vision OCR; LLM-vision OCR for Devanagari/Sharada pages)
8. Testing with real books + tuning

## Hard platform constraints

- **No Mac.** Development happens on Windows. iOS code is compiled only on GitHub Actions `macos-latest`. No simulator, no debugger, no previews.
- **Free Apple ID sideloading with AltStore Classic** (AltServer on Windows). Apps expire after 7 days; refresh in AltStore or install over the old app to keep data. 3 apps / 10 App IDs per week. Zirbam uses 1 App ID.
- ZirbamCore tests run locally in Docker (the image lacks SQLite headers, so install them first): `MSYS_NO_PATHCONV=1 docker run --rm -v "E:/personal/Zirbam/Packages/ZirbamCore:/pkg" -w /pkg swift:5.10 bash -c "apt-get update -qq >/dev/null && apt-get install -y -qq libsqlite3-dev >/dev/null 2>&1; swift test --scratch-path /tmp/build"` (Git Bash needs `MSYS_NO_PATHCONV=1`).

## Layout

```
project.yml                  XcodeGen spec (Zirbam.xcodeproj is generated in CI and NOT committed)
scripts/build-ipa.sh         macOS-only: xcodegen → xcodebuild (unsigned) → ad-hoc codesign → build/Zirbam.ipa
scripts/make-icon.py         Generates the placeholder app icon (Pillow)
.github/workflows/build.yml  test-core (ubuntu, swift test) → build-ipa (macos) → artifact "Zirbam-ipa"
Packages/ZirbamCore/         Pure Swift package + XCTest tests
  Storage/                   SQLite wrapper, schema/migrations (PRAGMA user_version), LibraryStore (libraries, sources, passages, FTS5 search), models
  Ingest/PassageSplitter     Page texts → passages (paragraph-based, sentence/danda cuts, never crosses chapters)
App/                         SwiftUI app (iOS-only code: PDFKit, Vision, Keychain, UI)
```

## Search details (don't regress)

- FTS5 tokenizer is `unicode61 remove_diacritics 2 categories 'L* N* Co M*'`. The `M*` keeps Devanagari words whole (without it vowel signs split words into fragments that match unrelated words). Accents fold: "Śivarātri" = "sivaratri".
- Different spellings ("Shivaratri" vs "Sivaratri", "Herath" vs "Hara-ratri") do NOT match each other; the LLM query-expansion step (step 4) supplies the variants as `terms`.
- `FTSQuery.build` keeps only letters/digits/marks from each term and quotes it as a phrase, so terms can't inject FTS syntax. Single words of 4+ characters get a prefix `*`.
- Schema changes: bump `Schema.currentVersion` and add a `vN` step once a build with real user data exists (v1 was edited in place before any release).

## Rules for working in this repo

- **The repo is PUBLIC.** Never commit books, PDFs, scans, OCR output, extracted text from copyrighted books, or API keys. `.gitignore` blocks the common cases; check `git status` before committing anyway. Test fixtures must be public-domain text (e.g. Stein's 1900 Rajatarangini translation) or made-up text.
- **ZirbamCore must stay pure Foundation + SQLite.** SQLite comes from Apple's `SQLite3` module on iOS and from the Linux-only `CSQLite` system-library target (needs `libsqlite3-dev`) on Linux; `Storage/SQLite.swift` picks with `#if canImport(SQLite3)`. No SwiftUI, UIKit, PDFKit, Vision or Security imports. It must build on Linux. Use `NSRegularExpression`, not Swift `Regex` literals. On Linux, `URLSession` lives in `FoundationNetworking` (`#if canImport(FoundationNetworking)`).
- Logic changes in ZirbamCore need tests. iOS code is only checked when CI compiles it: use conservative, well-known APIs.
- **Don't reuse SwiftUI type names** for models (`Text`, `Label`, `Section`, `Document`, `Source` is fine but avoid `Transaction`, `Color`, etc.). This broke Hisaab's first CI build.
- Swift language mode 5 (`SWIFT_VERSION 5.0`, tools 5.9). Deployment target iOS 17.
- Default model for answers: Claude Opus 5.5 (`claude-opus-5-5`); cheap model for query expansion: Claude Haiku 5.5 (`claude-haiku-5-5`). The user can pick any model the provider lists.
- GitHub repos go under the `pradyotr` account. `gh` also has `pradyot-8d` (work); switch with `gh auth switch -u pradyotr` and switch back after.
- Don't commit or push unless the user asks.

## Skills

- `ship-build`: trigger CI, wait, download the `.ipa`, sideload steps, diagnose failures.
- `test-core`: run ZirbamCore tests (Docker locally, or CI).
