# diurn

A local-first Flutter journal for Android. Notes, configuration, media access,
and caches are on the device. There is no Diurn server, hosted account, or
remote-note mode.

## Storage

- **Notes:** one user-selected Storage Access Framework (SAF) folder containing
  `YYYY-MM-DD.md` files. The persisted grant survives app restarts. Existing
  files are never moved or migrated.
- **Configuration:** profile, questions, appearance, template, and album choices
  live in app-private preferences. Settings → Import / export transfers them
  between devices without imposing a shared filesystem layout.
- **Journal snapshot:** an app-private, notes-folder-scoped cache paints the
  previous journal immediately while SAF refreshes it. Successful local writes
  update this snapshot immediately.
- **Media:** Android MediaStore images and videos. Settings → Storage → Local
  media selects albums; a fresh configuration selects every album. A recent-
  items pass paints cold starts quickly, complete metadata snapshots paint warm
  starts, and all tabs share one fresh library scan. Native MediaStore change
  notifications invalidate stale results automatically. Local media publishes
  before Immich merging, so a slow server cannot delay device thumbnails.
  Large merged libraries use one virtualized row list with known extents and
  inline day separators. Every item remains in the timeline, only visible rows
  build, and pinned-day lookup uses cached offsets. Android 10+ uses bounded
  native MediaStore thumbnails for images and videos, with Photo Manager fallback on older versions. Thumbnails use 320px decodes,
  static placeholders, and app-private byte caching; video playback URIs resolve
  on demand. Original media is never copied into that cache.

### Remote libraries

Remote folders can be synced locally through Syncthing or another Android-
indexed folder; they appear in the album picker like other local albums.

**Immich is also supported directly.** Settings → Storage → Immich media asks
for the server URL and an API key created under Immich → Administration → API
Keys. Grant `asset.read`, `asset.view`, and `asset.download`. Credentials use
Android Keystore-backed secure storage, are excluded from exports, and never
appear in media URLs or cache keys. Local and Immich captures merge with
local-first duplicate suppression. Motion-photo stills retain their Immich
companion-video identity while hidden companions stay out of the timeline.
Either source can fail without blocking the other. No Diurn backend is involved.

## Runtime boundaries

- `Api` is the small facade shared by screens.
- `LocalStore` owns SAF notes, app-local configuration, and journal snapshots.
- `DeviceMediaStore` owns MediaStore queries, album selection, media snapshots,
  and scan sharing. `ImmichStore` is an optional direct API source with secure
  credentials and short-lived shared metadata caching. Large Immich responses
  and media snapshots use background JSON isolates; large local/Immich merges
  and sorts also run off the UI isolate. Thumbnail bytes have a separate
  device-cache lifecycle.
- Screens keep previous content during refreshes. Hidden tabs retain state
  offstage without laying out or painting their grids; navigation does not
  crossfade two media grids. Leaving Settings without a save does not rescan
  other tabs. SAF and MediaStore remain the sources of truth; every cache is
  disposable and validated by folder or media configuration.

## Features

- **Today:** offset-adjusted local date, date picker with entry markers,
  overwrite protection, per-day media, and immediate journal updates after save.
- **Journal:** cached startup, search, exact frontmatter filters, month groups,
  draggable scrollbar, adjustable card size, editing, deletion, progressive
  media covers, and a complete per-day media strip inside each entry.
- **Media:** selectable local albums, optional Immich assets, local-first
  deduplication, day grouping, adjustable tile size, draggable scrollbar,
  native image/video thumbnails, image lightbox, and authenticated playback.
  Android `.MP.jpg` motion photos use the still by default; viewer playback
  extracts the local MP4 on demand and falls back to Immich's companion video.
- **Obsidian:** Today and entry views offer Open in Obsidian, and entry
  `[[note]]` / `[[note|alias]]` wikilinks are tappable. Standard
  `ObsidianVaults/<vault>/…` layouts generate vault-relative URIs; other
  shared-storage folders use Obsidian's absolute-path lookup.
- **Settings:** friendly decoded folder labels, current-offset timezone
  dropdown, questions, template editor, appearance, profile import/export,
  defaults, and device-cache clearing. The notes folder changes directly from
  General → Storage.

## Development

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

The application code is under `lib/`; Android host integration is under
`android/`. The former Rust server and connection UI were removed; they remain
available in Git history for recovering old hosted data. Updating the app does
not delete or modify a previously running server or its files. Copy any notes
you want to keep into the selected local SAF folder.

## Android packaging

The launcher composites `assets/diurn_bg.jpg` and `assets/diurn_fg.png` into
legacy icons and uses them as adaptive-icon layers. The transparent foreground
occupies 60% of the adaptive canvas to keep its corners inside rounded masks.
The splash follows system day/night mode and uses the same safe-zone foreground.
Scrollbar thumbs stay hidden until scrolling and are inset below pinned headers;
navigation actions use circular ink feedback.

```sh
flutter build appbundle --release
```

Before Play Store submission, replace the debug signing configuration in
`android/app/build.gradle.kts` with an upload keystore kept outside Git. The
debug-signed release bundle is suitable for local testing, not store upload.
