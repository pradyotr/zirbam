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
2. Importing digital PDFs (PDFKit, cleanup, splitting, indexing, progress) ← written; core tested, iOS compile pending CI
3. Providers and keys (Claude + OpenAI, streaming, Keychain, key screen) ← written; core tested, iOS compile pending CI
4. Answer pipeline (query expansion → search → grounded answer → quote verification) ← core written and tested; app UI is step 5
5. Chat screen (library + provider/model picker, citations open the PDF page highlighted) ← written; iOS compile pending CI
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
  Ingest/PageCleaner         Raw PDF page text → clean paragraphs (NFC, ligatures, running headers/footers and page numbers removed, hyphenation undone)
  Ingest/ChapterDetector     Labels pages with "Book II" / "Taraṅga III" / "Adhyāya 4" style headings (splits a page at a mid-page heading)
  Ingest/PassageSplitter     Page texts → passages (paragraph-based, sentence/danda cuts, never crosses chapters)
  Ingest/ImportPipeline      clean → chapters → split → store (replaces old passages, marks ready, notes pages without text)
  LLM/                       Provider-neutral types (LLMRequest/LLMEvent/LLMError), HTTPClient protocol + SSEParser,
                             AnthropicProvider (Messages API), OpenAIProvider (Responses API), ModelChoice (default models)
  Answer/                    Prompts (all prompt text), QueryExpander, QuoteVerifier, GroundedAnswer + AnswerAssembler +
                             InlineCitationParser, AnswerEngine (expand → search → select → stream grounded answer)
App/Providers/               KeychainStore, URLSessionHTTPClient, ProviderSettings (connected providers, model lists/choices),
                             SettingsView (Get key → Paste → validated by listing models), ProviderTestView (plain streaming test)
App/RootView.swift           TabView: Ask | Library
App/Ask/                     ConversationModel (turns, runs AnswerEngine, plain-text history of last 3 turns on the same library),
                             AskView (chat + input bar + provider menu), TurnView (highlighted cited claims, tappable [n] markers
                             via zirbam-cite:// links, sources list, status, passages read), CitationSheet (quote, whole passage,
                             PDFKitView opening the cited page with the quote highlighted)
App/Library/                 LibraryService (actor: DB + Application Support/Zirbam/Sources/<uuid>.pdf), LibraryModel (UI state, background imports),
                             PDFTextExtractor (PDFKit), LibraryView, SourceDetailView (extracted passages), SearchTestView (manual keyword search)
App/                         SwiftUI app (iOS-only code: PDFKit, Vision, Keychain, UI)
```

## Search details (don't regress)

- FTS5 tokenizer is `unicode61 remove_diacritics 2 categories 'L* N* Co M*'`. The `M*` keeps Devanagari words whole (without it vowel signs split words into fragments that match unrelated words). Accents fold: "Śivarātri" = "sivaratri".
- Different spellings ("Shivaratri" vs "Sivaratri", "Herath" vs "Hara-ratri") do NOT match each other; the LLM query-expansion step (step 4) supplies the variants as `terms`.
- `FTSQuery.build` keeps only letters/digits/marks from each term and quotes it as a phrase, so terms can't inject FTS syntax. Single words of 4+ characters get a prefix `*`.
- Schema changes: bump `Schema.currentVersion` and add a `vN` step once a build with real user data exists (v1 was edited in place before any release).

## Answer pipeline details

- `AnswerEngine.run` yields `.expanding` → `.searching(terms)` → `.answering(passages)` → `.answer(GroundedAnswer)` (repeatedly while streaming) → `.finished(outcome)`. The app passes a `search` closure that goes through `LibraryService` (the DB actor).
- Expansion uses the helper model and never blocks the answer: on any error except bad key / billing it falls back to the question's keywords (`QueryExpander.keywords`, stopword-filtered). Model terms + keywords are merged, max 20.
- No search hits → `.finished(noPassagesFound: true)` and the answer model is NOT called.
- Budget: ≤16 passages and ≤40k characters, best BM25 first.
- Claude: one plain-text document per passage (`title` "Source, p. N", `context` "Section: …", citations enabled on all), Opus 5.5 at effort `medium`. Cited claims arrive as separate text blocks; `citations_delta.document_index` = index into the hits. On API 2026-10-21, never send a text block WITH `citations` back in a user message (400): history is sent as plain text.
- OpenAI: passages inlined as `[P1] Title (Section)` in `<passages>`; answers cite as `[[P3: "exact words"]]` (`InlineCitationParser`; an unfinished marker at the end of a streaming answer is hidden).
- Every quote (Claude's `cited_text` too) is checked with `QuoteVerifier` (case, spacing, quote/dash styles, NFC ignored; "…" parts must appear in order). UI shows unverified quotes and `AnswerSegment.isUnsupported` (≥80 chars, no citation) differently.

## Chat screen details

- Citation numbers are per cited passage, in order of first citation (`Turn.citationNumbers`). Markers are AttributedString links `zirbam-cite://<passageID>`, handled by an `OpenURLAction` on the answer Text.
- Highlight colours: yellow = cited and verified, orange = only unverified quotes (marker shows "?"), grey text = `isUnsupported`.
- In AttributedString, set SwiftUI attributes with explicit types (`Color.secondary`, `Font.caption`): bare `.secondary`/`.caption` are ambiguous with UIKit's attribute scope.
- PDF highlight: regex of the quote's words joined by `[\s\-\u00AD]+` searched in `PDFPage.string` of the cited pages; tries 14/8/5/3-word prefixes; falls back to just opening the page with a note.
- Conversations are not persisted; "New chat" clears.

