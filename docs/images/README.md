# Actual product screenshots

Keep representative real captures here. Do not substitute mockups or generated images for the running app.

1. Open **Mac Pulse** and leave monitoring running at least a minute to fill the charts.
2. Select Overview, use a window around 1160 × 850 points, and scroll to show the metric cards and process leaders. Avoid other windows/private desktop content.
3. Press **Command-Shift-4**, then Space, and click the app window. Move the capture here as `mac-pulse-overview.png`.
4. Add a medium Mac Pulse widget through desktop → Edit Widgets. Capture just it as `mac-pulse-widget.png`, with readings and sample time visible.
5. Inspect the final app, then add near the top of README:

   ```md
   ![Mac Pulse native dashboard](docs/images/mac-pulse-overview.png)
   ```

Check light/dark and small windows manually. Retain additional captures only to document a specific result; avoid duplicate screenshot series.

## Launch screenshot checklist

Check every image for private process names, folder names and notifications before publishing.

- [ ] **Overview** (`mac-pulse-overview.png`): in a normal window after five minutes, with full charts and Normal memory pressure. Also used for the portfolio cover and link preview.
- [ ] **Storage** (`mac-pulse-storage.png`): the Suggestions tab after a scan, with no personal file names.
- [ ] **Menu bar** (`mac-pulse-menu-bar.png`): the open panel, with Settings → Show in the menu bar → Always.
- [ ] **Widgets** (`mac-pulse-widget.png`): small, medium and large, with the sample time visible.
- [ ] **Social preview**: after replacing the Overview capture, run `swift scripts/make-social-card.swift docs/images/mac-pulse-overview.png build/social`. It writes 1280 × 640 (GitHub Settings → Social preview) and 1200 × 630 (link previews).

### Portfolio update, after the new captures

In the portfolio repository, replace `content/projects/mac-pulse/images/overview-optimized.webp`, add the Storage, menu bar and widget images beside it, and list each one under `assets` in `project.json` with a caption. Use the 1200 × 630 card as `images.thumbnail` only if the page looks right with it. Then run `npm run sync:local-projects`, `npm run validate:portfolio` and `npm run build`, and check the page before pushing.
