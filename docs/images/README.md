# Product screenshots

Real captures of the running app. Never substitute mockups.

`./scripts/capture-screenshots.sh` walks through the app and writes captures to `build/screenshots` (about seven minutes; takes focus). Storage pages use generated sample folders. CPU, memory, processes and disk totals are the Mac's own readings.

**Review every image before publishing.** Don't publish `background-tasks.png` or `process-details.png`: they show your own services and full paths.

- [x] Overview, with five minutes of charts: `mac-pulse-overview.png`
- [x] Storage suggestions, sample data: `mac-pulse-storage.png`
- [x] Cleanup review, sample data: `mac-pulse-cleanup-review.png`
- [x] Menu bar panel: `mac-pulse-menu-bar.png`. Use one whose headline and pressure agree. Check that nothing readable shows through behind it.
- [x] Small widget: `mac-pulse-widget.png`, captured from the desktop with `screencapture -x -o -l<window id>`, so nothing else is in the image.
- [ ] Medium and large widgets: place them first; the script can't.

Social images: `swift scripts/make-social-card.swift docs/images/mac-pulse-overview.png build/social` writes 1280 × 640 (GitHub → Settings → Social preview) and 1200 × 630 (link previews).
