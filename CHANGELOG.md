# Changelog

## 0.5.15 — Public release

- Present Mirror Memory as a native system sheet with a visible grabber and system dismissal gestures, instead of a full-screen page.
- Fix Shorts seek-preview mirroring by resolving the active video's mirror state from the shared Shorts root when the preview sits outside the player.
- Simplify rendering-state storage, memory-card geometry, menu callbacks, memory-list refreshes and local cover-request handling.
- Preserve existing mirroring preferences, playback-session isolation, memory data, search, selection and deletion behavior.
- Retain on-demand list and cover loading. Use the system presentation and transition without experimental preloading or custom animation handling.
- Remove all development probes, diagnostic exports and test controls.

## 0.5.6 — Public release

- Move mirroring and mirror memory to a single row in the first-level player menu for regular videos and Shorts. Tap the row to toggle playback mirroring; use the switch to save or clear the per-video preference.
- Replace the previous host-specific memory list with an independent full-screen SwiftUI page, using native search, edit mode, swipe actions, and toolbar controls.
- Add top-toolbar batch removal, live selected count, and native Done. Keep search available while selecting; restrict clearing and confirmation to the current search results when filtering.
- Automatically close search after clearing the last matching memory; retain the current playback state when clearing stored preferences.
- Retain the existing local memory store, metadata, ordering, thumbnail handling, and independent playback sessions.
- Remove development probes and export tools. Retain the tested native entry feedback, system transition, and versioned dylib filenames.

## 0.4.66 — Public release

- Add Mirror Memory management directly in YouTube Settings: thumbnails, titles, creators, local search, single swipe-to-clear, multi-selection, and clear-all.
- Keep saved preferences independent of active playback state.
- Show the total remembered video count in the search placeholder, updated when memories are removed.
- Preserve tested native list behavior and remove development-only probes and log exports.
- Use VERSION as the single source for versioned build filenames and GitHub Actions artifact names.
- Revise the bilingual project README and update the project's copyright attribution.