## Claude app mode (no API key)

- The user has Claude Pro, which has no API access and may not be used by third-party apps, so answers can go through the Claude app by copy and paste: `ConversationModel.askInChatApp` searches with the question's own keywords (`AnswerEngine.retrieveWithoutModel`, no query expansion), copies `Prompts.chatAppPrompt` (inline-marker rules + numbered passages + question) to the clipboard, the user opens https://claude.ai/new (universal link → Claude app), pastes, sends, copies the reply back, and `PasteButton` → `AnswerEngine.parsePastedAnswer` verifies every `[[P3: "…"]]` quote.
- Used when chosen in the Ask provider menu or when no API key is connected (`usesChatApp`). Stage `.awaitingPaste` shows the three steps; a done chat-app turn can be re-pasted.

## Provider details

- Anthropic: `anthropic-version: 2026-10-21` (no temperature/top_p/top_k: 400s on that version). Opus 5.5 / Sonnet 5.5 / Opus 5 / Fable 5.1–5.2 requests send `fallbacks: "default"` + beta `server-side-fallback-2026-07-01` (a safety decline retries on a fallback model in the same call). `stop_reason: "refusal"` → `StopReason.refusal`; show it, don't treat it as an error.
- OpenAI: Responses API (`/v1/responses`, `store: false`); `reasoning.effort` only for o-series and gpt-5 models. Written from knowledge, not checked against current docs: if streaming breaks, check event names (`response.output_text.delta`, `response.completed`, `response.incomplete`, `response.failed`, `error`).
- URLSession `bytes.lines` drops blank lines, so `SSEParser` emits an event at every `data:` line (both providers send one data line per event).
- Key validation = listing models with the key. Keys: Keychain, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, service `com.pradyot.zirbam.apikeys`, account = provider raw value. Paste uses SwiftUI `PasteButton` (no iOS paste-permission prompt).
- Defaults: answers `claude-opus-5-5`, helper `claude-haiku-5-5`; for OpenAI the newest undated full-size model and the newest undated "mini" (`ModelChoice`).

## Import details

- Imports run in a detached task; progress is 90% extraction, 10% storing. A source stays `importing` until done; on launch `LibraryModel.load()` restarts interrupted imports from the stored file.
- PDFs with no text on any page fail with `ImportError.noTextLayer` (OCR is step 7). Partially scanned PDFs import, with a `note` listing pages without text.
- PageCleaner removes any top/bottom line (digits ignored) repeated on ≥25% of pages (min 3): test fixtures must vary page text, or real body lines are removed as "headers".
- Share sheet: `CFBundleDocumentTypes` (com.adobe.pdf, Alternate) in project.yml; files arrive in Documents/Inbox via `onOpenURL` and are deleted after copying.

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
