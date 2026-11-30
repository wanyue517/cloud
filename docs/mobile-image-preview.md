# Mobile image preview

The app first reuses the current file's list thumbnail, then requests the screen image. JPEG files between 512 KiB and 64 MiB can use an existing 2048 px derivative; other formats retain the original/compatible image path. The explicit 查看原图 action uses the original still-image endpoint (download remains unchanged). New JPEG uploads enqueue bounded best-effort preview warming after the database transaction commits; older files generate lazily.

The session cache is scoped by server, account, space, node and version, capped at 48 MiB / 32 entries / two minutes, with an 8 MiB per-item limit. Cached screen images are reauthorized before display. Protected and linked-poster resources are excluded; lock/session reset clears caches. No persistent cache or public image URLs are introduced. Adjacent JPEGs are prefetched sequentially only outside cellular/save-data/offline mode.

Live Photo inspection no longer competes with initial still-image loading in the app; video preparation is deferred until interaction. Video reuses available list posters, and existing Range/direct/proxy/HLS behavior stays unchanged.

## Acceptance checks

- Open a listed JPEG: thumbnail is immediately visible; screen image replaces it without a blank interval.
- Swipe rapidly across photos, including uncached and mixed-format files: no stale photo is rendered; canceled requests cannot update the new selection.
- Close and reopen: eligible in-memory cache hits revalidate permissions; version changes, account/server changes, and private locks must not reuse stale media.
- Test EXIF rotated JPEG, GIF animation, transparent PNG, HEIC, paired Live Photo, hidden descendants, revoked sharing, large images and cellular mode.
- Measure tap-to-first-paint, screen-ready and original-ready in real iOS/Android WebViews with cold/warm R2 storage. Cold legacy files may still require materialization. Do not enable HLS by default or persistent image caching until dedicated privacy and device tests are complete.
