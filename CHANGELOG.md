# Changelog

## 0.4.0

### Added
- `GET /assets?updated_since=<ISO 8601>` lists assets changed since a time, ordered by `updated_at` and `id`; `order=updated_at,id` gives that order without the filter.
- Assets include the `checksum` (base64 MD5) and `byte_size` of their original file.
- Events `asset_updated.dam`, `asset_deleted.dam` and `collection_changed.dam`.
- Extension points: `config.asset_serializer_extensions`, `ActiveSupport.on_load(:dam_assets_controller)` and `Dam.feature_flags`.
- An OpenAPI description of the API, `swagger/v1/openapi.yaml`.

### Changed
- `GET /assets/:id/stream` sends files in chunks instead of loading them into memory. It also supports suffix ranges (`bytes=-500`), `ETag` and `If-Range`, and answers 416 to ranges past the end of the file.
- `GET /assets` and `/assets/search` are ordered by `id` unless `order` or `updated_since` is given (before, the order was undefined and pages could overlap).
- Changing an asset's tags updates its `updated_at`; changing a collection's assets updates the collection's.

### Fixed
- `POST /collections/:id/add_asset` reported success without adding the asset.
- Deleting or purging an asset that is in a collection failed.
- Removing a tag from an asset left the cached asset list unchanged.
- `POST /drop_zones/:id/subscribe` always failed with "Tenant must exist".
- `DELETE /face_people/:id` always failed.

### Upgrading
New installs get an index for `updated_since`. Existing apps should add it:

```ruby
add_index :dam_assets, [ :tenant_id, :updated_at, :id ]
```

## 0.3.3

### Fixed
- Admins (`user.admin?`) saw assets in the recycle bin in `GET /assets`, `GET /assets?q=` and `GET /assets/search`, and those assets were counted in `meta.total_count`. The asset policy scope now leaves out soft-deleted assets for every role. They are still available through `recycle_bin`, `restore` and `purge`.
- For admins, `GET /assets/:id`, `update`, `destroy` and `lineage` now return 404 for a soft-deleted asset, as they already did for other roles. Deleting an asset that is already in the recycle bin no longer restarts its purge countdown.
- For every role, soft-deleted assets no longer appear in smart folder assets and `asset_count`, `GET /tags/:id` and `Tag#asset_count`, collection `asset_count` and `asset_ids`, or drop zone `/files`, `recent_files` and `file_count`.

## 0.3.2

### Security
- Watched-folder scans detected file types by running `file` through a shell with the file name interpolated, so a file named like `x"$(command)".png` ran that command as the app user. Types are now detected with Marcel, in process. **Anyone who can write files into a watched folder could run commands on the server; upgrade.**

### Fixed
- Watched-folder scans silently skipped every file on systems without the `file` command (for example slim Docker images).
- Scans no longer include subfolders as files, and treat `[`, `{` etc. in the folder path literally.
- Skipped files (unsupported type, too large, already imported) count as `files_skipped` instead of `files_processed`.
- A failure to delete an oversized file no longer fails the whole scan.
- "Scan completed" notifications are created only when a scan imported something or hit errors.

### Added
- `Dam.config.watched_folder_keep_originals` (default `false`). When true, imported files stay in the folder (e.g. a read-only NAS archive) and are recognized by path on later scans. Note: if an imported asset is deleted and purged, the file is imported again on the next scan.

## 0.3.1

### Fixed
- Drop zones: `GET /drop_zones/:id` and `/drop_zones/:id/files` no longer call a `download_url` route the host had to define; file URLs come from `Dam::AssetUrls` (stream and thumbnail).
- Watched folders: `create` sets the current tenant (it always failed with "Tenant must exist").
- Watched folders: `scan_history` returns the list of scans (the block was attached to `render`).
- Tags: deleting a tag as a non-admin writer queried the old `tags` table.
- Asset lists: the first change in a tenant after a cache reset didn't invalidate the cached list (a missing version and the first bump both read as 1), so new uploads stayed hidden until `DAM_ASSET_LIST_CACHE_TTL_SECONDS` passed.

### Security
- Watched folders are managed by tenant owners and admins only; before, any signed-in user could create, scan or delete one for any server path.
- New `Dam.config.watched_folder_roots`: when set, watched-folder paths must resolve (including `..` and symlinks) inside one of these directories.

## 0.3.0 (unreleased)

**AI auto-tagging is provider-neutral.** It supports OpenAI, Anthropic Claude, and OpenAI-compatible servers (Ollama, vLLM, LM Studio, OpenRouter), chosen with `DAM_AI_PROVIDER`, `DAM_AI_MODEL`, `DAM_AI_API_KEY` and `DAM_AI_BASE_URL`, or `config.ai_provider` for a custom adapter. Existing installs that only set `OPENAI_API_KEY` keep using OpenAI.

- **Breaking:** `ruby-openai` is no longer a dependency. Add `gem "ruby-openai"` (OpenAI and compatible servers) or `gem "anthropic"` (Claude) to your Gemfile.
- **Breaking:** `Dam::Ai::Client` is replaced by `Dam::Ai::Providers` (`Base`, `OpenAi`, `Anthropic`).
- Auto-tagging is only enqueued, and `POST /assets/:id/auto_tag` only accepted (otherwise 422), when a provider is configured. Before, uploads without an OpenAI key queued jobs that failed.
- A refused or unsupported image is recorded in `ai_tagging_error` without retrying the job.
- `ai_usage.dam` events also carry `provider:` and `model:`.
- New `Dam.ai_tagging_enabled?` and `Dam.face_detection_enabled?`.
- New `config.queue_names` sets the Active Job queue per job kind. **Breaking:** `Dam::PurgeAssetJob` now uses `:default` instead of `:backup_replication`; set `config.queue_names = { purge: :backup_replication }` to keep the old queue.
- New `config.watched_folder_scheduler`: `:self_enqueue` (default, as before) or `:external`, for apps that schedule `Dam::WatchedFolderSchedulerJob` themselves (e.g. Solid Queue recurring tasks).

## 0.2.0 (2026-11-24)

**Breaking:** all tables are now prefixed `dam_` (`dam_assets`, `dam_tags`, `dam_groups`, …) so they don't collide with host tables. Models use the engine's default `dam_` prefix instead of explicit `table_name`s. Existing installs need a migration that renames the 16 tables (`rename_table :assets, :dam_assets`, and so on; Rails renames default-named indexes with them, and foreign keys follow). Columns and polymorphic types (`Dam::Asset`) are unchanged.

## 0.1.0 (2026-11-23)

First standalone release.

- JSON API for assets (uploads, thumbnails, previews, poster frames, derivatives and lineage, recycle bin, streaming), tags, collections, smart folders, groups, drop zones, watched folders, and face people/detections.
- Host integration through `Dam.config` (tenant/user classes, parent controller, current tenant/user, stream-token auth, storage, retention, serializers, AI request wrapper) and `ActiveSupport::Notifications` events (`asset_created.dam`, `asset_destroying.dam`, `ai_usage.dam`).
- `bin/rails generate dam:install` for the tables (PostgreSQL) and initializer.
- Optional OpenAI auto-tagging and AWS Rekognition face recognition.
