# Unified one-loader deployment

Use `loaders/vichop.lua` once on Main and every Searcher. It opens the shared Vichop app. In **Room & accounts**, choose Main or Searcher and enter the same room key for the fleet. Main publishes target filters and Searchers report findings. Existing role URLs remain compatibility aliases.

The UI uses vendored WindUI 1.6.66 (MIT, pinned commit) with local icons, no UI-library runtime download, and no library analytics. The mobile layout stacks controls with 44px tap targets; portrait behavior is source-tested but no live mobile client was available.

Private credentials, room keys, device identities, and local executor files are excluded. See `docs/features.md` and `docs/setup.md`.
