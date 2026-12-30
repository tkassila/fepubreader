# fepubreader Project Rules

## Language & Communication
- Respond concisely to the user in **Finnish** with clickable `file://` markdown links to referenced files and lines.
- Keep code, comments, and class/method identifiers in **English**.
- Give every `IconButton` a short descriptive on every ui language available `tooltip:`.

## Tooling & Verification
- Always verify changes with `fvm flutter analyze && fvm flutter test` (not raw `flutter` or raw `./gradlew`).
- Maintain a clean baseline: `No issues found!` and all tests passing.

## Metadata & Sync JSON Contracts (`/Books/*.json`)
- **`calibre_metadata.json`**: Primary metadata source. Refresh `IndexedBook` whenever `calibreMeta.bookUid != existingBook.bookUid`, even if `metadataSha256` is unchanged.
- **`/Books/user_deleted_books.json`**: Preserve `isDeletedByUser = true` entries on every `_saveIndex` / rescan path; only `permanentlyDeleteMetadata` removes them permanently (from both the index and the JSON file). Always include `bookUid` and key/deduplicate entries by `uid:<bookUid>` first (falling back to lowercase `fileName`, then normalized `path`).
- **`/Books/read_books.json`**: Uses a list-based `readBooks` array (not a `booksByFileName` map). Always write `bookUid` when non-empty, and match local books in priority order: `bookUid` → `fileName` → normalized `path`.

## Reader & TTS UX Invariants (EPUB & PDF)
- Keep `lib/view/epub_page.dart` and `lib/view/pdf_page.dart` consistent for shared reader/TTS features (dual-pane/split-view independence, fullscreen toggle, selection panels, jump history).
- **Floating black TTS bar clearance**: Whenever the floating TTS bar (`BookTtsService.floatingBarBottomInset(compact: ...)`) is visible for a pane, keep the spoken/highlighted word's line at least **2 lines above** the top of the bar (EPUB: bottom scroll padding + anchor check; PDF: `computeZoomedTtsCentering` with `bottomObstruction`, `wordBottomY`, and `lineHeight`).
- **PDF TTS zoom & line tracking**: Do not disable `_followTtsWord` inside `onInteractionStart` (a trailing finger lift during pinch-zoom causes a false pan). In `onInteractionEnd`, update `_userTtsZoom1`/`_userTtsZoom2` on zoom changes (`> 0.01`) while keeping tracking enabled; disable tracking only on deliberate pans (`> 40` logical px).
- **Selection panel dismiss (`X`)**: Only hides the lower black selection control panel — never clears the text highlight, selection handles, or upper toolbar.

## Bookshelf, Search & Collections Invariants
- **Immediate latest-book refresh on return**: Reader `dispose()` runs `ReadingPositionService.saveToDisk(...)` asynchronously. In `ListBookPage._openBook`, update the just-read book's `lastReadTimestamp` immediately via `setState`, then `await ReadingPositionService.saveToDisk()` and `await ReadingPositionService.waitForPendingSaves()` before reloading `IndexedBookScanner.lueIndeksi()`.
- **Shared book row dialogs (`lib/view/book_item_dialogs.dart`)**: Share edit, delete, and `showAddToCollectionMenu` dialogs between `ListBookPage` and `BookSearchPage` instead of duplicating them.
- **Search result gestures (`lib/view/book_search_page.dart`)**: Short tap expands metadata with the `"Avaa kirja lukuun"` button at the top (no `"Pitkä painallus..."` hint); long press opens `BookItemDialogs.showAddToCollectionMenu` (matching the bookshelf) and propagates newly created collections back via `onKokoelmaLuotu`.
