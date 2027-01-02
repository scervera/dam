# DAM

A multi-tenant digital asset management engine for Rails. It adds a JSON API for:

- **Assets:** uploads with thumbnails, previews and video poster frames; image derivatives such as crops, with lineage; a recycle bin with retention; byte-range streaming.
- **Organizing:** tags, collections, smart folders (saved tag queries), groups and drop zones (shared upload areas).
- **Watched folders:** scan a directory on a schedule and import new files.
- **AI, optional:** image auto-tagging with OpenAI, Anthropic Claude or any OpenAI-compatible server (Ollama, vLLM, LM Studio, OpenRouter), and AWS Rekognition face detection and recognition (`person:Name` tags).

Your application keeps its own tenants, users, authentication and storage. The engine plugs into them through `Dam.config`.

**License:** [PolyForm Noncommercial 1.0.0](LICENSE.md). This is a *source-available* license, not an OSI open-source license: you may use, modify and share the engine for noncommercial purposes. Commercial use requires a separate license from Cervera Ventures LLC.

## Requirements

- Ruby 3.2+ and Rails 8.0+
- PostgreSQL (the tables use `jsonb`)
- Active Storage, configured in your app
- System tools: [libvips](https://www.libvips.org/) for image processing, `ffmpeg` for video thumbnails and poster frames, and `exiftool` for metadata. On Ubuntu: `apt-get install libvips libimage-exiftool-perl ffmpeg`.
- Background jobs through Active Job (any adapter)

## Installation

The gem is distributed from GitHub, not RubyGems (a different gem named `dam` may exist there):

```ruby
# Gemfile
gem "dam", git: "https://github.com/scervera/dam.git", tag: "v0.4.0"
```

```bash
bundle install
bin/rails active_storage:install   # if you don't use Active Storage yet
bin/rails generate dam:install --tenant-table=tenants --user-table=users
bin/rails db:migrate
```

The generator adds a migration for the DAM's 20 tables (all prefixed `dam_`, e.g. `dam_assets`, `dam_tags`) and `config/initializers/dam.rb`. Then mount the API inside your API scope:

```ruby
# config/routes.rb
scope "api/v1" do
  mount Dam::Engine, at: "/"
end
```

The endpoints are now served at `/api/v1/assets`, `/api/v1/tags` and so on.

## What your app provides

### An API base controller

`config.parent_controller` names it. The DAM's controllers inherit from it, so it must provide:

| Method | Purpose |
|---|---|
| `authenticate_user!` | A `before_action` that rejects unauthenticated requests |
| `current_user` | The signed-in user |
| `tenant_scope(relation)` | Limits a relation to the current tenant, e.g. `relation.where(tenant: Dam.current_tenant)` |
| `render_success(data, status = :ok)` | Renders a JSON response |
| `render_error(message, status)` | Renders a JSON error |

It should also handle `Pundit::NotAuthorizedError`, for example by rendering a 403. The DAM authorizes with its own [Pundit](https://github.com/varvet/pundit) policies.

### A user model

| Method | Used for |
|---|---|
| `admin?`, `tenant_owner?`, `dam_writer?` | Permissions. Admins, owners and writers can create and change content; anyone signed in can view |
| `disabled?`, `email`, `tenant` | Account checks and display. `tenant` is only needed by the default `tenant_for_request` |
| `assets`, `collections`, `smart_folders` | `has_many` to `Dam::Asset`, `Dam::Collection` and `Dam::SmartFolder` (`user_id`) |
| `owned_groups`, `owned_drop_zones` | `has_many` to `Dam::Group` and `Dam::DropZone` (`owner_id`) |
| `subscribed_drop_zones` | `has_many :subscribed_drop_zones, through: :drop_zone_subscriptions` (`Dam::DropZoneSubscription`) |

### A tenant model

It needs `users` (used by the default `find_tenant_user` and `import_user_for`) and `name`. The DAM's tables reference it through `tenant_id`.

`spec/dummy` is a complete minimal host app; see its `User`, `Tenant` and `ApplicationController`.

## Configuration

Set these in `config/initializers/dam.rb`. Every setting is documented in [`lib/dam/configuration.rb`](lib/dam/configuration.rb).

```ruby
Dam.configure do |config|
  config.tenant_class = "Tenant"
  config.user_class = "User"
  config.parent_controller = "Api::BaseController"

  # Where the current tenant and user live (default: Dam::Current).
  config.current_tenant = -> { Current.tenant }
  config.set_current_tenant = ->(tenant) { Current.tenant = tenant }
  config.current_user = -> { Current.user }
  config.set_current_user = ->(user) { Current.user = user }

  # Authenticates the Authorization header on GET /assets/:id/stream (see "Streaming").
  config.authenticate_token = ->(token) { User.find_by_api_token(token) }
  config.tenant_for_request = ->(user, request) { user.tenant }
  # Whether the user a stream token was issued to may still stream in the tenant.
  config.stream_token_user = ->(user_id, tenant) { tenant.users.active.find_by(id: user_id) }

  config.soft_delete_enabled = -> { true }    # recycle bin instead of immediate deletion
  config.asset_retention_days = -> { 30 }
end
```

Other settings:

| Setting | Default | Purpose |
|---|---|---|
| `find_tenant_user` | `tenant.users.find(id)` | Finds a tenant's user, e.g. when adding group members |
| `import_user_for` | `tenant.users.first` | Who owns files a watched folder imports |
| `storage_service_for` | `nil` (default service) | Active Storage service for generated files |
| `watermark_for` | `nil` (no watermark) | `->(tenant) { Hash or nil }`: the watermark for `GET /assets/:id/watermarked`; see [Watermarks](#watermarks) |
| `serialize_user`, `serialize_tenant` | `{ id: }` | How an asset's user and tenant appear in responses |
| `ai_provider` | `nil` (from ENV) | AI auto-tagging provider; see [AI auto-tagging](#ai-auto-tagging) |
| `ai_request_wrapper`, `ai_retryable_errors` | Pass-through, none | Wraps every AI request, e.g. for rate limiting; errors listed are retried |
| `queue_names` | `:default` for all | Active Job queue per job kind: `default`, `ai`, `purge`, `scheduler`. Set only the ones you change |
| `watched_folder_roots` | `nil` (any path) | Directories watched folders may point into, e.g. `[ "/watched" ]` |
| `watched_folder_keep_originals` | `false` | `true` leaves imported files in the watched folder (read-only archives); `false` moves them into the DAM |
| `watched_folder_scheduler` | `:self_enqueue` | How `Dam::WatchedFolderSchedulerJob` repeats; see below |
| `watched_file_settle_seconds` | `10` | A file must be unchanged this long before a scan imports it |
| `drop_root` | `nil` (off) | Where network drops are written; see "Network drops" below |
| `network_drops_unavailable_reason` | `->(tenant) { nil }` | Why network drops can't be turned on (e.g. no HTTPS), or `nil` |
| `dav_url_for` | `->(folder) { nil }` | The address of a folder's network drop share, returned as `dav_url` |
| `stream_url_strategy` | `:auto` | What `GET /assets/:id/stream_url` returns: `:auto` (presigned storage URL, or a signed stream URL on the Disk service), `:storage` or `:signed` |
| `stream_url_ttl` | 15 minutes | Lifetime of presigned storage URLs |
| `stream_token_ttl` | 2 hours | Lifetime of signed stream tokens (`?st=`) |
| `stream_token_secret` | Derived from `secret_key_base` | Signs stream tokens; changing it invalidates them |
| `stream_token_user` | `find_tenant_user`, minus `disabled?` users | `->(user_id, tenant) { user or nil }`: whether a stream token's user may still stream |
| `stream_allowed_origins` | `[]` | Origins that may read `/stream` with fetch/XHR (e.g. hls.js) or a `crossOrigin` media element: strings, or `->(origin) { bool }` |
| `accept_session_token_in_query` | `false` | Migration aid: still accept a login token in `/stream?token=`, logging a deprecation warning |
| `upload_root` | `storage/dam_uploads` | Where pieces of uploads in pieces are kept; see [Uploads in pieces](#uploads-in-pieces) |
| `upload_to_bucket` | `-> { false }` | Uploads in pieces go straight to the S3 bucket; see [Uploads in pieces](#uploads-in-pieces) |
| `upload_bucket_endpoint` | `nil` | The bucket's address as browsers reach it, when it differs from the app's |
| `upload_reserve_bytes` | `-> { 1.gigabyte }` | Space that must stay free there: an upload that would go below it is refused (507) |
| `face_collection_prefix` | `AWS_REKOGNITION_COLLECTION_ID` or `"dam-faces"` | Prefix of the per-tenant Rekognition collections |

## Events

The DAM publishes `ActiveSupport::Notifications` events for side effects your app may care about:

| Event | Payload | When |
|---|---|---|
| `asset_created.dam` | `asset:` | After an asset is created and committed, e.g. for usage metering |
| `asset_updated.dam` | `asset:` | After an asset, its tags or its files change, or it is restored from the recycle bin |
| `asset_deleted.dam` | `asset:` | After an asset is moved to the recycle bin, and again when its row is deleted (`asset.destroyed?`). Can repeat, so handle it idempotently |
| `collection_changed.dam` | `collection:` | After a collection or its assets change, or it is deleted (`collection.destroyed?`) |
| `asset_destroying.dam` | `asset:` | Before an asset row is deleted. Delete rows that reference it here; an exception aborts the delete |
| `asset_merging.dam` | `asset:`, `into:` | Before a duplicate (`asset`) goes to the recycle bin in favour of the one that is kept (`into`), in the same transaction. Move rows that reference it here; an exception undoes the merge |
| `ai_usage.dam` | `tenant:`, `input_tokens:`, `output_tokens:`, `provider:`, `model:` | After each AI request |

```ruby
ActiveSupport::Notifications.subscribe("asset_destroying.dam") do |event|
  Transcript.where(asset_id: event.payload[:asset].id).delete_all
end
```

## Extending the DAM

Add-on gems and host apps can plug in without patching the engine:

```ruby
# Extra attributes on every asset. List responses are cached and shared between users, so
# the result must depend on the asset only.
Dam.config.asset_serializer_extensions << ->(asset) { { rating: Rating.for(asset) } }

# Code that runs in Dam::Api::V1::AssetsController.
ActiveSupport.on_load(:dam_assets_controller) { include MyAssetActions }

# Optional features, for your app to report to its API clients.
Dam.feature_flags[:desktop_sync] = true
```

## API

[`swagger/v1/openapi.yaml`](swagger/v1/openapi.yaml) describes every endpoint (OpenAPI 3.0), for example to generate a client. All endpoints are relative to the mount point.

| Resource | Endpoints |
|---|---|
| Assets | `GET/POST /assets`; `GET/PATCH/DELETE /assets/:id`; `GET /assets/search`, `/assets/recycle_bin`; `POST /assets/:id/restore`, `DELETE /assets/:id/purge`; `POST /assets/:id/add_tag`, `DELETE /assets/:id/remove_tag`; `POST /assets/:id/derivatives`, `GET /assets/:id/lineage`; `POST /assets/:id/generate_poster_frame`; `GET /assets/:id/stream`, `/assets/:id/stream_url`, `/assets/:id/watermarked`; `POST /assets/:id/auto_tag`, `/detect_faces`, `GET /assets/:id/faces` |
| Tags | `GET/POST /tags`, `GET/PATCH/DELETE /tags/:id`, `GET /tags/popular`, `/tags/search` |
| Collections | `/collections` (CRUD), `POST /collections/:id/add_asset`, `DELETE /collections/:id/remove_asset`, `GET /collections/public_collections` |
| Smart folders | `/smart_folders` (CRUD), `GET /smart_folders/:id/assets`, `POST /smart_folders/:id/pin`, `/unpin`, `GET /smart_folders/sidebar` |
| Groups | `/groups` (CRUD), `POST /groups/:id/add_member`, `DELETE /groups/:id/remove_member` |
| Drop zones | `/drop_zones` (CRUD), `POST /drop_zones/:id/subscribe`, `DELETE /drop_zones/:id/unsubscribe`, `GET /drop_zones/:id/files`, `POST /drop_zones/:id/upload` |
| Watched folders | `/watched_folders` (CRUD), `POST /watched_folders/:id/scan_now`, `GET /watched_folders/:id/scan_history`, `/notifications` |
| Faces | `/face_people` (CRUD), `PUT /face_detections/:id/identify` |

### Keeping a copy in sync

`GET /assets?updated_since=<ISO 8601 time>` lists the assets changed at or after that time, ordered by `updated_at` and `id`. Assets can change while you page through them, so instead of asking for page 2, repeat the request with the last asset's `updated_at`, and ignore assets you already have. (Use `page` only when a whole page has the same `updated_at`.) Start each sync a few seconds before the previous one ended, to catch changes that were still being saved. Deleted assets are not listed; subscribe to `asset_deleted.dam` to track them.

Each asset has the `byte_size` and `checksum` (base64 MD5) of its original file. `GET /assets/:id/stream` supports byte ranges; send its `ETag` as `If-Range` to resume a download.

### Streaming

`GET /assets/:id/stream` sends the original file in chunks and supports byte ranges, so players can seek. It needs the `Authorization` header (checked by `config.authenticate_token`).

Browsers' `<video>` and `<audio>` elements can't send that header. Don't put the login token in the URL: URLs end up in proxy and CDN logs, browser history and `Referer` headers. Ask for a stream URL instead:

```js
const res = await fetch(`/api/v1/assets/${id}/stream_url`, { headers: { Authorization: `Bearer ${token}` } })
const { url, expires_at } = await res.json()
video.src = url
```

The URL only works for that asset and expires at `expires_at`. It is either:

- a presigned storage URL (S3, R2, GCS, Azure), valid for `stream_url_ttl` (15 minutes). The player streams straight from storage, which handles Range requests. Storage checks the URL on every Range request, so when playback fails after it expires, fetch a new URL and resume from `video.currentTime`.
- on the Disk service (or with `stream_url_strategy = :signed`), `/assets/:id/stream?st=<stream token>`, valid for `stream_token_ttl` (2 hours). The token is signed and names the asset, tenant and user; each request checks that the user still passes `config.stream_token_user` and may download the asset.

`/stream` responses carry `Referrer-Policy: no-referrer` and `Cache-Control: private, no-store`, and CORS headers only for `config.stream_allowed_origins`.

CORS matters when a page on another origin reads the file with fetch/XHR (e.g. hls.js), or through a `<video>` or `<audio>` element that sets `crossOrigin` (e.g. to draw frames on a canvas). For signed stream URLs, list that origin in `config.stream_allowed_origins`. For presigned storage URLs, the storage bucket answers instead: give it a CORS rule that allows the origin for `GET` with the `Range` header, and exposes `Content-Range`, `Content-Length` and `Accept-Ranges`. Elements without `crossOrigin` need neither.

### Watermarks

`GET /assets/:id/watermarked` sends a copy of an image with the tenant's watermark stamped on it, as an attachment. Nothing is stored and the original is unchanged. Videos aren't supported (422).

Your app supplies the watermark:

```ruby
config.watermark_for = lambda do |tenant|
  next unless tenant.watermark_enabled? && tenant.logo.attached?

  { image: tenant.logo.download, opacity: 0.5, scale: 0.2, position: "bottom_right" }
end
```

- `image`: the watermark file's bytes. Use a PNG with transparency (WebP and JPEG also work). SVG only works where libvips's SVG loader is allowed, and Active Storage turns it off.
- `opacity`: `0.0` to `1.0`.
- `scale`: the watermark's width as a fraction of the image's width (`0.01` to `1.0`). A tall watermark is shrunk further to fit the image's height less the margins.
- `position`: one of `Dam::ApplyWatermark::POSITIONS`: `top_left`, `top_center`, `top_right`, `middle_left`, `center`, `middle_right`, `bottom_left`, `bottom_center`, `bottom_right`. The margin from the edges is 3% of the image's shorter side.
- `keep_metadata` (optional): watermarked copies are usually sent outside the organization, so their EXIF, XMP and IPTC metadata (GPS location, camera, author...) is removed and only the colour profile kept. Pass `true` to keep it.

Return `nil` and the endpoint answers 404. To preview the result without the API, `Dam::ApplyWatermark.box` and `.placement` give the watermark's size and position for an image's dimensions.

JPEG, PNG and WebP files keep their format; other images (HEIC, TIFF, ...) come back as JPEG and GIFs as PNG (first frame).

### Watched folder scans

Watched folders are scanned by `Dam::WatchedFolderSchedulerJob`. It runs in one of two modes (`config.watched_folder_scheduler`):

- `:self_enqueue` (default): each run enqueues the next one 30 seconds later. Start it once, for example from an initializer: `Dam::WatchedFolderSchedulerJob.perform_later unless Dam::WatchedFolderSchedulerJob.scheduler_pending?`. (`scheduler_pending?` can only see Sidekiq queues; with other adapters it returns `false`.)
- `:external`: each run is a single pass and your app schedules it, for example with a Solid Queue recurring task in `config/recurring.yml`:

  ```yaml
  production:
    dam_watched_folders:
      class: Dam::WatchedFolderSchedulerJob
      schedule: every 30 seconds
  ```

Scans skip files that may still be arriving (modified less than `watched_file_settle_seconds` ago) and never import system clutter: dot-files (`.DS_Store`, `._*`), `Thumbs.db`, `desktop.ini` and `~$*` files.

### Uploads in pieces

`POST /assets` takes a whole file in one request, which a proxy may refuse: Cloudflare's takes at most 100 MB per request on its Free and Pro plans. Uploads in pieces keep every request below 50 MB, and an interrupted upload goes on where it stopped:

1. `POST /uploads` with `{ upload: { filename, byte_size, content_type, client_id, name, description, tag_names, image_width, image_height, collection_id, drop_zone_id } }` checks permission, the size limit and free space before any bytes are sent, and answers with the upload: `id`, `status`, `piece_size`, `received_bytes` and so on. Announcing the same `client_id` again returns the same upload, so a sender can resume after a reload.
2. `PUT /uploads/:id/piece?offset=N`, with up to `piece_size` bytes of the file as the body (`application/octet-stream`). A 409 (`code: "wrong_offset"`) carries the `received_bytes` to go on from.
3. `POST /uploads/:id/finish` answers 202; `Dam::AssetUploadJob` creates the asset in the background. Poll `GET /uploads/:id` until `status` is `done` (with `asset_id`) or `failed` (with `error`).

#### Files the library already has

Each tenant's library keeps one copy of a file: one with the same checksum and size isn't stored again, whatever its name. The upload ends as `done` with `duplicate: true` and the `asset_id` of the asset that has the file, which gets the upload's tags, collection and drop zone. If that asset is in the recycle bin, it's restored.

To save sending such a file, look at `checksum_wanted` in the answer to step 1. When it's true the library has a file of that size: send the base64 MD5 of the whole file to `POST /uploads/:id/checksum` with `{ checksum }`. The answer is the upload, either `done` or still `receiving`, in which case go on with step 2. This is optional, and never restores from the recycle bin: for that the file itself has to arrive.

A host that adds files itself should do it through `Dam::Deduplication.add(asset)` instead of `asset.save!`. It returns `nil` for an invalid asset, and otherwise a result with the `asset` in the library and `duplicate?`.

#### Duplicates already in the library

Files added before 0.15.0, or restored from the recycle bin, can be in the library more than once. Nothing merges them by itself. For admins and owners:

- `GET /duplicates` lists groups of assets with the same checksum and size, those that waste the most space first, with totals. Image edits don't count.
- `POST /duplicates/merge` with `{ key }` merges one group. With `{ all: true }` it merges the next few and answers with `next`; repeat with `after` set to that until it's `null`.

The asset with a version history is kept, or else the oldest whose file is in storage. It gets the others' tags, collections, drop zones, faces and image edits, and a description if it has none. The others go to the recycle bin, so their space is free once they are purged. One that is restored from there has its own tags and collections, but what could only belong to one asset stays with the kept one.

A group is left alone (409, `blocked` in the list) when several copies have a version history (`versions`) or one that would go is checked out (`checked_out`).

#### Straight to the bucket

With S3 storage and `upload_to_bucket` on, an upload's `destination` is `"bucket"`: the file goes from the sender straight into the bucket as a multipart upload, so the bytes never pass through your app or a proxy in front of it. Instead of step 2, for each part of `piece_size` bytes (16 MB, more for files over 160 GB; the last part is shorter):

- `POST /uploads/:id/part_url` with `{ part_number }` (from 1) returns `{ url, expires_at }`. `PUT` the part's bytes to `url` within 15 minutes, and keep the `ETag` header the bucket answers with. Ask for a new link to try again.
- Then `POST /uploads/:id/finish` with `{ parts: [{ part_number, etag }] }` for every part. The job joins them, checks the size and the contents, and the asset uses the object in place.

Announcing the same `client_id` again lists the `parts` the bucket already has. Turn it on only when browsers can reach the bucket and its CORS rule allows `PUT` from your app's address and exposes `ETag`, for example:

```json
[{ "AllowedOrigins": ["https://dam.example.org"], "AllowedMethods": ["PUT"], "AllowedHeaders": ["*"], "ExposeHeaders": ["ETag"], "MaxAgeSeconds": 3600 }]
```

If the bucket can't start a multipart upload, the upload goes to the server as before.

`DELETE /uploads/:id` cancels. Errors are `{ error, code }`. Pieces are kept in `upload_root`, which the web and job processes must share, also when files are stored in S3. Run `Dam::AssetUploadHousekeepingJob` once a day, for example as a Solid Queue recurring task: it removes uploads nobody finished for three days, and records of finished ones after a week. Give your user model `has_many :asset_uploads, class_name: "Dam::AssetUpload", dependent: :destroy`, so a deleted user's pieces go too.

### Document versions

Documents and design files (`versionable: true`) keep a history. The asset is always the latest version; each older file is a `Dam::AssetVersion` with its own thumbnail and preview. Photos, video and audio have no versions.

1. `POST /assets/:id/check_out` shows everyone who has the document (`checked_out_by`, `checked_out_at`) and keeps others from checking in. Everyone can still download it. Then download the file as usual.
2. Check the edited file in with an upload in pieces: `POST /uploads` with `check_in_asset_id`, and optionally a `note`. When it's `done`, `version` is the new number and the checkout is released. A file that hasn't changed only releases the checkout (`duplicate: true`), and `POST /uploads/:id/checksum` finds that out without sending it.
3. `POST /assets/:id/release` gives up a checkout without a new version.

`GET /assets/:id/versions` lists the versions, newest first. Older ones are downloaded with `?version=N` on `/stream` or `/stream_url`. `POST /assets/:id/versions/:number/restore` adds an older file as a new latest version, sharing the stored file. `DELETE /assets/:id/versions/:number` deletes an older one for good.

| | Anyone signed in | Writers | Admins and owners |
|---|---|---|---|
| List and download versions | yes | yes | yes |
| Check out, check in, restore | no | yes, on anyone's document | yes |
| Release a checkout | no | their own | anyone's |
| Delete an older version | no | no | yes |

A check-in is refused, before any bytes are sent and again when they have arrived, with a `code`:

- `filename_mismatch` (422, with `expected_filename`): the file must have the document's filename. Case doesn't count, and after a rename both the original filename and the one it's downloaded with are right. A file with another name is a new upload.
- `checked_out` (409, with `checked_out_by`): someone else has it.
- `newer_version` (409, with `current_version`): a version was added since `base_version`, or since the sender checked it out. To go on anyway, send the latest number as `base_version`.
- `not_versionable` (422). When the file has arrived, the upload can also fail with `error_code` `invalid_file` or `deleted`.

To ask about a normal upload whether it is a new version, send the filenames to `POST /uploads/same_names` with `{ filenames }`. It answers with the documents that have them (`{ documents: [{ filename, asset }] }`).

Checking in without checking out first is fine when nobody has the document. Checkouts don't expire. A checked-out document can't be deleted, by admins either, until it's checked in or released; then its whole history goes to the recycle bin with it. A new version gets a new thumbnail, but AI tagging and face detection don't run again.

### Accepted types

`Dam::Asset.accepted_file_types` lists what the library takes, so your app can publish it and clients can skip other files before sending them:

```ruby
{ content_type: "image/vnd.adobe.photoshop", extensions: [ "psb", "psd" ], file_type: "image", editable: false }
```

`content_type` is what to declare for a file with one of the `extensions` (lowercase, without the dot; each is in one entry only). `file_type` is the asset's category, which drop zones filter on: one that takes `document` takes `pdf` too. `editable` is false for files that the image editor and watermarks can't use. Accepted types that no extension leads to are left out.

The list is a first check. The server still reads the start of the file: the declared type counts only when the contents aren't recognised, or when it is a more specific kind of what they show (an Illustrator file is a PDF inside).

### Design files and documents

| Files | Type | Category | Thumbnail and preview |
|---|---|---|---|
| Photoshop `.psd` `.psb` | `image/vnd.adobe.photoshop` | image | Drawn from the merged picture Photoshop saves with the layers |
| Pixelmator `.pxd` `.pxm` | `image/x-pixelmator` | image | The Quick Look picture inside (often about 512 px) |
| Illustrator `.ai` `.ait` | `application/illustrator` | document | The first artboard, drawn from the PDF content; otherwise the thumbnail inside |
| InDesign `.indd` `.indt` `.idml` | `application/x-adobe-indesign`, `application/vnd.adobe.indesign-idml-package` | document | The page preview inside (256 px unless InDesign's preferences say larger) |
| EPS `.eps` | `application/postscript` | document | The preview inside, if any |
| PDF | `application/pdf` | document | The first page |
| Pages `.pages`, Numbers `.numbers`, Keynote `.key` | `application/vnd.apple.pages`, `.numbers`, `.keynote` | document | The preview inside |
| ePub `.epub` | `application/epub+zip` | document | The cover |
| Word `.docx` `.dotx`, Excel `.xlsx` `.xltx`, PowerPoint `.pptx` `.potx` `.ppsx` | `application/vnd.openxmlformats-officedocument.…` | document | The thumbnail inside; most have none |
| Word `.doc`, Excel `.xls`, PowerPoint `.ppt`, text `.txt` `.csv` | | document | None |

Office files saved with a password are accepted, without a preview. Files with macros (`.docm`, `.xlsm`, `.pptm`) aren't accepted.

PDF previews are made by `Dam::PdfPreviewJob`, after every other job and, with Solid Queue, one at a time. To make those of PDFs uploaded before 0.13.0, enqueue it once without arguments (`Dam::PdfPreviewJob.perform_later`).

Photoshop, Illustrator and PDF files are drawn in a separate process with a time limit, memory limits and none of the app's environment, because libvips's loaders for them aren't meant for untrusted files; they stay blocked in the app itself (`Vips.block_untrusted`).

Pixelmator, Pages, Numbers and Keynote can also save a document as a folder that macOS shows as one file. Those can't be uploaded.

### Network drops

People can upload into a watched folder over the network, through a server your app runs (for example WebDAV) that writes each person's uploads to `<drop_root>/<folder id>/<user id>/`. The gem decides who may drop and imports the files; serving the protocol and signing people in is up to your app.

- A watched folder has `network_drops` (off by default), `drop_access` (`"writers"`: everyone who can upload, or `"groups"`: only members of `drop_group_ids`) and a `dav_slug`, made once from its name and kept when it is renamed (use it in the share's URL).
- `folder.drop_allowed?(user)` tells your server whether a user may drop into a folder: drops on, folder active, the user a `dam_writer?` who isn't disabled, and with `"groups"` a member of one of the groups. Viewers never can.
- `folder.drop_dir_for(user)` is the directory to serve that user. Each person only sees their own uploads.
- Scans read every user's drop directory recursively, credit each file to its uploader (or `import_user_for` if that account is gone or disabled) and always delete drops after import, whatever `watched_folder_keep_originals` says. Oversized drops are removed with a notification. Drops of an unsupported type, damaged ones, and Pages, Numbers, Keynote and Pixelmator documents that are folders are never imported in part or deleted: they move to a folder called `⚠️ Not imported` in their uploader's drop directory (`Dam::DropQuarantine`). `GET /quarantined_drops` lists them and `DELETE /quarantined_drops/:id` deletes one. Drops the library already has are removed too; `GET /duplicate_drops` tells the person who dropped them which asset has each, for 30 days or until they clear it with `DELETE /duplicate_drops?ids[]=`. Leftover clutter, empty files and empty folders are cleaned up after an hour.
- Record uploads and refused sign-ins with `Dam::WatchFolderNotification.create_file_dropped` and `create_drop_refused`, so they show in the folder's notifications.

## AI auto-tagging

New images are sent to a vision model, which suggests tags (preferring the tenant's existing tags). Tagging is off until a provider is configured. Configure it with environment variables:

| Provider | `DAM_AI_PROVIDER` | Gem to add | Key | Model (`DAM_AI_MODEL`) |
|---|---|---|---|---|
| OpenAI | `openai` | `ruby-openai` | `DAM_AI_API_KEY` or `OPENAI_API_KEY` | default `gpt-4o` (or `OPENAI_VISION_MODEL`) |
| Anthropic Claude | `anthropic` | `anthropic` | `DAM_AI_API_KEY` or `ANTHROPIC_API_KEY` | default `claude-opus-5-5`; `claude-haiku-5-5` costs much less for large libraries |
| OpenAI-compatible | `openai_compatible` | `ruby-openai` | optional | required, e.g. `llava` |

- `DAM_AI_BASE_URL` points at the server for `openai_compatible` (required, e.g. `http://ollama:11434/v1`), and can route the others through a proxy.
- When `DAM_AI_PROVIDER` is unset and `OPENAI_API_KEY` is set, OpenAI is used, as before 0.3.
- `DAM_AI_AUTO_TAG_ENABLED=false` turns tagging off; `DAM_AI_AUTO_TAG_MAX_TAGS` (default 10) caps tags per image.
- `Dam.ai_tagging_enabled?` and `Dam.face_detection_enabled?` tell your app whether to show the AI features.

The provider SDKs are not dependencies of this gem: add the gem for the provider you use. With Claude, replies are constrained to the tag JSON schema (structured outputs), and declined requests use the API's server-side fallback model.

To use another provider, set `config.ai_provider` to an object with the same method as `Dam::Ai::Providers::Base#analyze_image(prompt:, image_bytes:, mime:, schema:, max_tokens:)`, returning a `Dam::Ai::Providers::Base::Result`. Subclassing `Base` gives you the retries, request wrapper and usage event.

## Environment variables

| Variable | Purpose |
|---|---|
| `ACTIVE_STORAGE_HOST` | Host used in file URLs (default `http://localhost:8081`) |
| `DAM_MAX_FILE_SIZE_GB` | Upload size limit |
| `DAM_ASSET_LIST_CACHE_TTL_SECONDS` | Cache lifetime for asset list responses |
| `DAM_AI_PROVIDER`, `DAM_AI_MODEL`, `DAM_AI_API_KEY`, `DAM_AI_BASE_URL` | AI auto-tagging provider ([details](#ai-auto-tagging)) |
| `DAM_AI_AUTO_TAG_ENABLED`, `DAM_AI_AUTO_TAG_MAX_TAGS` | Turn auto-tagging off; tags per image |
| `OPENAI_API_KEY`, `OPENAI_VISION_MODEL`, `OPENAI_TEMPERATURE` | OpenAI fallbacks and sampling temperature |
| `ANTHROPIC_API_KEY` | Anthropic fallback key |
| `DAM_FACE_DETECTION_ENABLED`, `DAM_FACE_DETECTION_ENGINE` | Face detection (engine: `rekognition`) |
| `DAM_FACE_MATCH_THRESHOLD`, `DAM_FACE_SUGGEST_THRESHOLD` | Face recognition confidence thresholds |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`, `AWS_REKOGNITION_COLLECTION_ID` | AWS Rekognition |
| `ASSET_UPLOAD_VERBOSE_LOGGING` | Extra upload logging when `true` |

## Development

The specs run against `spec/dummy`, a minimal host app with its own `Tenant` and `User` models:

```bash
bundle install
bin/rails db:create db:schema:load   # RAILS_ENV=test; set DATABASE_URL if needed
bundle exec rspec
```

`spec/openapi` checks responses against the documented schemas. After changing the API or the version, run `bundle exec rake openapi` to regenerate `swagger/v1/openapi.yaml`.

`spec/live` calls the real AI APIs and is skipped unless `DAM_LIVE_AI=1` (with `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and/or `DAM_LIVE_OPENAI_COMPATIBLE_URL` set).

### Testing with S3 storage

Hosts with S3 storage (Cloudflare R2, AWS S3, Backblaze B2) take code paths that disk storage never reaches: 0.12.1 broke every upload on them while every spec passed. So the specs also run with files in a real bucket. With `STORAGE_PROVIDER=s3`, the dummy app uses an `s3` service (`spec/dummy/config/storage.yml`) and never loads Active Storage's disk service, just as on those hosts. CI runs them on [Garage](https://garagehq.deuxfleurs.fr/), and so can you (needs Docker):

```bash
bin/test-garage rspec              # the whole suite, files in Garage on 127.0.0.1:3911
bin/test-garage rspec spec/requests/uploads_spec.rb
bin/test-garage stop               # removes the container and its files
```

To run them against R2, set `STORAGE_PROVIDER=s3`, `S3_ENDPOINT`, `S3_REGION=auto`, `S3_BUCKET`, `S3_ACCESS_KEY_ID` and `S3_SECRET_ACCESS_KEY`. Use a bucket only for tests: its name must contain `test`, because the run deletes the objects it wrote.

When writing specs, go through `ActiveStorage::Blob.service` (`upload`, `download`, `delete`) rather than disk paths, so they run on both kinds of storage. Tag an example `:disk_storage` if only disk storage can do it, or `:s3_storage` if it needs a bucket; `spec/support/s3_storage.rb` skips each kind in the other run.
