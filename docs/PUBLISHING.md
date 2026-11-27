# Unified one-loader deployment

Use `loaders/vichop.lua` once on Main and every Searcher. It opens the shared Vichop app. In **Room & accounts**, choose Main or Searcher and enter the same room key for the fleet. Main publishes target filters and Searchers report findings. Existing role URLs remain compatibility aliases.

WindUI is vendored at a pinned MIT commit with local icons and no runtime analytics/download. The unified UI includes Windy, Sprouts, Mondo, Combat, Nectar and Performance tabs. Mobile controls use responsive tabs and large tap targets.

Private credentials, room keys, device identities, and local executor files are excluded. See `docs/features.md` and `docs/setup.md`.
