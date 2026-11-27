
## Unified one-loader mode

Use `loaders/vichop.lua` once on every account. It opens the premium WindUI app, where each account selects `Main account` or `Searcher` and enters the same room key. Main publishes room search settings; Searchers report finds and can hold a found server for Main. Existing role URLs remain compatibility aliases. The one-loader app stores a room profile per account and caches role continuation locally.

WindUI is vendored at a pinned commit in `src/vendor/` under its MIT license. The vendored source is patched to use embedded icon packs and cleanly disconnect its global input listeners. No runtime library download or analytics request is used. See `docs/features.md` and `docs/setup.md`.
