# Changelog

## 0.17.0

### Added
- **Merging duplicates already in the library.** `GET /duplicates` lists the files the library has more than once, with the space the copies take, and `POST /duplicates/merge` merges one group or, a few at a time, all. Admins and owners only. See "Duplicates already in the library" in the README.
- `asset_merging.dam`, before a duplicate goes to the recycle bin: move your own references to the asset that is kept.

### Fixed
- A document that goes to the recycle bin at the same moment can't be checked out or given a restored version any more.

### Upgrading
There is no migration. If your app has tables that refer to assets, subscribe to `asset_merging.dam`.

## 0.16.0

### Added
- **Documents have versions.** Documents and design files (PDF, Office, iWork, InDesign, Illustrator, Photoshop and so on) can be checked out, edited and checked in as the next version. The asset stays the same one, with its tags, collections and links; its file is the latest version's, and older files are in the new `dam_asset_versions`. See "Document versions" in the README.
- `POST /assets/:id/check_out` and `/release`, `GET /assets/:id/versions`, `POST /assets/:id/versions/:number/restore` and `DELETE /assets/:id/versions/:number`. `GET /assets/:id/stream` and `/stream_url` take `?version=`.
- `POST /uploads` with `check_in_asset_id` (and optionally `note` and `base_version`) checks a file in. Uploads have `version` and `error_code`.
- Assets have `versionable`, `version`, `checked_out_by`, `checked_out_at` and `checked_out_version`, in lists too.
- `POST /uploads/same_names` lists the documents that have given filenames, so a client can ask whether a file is a new version before sending it.
- Assets have `download_filename`.
- A network drop becomes the next version when its uploader has the document with that filename checked out, with a new notification type, `document_checked_in`.
- `Dam::DocumentVersions`, for hosts that do the same in Ruby, and `Dam::AssetPolicy#check_out?`, `check_in?`, `release?` and `delete_version?`.

### Changed
- `DELETE /assets/:id` answers 409 (`code: "checked_out"`) while the document is checked out, for admins too: it has to be checked in or released first.
- `PATCH /assets/:id` no longer takes a new `file` for a document (422).
- An upload of a file that is an older version of a document ends with that document (`duplicate: true`, with the `version` that has it).
- A document whose name has lost its file's extension is downloaded with it.

### Upgrading
Add a migration, with your tenants and users tables if they have other names:

```ruby
class AddVersionsToDam < ActiveRecord::Migration[8.1]
  def change
    create_table :dam_asset_versions do |t|
      t.references :tenant, null: false, index: false, foreign_key: true
      t.references :asset, null: false, index: false, foreign_key: { to_table: :dam_assets }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.integer :number, null: false
      t.text :note
      t.integer :restored_from
      t.string :filename
      t.string :content_type
      t.bigint :byte_size
      t.string :checksum
      t.timestamps
      t.index [ :asset_id, :number ], unique: true
      t.index [ :tenant_id, :byte_size, :checksum ], name: "index_dam_asset_versions_on_tenant_id_and_file"
    end

    change_table :dam_assets do |t|
      t.integer :current_version, default: 1, null: false
      t.references :checked_out_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :checked_out_at
      t.integer :checked_out_version
    end

    change_table :dam_asset_uploads do |t|
      t.boolean :check_in, default: false, null: false
      t.references :check_in_asset, index: false, foreign_key: { to_table: :dam_assets, on_delete: :nullify }
      t.integer :base_version
      t.text :note
      t.integer :version
      t.string :error_code
    end
  end
end
```

## 0.15.0

### Added
- **Files are stored once.** A file whose checksum and size match one in the tenant's library isn't stored again, whatever its name: uploads in pieces, `POST /assets`, drop zones, watched folders and network drops end with the asset that already has it. That asset gets the new copy's tags, collection and drop zone, and comes out of the recycle bin if it was there. Image edits are exempt. See "Files the library already has" in the README.
- `POST /uploads/:id/checksum` finishes an upload before its bytes are sent, when the library has the file. The answer to `POST /uploads` says `checksum_wanted` when that's possible. Uploads have `duplicate`.
- `Dam::Deduplication.add(asset)`, for hosts that add files themselves.
- `dam_assets.file_checksum` and `file_byte_size`.

### Changed
- `POST /assets` answers 200 with the existing asset for a duplicate (201 for a new one), and both have `duplicate`. So do the files in the answer of `POST /drop_zones/:id/upload`, which now refuses a type before storing the file rather than after.
- In a watched folder, a file the library already has counts as skipped. It's removed like an imported one; where originals are kept, it's remembered in `dam_watched_folder_duplicates` and not read again until it changes. Removing one is announced by a new notification type, `duplicate_removed`, which names the asset that has the file.
- Whoever dropped such a file over the network finds it in `GET /duplicate_drops`, with the asset that has it, and `DELETE /duplicate_drops?ids[]=` clears it. Kept for 30 days in `dam_duplicate_drops`.

### Upgrading
Add a migration. It copies the checksums Active Storage already has; no stored file is read. Duplicates already in the library stay as they are.

```ruby
class AddDeduplicationToDam < ActiveRecord::Migration[8.1]
  def up
    change_table :dam_assets, bulk: true do |t|
      t.string :file_checksum
      t.bigint :file_byte_size
      t.index [ :tenant_id, :file_byte_size, :file_checksum ], name: "index_dam_assets_on_tenant_id_and_file"
    end
    Dam::Asset.reset_column_information
    Dam::Asset.copy_file_facts!

    add_column :dam_asset_uploads, :duplicate, :boolean, default: false, null: false

    create_table :dam_watched_folder_duplicates do |t|
      t.references :watched_folder, null: false, index: false, foreign_key: { to_table: :dam_watched_folders, on_delete: :cascade }
      t.references :asset, null: false, foreign_key: { to_table: :dam_assets, on_delete: :cascade }
      t.string :path, null: false
      t.bigint :byte_size, null: false
      t.datetime :modified_at, null: false
      t.timestamps
      t.index [ :watched_folder_id, :path ], unique: true, name: "index_dam_watched_folder_duplicates_on_folder_and_path"
    end

    create_table :dam_duplicate_drops do |t|
      t.references :tenant, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :asset, null: false, foreign_key: { to_table: :dam_assets, on_delete: :cascade }
      t.string :name, null: false
      t.datetime :dropped_at, null: false
      t.timestamps
      t.index [ :user_id, :asset_id, :name ], unique: true
    end
  end

  def down
    drop_table :dam_duplicate_drops
    drop_table :dam_watched_folder_duplicates
    remove_column :dam_asset_uploads, :duplicate
    change_table :dam_assets, bulk: true do |t|
      t.remove_index name: "index_dam_assets_on_tenant_id_and_file"
      t.remove :file_checksum, :file_byte_size
    end
  end
end
```

## 0.14.0

### Added
- `Dam::Asset.accepted_file_types`: the accepted types with their extensions, category (`file_type`) and whether they can be edited and watermarked, for an app to publish to clients that check files before sending them. See "Accepted types" in the README.

## 0.13.0

### Added
- **Design files**: Photoshop (`.psd`, `.psb`), Illustrator (`.ai`, `.ait`), InDesign (`.indd`, `.indt`, `.idml`), Pixelmator (`.pxd`, `.pxm`) and EPS. Photoshop files, and Illustrator files saved with PDF content (the default), get a thumbnail and preview drawn from their contents. InDesign, Pixelmator and EPS files get the preview saved inside them, when there is one; it can be small. See "Design files and documents" in the README.
- **Documents**: ePub, Pages, Numbers and Keynote files, and Office templates and slideshows (`.dotx`, `.xltx`, `.potx`, `.ppsx`). An ePub shows its cover, the others the preview saved inside them, if any; so do Word, Excel and PowerPoint files, though most have none.
- **Thumbnails and previews of PDFs**, from their first page. `Dam::PdfPreviewJob` makes them out of the way of other work: after every other job, one PDF at a time with Solid Queue, and drawing at the lowest CPU priority. `perform_later` with no arguments enqueues one job per PDF that has no thumbnail.
- **Quarantine for network drops** that can't be imported: a folder called `⚠️ Not imported` in the uploader's own drop directory. `GET /quarantined_drops` and `DELETE /quarantined_drops/:id` list and delete a user's own, or with `watched_folder_id` everyone's in a folder (admins and owners); watched folders have a `quarantined_count`. Notification type `drop_quarantined`.
- `Dam::DesignFile`, `Dam::Asset#design_file?`, `#pictured?` and `#editable_image?`.

### Changed
- Photoshop and Pixelmator files are images (`image/vnd.adobe.photoshop`, `image/x-pixelmator`): they appear in the image category and can be tagged by AI and searched for faces, from their preview. They can't be edited (`POST /assets/:id/derivatives`) or watermarked: both answer 422. Without a preview, their `thumbnail_url` and `preview_url` are null rather than the original, which browsers can't show.
- New dependency: `rubyzip`.
- Originals are copied from storage in chunks to make thumbnails, not read into memory whole.

### Fixed
- **Network drops took apart documents that are folders** (Pages, Numbers, Keynote, Pixelmator): their pictures were imported one by one and the rest was deleted. They now go to quarantine whole. Dropped files of an unsupported type, which were deleted, and damaged ones, which were tried again at every scan, go there too.
- **Drop zones refused PDFs** even when they take documents.
- **Word, Excel and PowerPoint files saved with a password were refused**, and so were `.doc` files whose contents Marcel can't tell.

### Upgrading
Photoshop files need a libvips with ImageMagick, and Illustrator files and PDFs one with Poppler or PDFium (Debian's `libvips42` and Homebrew's `vips` have them). Without them these files are accepted, and have no preview, or only the small one saved inside. Enqueue `Dam::PdfPreviewJob` once (for example from a migration) for the PDFs already in the library.

## 0.12.3

### Fixed
- **Thumbnails and previews no longer declare the original's resolution.** A photo that said 0.024 dpi gave a 200px thumbnail that macOS drew as 600,000 points wide, enough to run an app out of memory. They are now always 72 dpi.
- **Thumbnails and previews no longer carry the original's metadata**, which could include a GPS position. Only the colour profile is kept. The asset's `exif_data` is unchanged. Needs libvips 8.15 or later, as watermarks already do.

### Added
- `Dam::RemakeImageDerivativesJob` remakes the thumbnails and previews of existing images. `perform_later` with no arguments enqueues one job per image, at a low priority so new uploads go first.
- `Dam::Asset#regenerate_image_derivatives!`.

### Upgrading
Enqueue `Dam::RemakeImageDerivativesJob` once (for example from a migration): existing thumbnails and previews keep the old resolution and metadata until they are remade.

## 0.12.2

### Fixed
- **Uploads with S3 storage.** `POST /uploads` answered 500 (`NameError: uninitialized constant ActiveStorage::Service::DiskService`) whenever storage was S3 and the file went to the server rather than straight to the bucket: the free-space check from 0.12.1 named `DiskService`, which Active Storage loads only when storage.yml uses it. Streaming links made the same check. Both now use `Dam::AssetUrls.disk?`.

## 0.12.1

### Fixed
- **Tags on drop zone uploads.** Announcing an upload to a drop zone with `tag_names` now needs the right to tag, as it does elsewhere. Before, anyone who could send to a drop zone could create tags. The drop zone's own tags are still added.
- **Room for every upload under way.** `POST /uploads` now counts the bytes that other unfinished uploads to the server have still to send, so several large uploads at once can no longer fill the disk between them.

### Changed
- Allows `image_processing` 2.x.

## 0.12.0

### Added
- **Uploads straight to the bucket.** With S3 storage and `Dam.config.upload_to_bucket` on, `POST /uploads` answers `destination: "bucket"`: the sender PUTs parts of `piece_size` (16 MB) to signed links from the new `POST /uploads/:id/part_url`, and finishes with `{ parts: [{ part_number, etag }] }`. The bytes never pass through the app, and the asset uses the object in place after the job checks its size and contents and computes its checksum. Announcing the same `client_id` again lists the `parts` already in the bucket. Cancelled and abandoned uploads abort their multipart upload. See "Straight to the bucket" in the README.
  - `Dam.config.upload_to_bucket` (default off) and `upload_bucket_endpoint`.
  - `Dam::Bucket`.

### Upgrading
Add a migration:

```ruby
class AddBucketToDamAssetUploads < ActiveRecord::Migration[8.1]
  def change
    change_table :dam_asset_uploads, bulk: true do |t|
      t.string :storage_key
      t.string :multipart_upload_id
      t.jsonb :parts
    end
  end
end
```

Turn `upload_to_bucket` on only after the bucket's CORS rule allows `PUT` from your app's address and exposes `ETag`.

## 0.11.0

### Added
- **Uploads in pieces**, so no request is larger than 50 MB (Cloudflare's proxy refuses requests over 100 MB on its Free and Pro plans) and an interrupted upload goes on where it stopped: `POST /uploads`, `PUT /uploads/:id/piece?offset=N`, `POST /uploads/:id/finish`, `GET /uploads/:id` and `DELETE /uploads/:id`. They take the same details as `POST /assets`, and a `collection_id` or `drop_zone_id`. See "Uploads in pieces" in the README.
  - `Dam::AssetUpload` (table `dam_asset_uploads`), `Dam::PieceFile`, `Dam::AssetUploadJob` and `Dam::AssetUploadHousekeepingJob`.
  - `Dam.config.upload_root` and `upload_reserve_bytes`.
- `Dam::FileContents`: whether a file's contents agree with its type.

### Changed
- **A new photo, video or audio file must be one by its contents.** Active Storage trusted the name when it couldn't recognise the contents, so random bytes named `photo.jpg` became an image. Such a file is now refused with "The file's contents don't match its type. It may be damaged." This applies to every new asset: `POST /assets`, drop zone uploads, watched folder imports and uploads in pieces. A file of the right kind under another type's name (a PNG named `.jpg`) is still accepted, and formats Marcel can't recognise by their contents (Fuji RAF, Panasonic RW2, raw AAC) still go by their name.

### Upgrading
Add a migration:

```ruby
class CreateDamAssetUploads < ActiveRecord::Migration[8.1]
  def change
    create_table :dam_asset_uploads do |t|
      t.references :tenant, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :client_id
      t.string :filename, null: false
      t.bigint :byte_size, null: false
      t.string :content_type
      t.string :name
      t.text :description
      t.string :tag_names, array: true, null: false, default: []
      t.integer :image_width
      t.integer :image_height
      t.bigint :collection_id
      t.bigint :drop_zone_id
      t.string :destination, null: false, default: "server"
      t.string :status, null: false, default: "receiving"
      t.string :error
      t.references :asset, foreign_key: { to_table: :dam_assets, on_delete: :nullify }
      t.timestamps
      t.index %i[user_id client_id], unique: true
      t.index %i[status updated_at]
    end
  end
end
```

Change `tenants` and `users` in the foreign keys if your tables are named differently. Then schedule `Dam::AssetUploadHousekeepingJob` daily, set `upload_root` to storage your web and job processes share, and add `has_many :asset_uploads, class_name: "Dam::AssetUpload", dependent: :destroy` to your user model.

## 0.10.3

### Fixed
- **`date_taken` of JPEG photos** is when the photo was taken (EXIF `DateTimeOriginal`). Before, it was when the file was last changed (`DateTime`), so an edited photo showed the day it was edited. Without a `DateTimeOriginal`, it is the date digitized, and only then the date changed.
- A JPEG with an invalid time zone in its EXIF data (some cameras write blanks) no longer loses all its EXIF data.

### Changed
- `rails dam:exif:repair` (`Dam::ExifRepair`) replaces `rails dam:heic:repair` (`Dam::HeicRepair`) from 0.10.2. It also corrects `date_taken` of JPEG photos that are already stored.

### Upgrading
Run `rails dam:exif:repair DRY_RUN=1` to see the changes, then `rails dam:exif:repair`. It reads every HEIC and JPEG photo that has EXIF data from storage, so allow time for a large library. It changes only positions and dates, skips files it can't read and can be run again, also after the earlier repairs. Each repaired asset is announced with `asset_updated.dam`; run the task with the same gems loaded as your app, so that subscribers such as a change feed hear about it.

## 0.10.2

### Fixed
- **Dates of HEIC photos** (`date_taken` and `date_digitized` in `exif_data`) keep the photo's own time zone, as for JPEGs. Before, a photo taken at 10:26 +01:00 was stored as 10:26 in the server's zone. A photo that doesn't record its time zone still gets the server's.

### Changed
- `rails dam:heic:repair` (`Dam::HeicRepair`) replaces `rails dam:gps:repair` (`Dam::GpsRepair`) from 0.10.1. It corrects both the positions and the dates of HEIC photos that are already stored.

### Upgrading
Run `rails dam:heic:repair DRY_RUN=1` to see the changes, then `rails dam:heic:repair`. It reads each HEIC photo from storage, changes only its position and dates, skips files it can't read and can be run again, also after `dam:gps:repair`. Each repaired asset is announced with `asset_updated.dam`; run the task with the same gems loaded as your app, so that subscribers such as a change feed hear about it.

## 0.10.1

### Fixed
- **GPS positions of HEIC photos** (`exif_data`). They were stored as whole degrees without the south/west sign, so a photo from Florida (26.056197, -80.211114) was stored as 26.0, 80.0. They are now signed decimal degrees, as for JPEGs. `gps_altitude` is negative below sea level and no longer rounded. A position that can't be read is left out.

### Added
- `rails dam:gps:repair` (`Dam::GpsRepair`) corrects HEIC photos that are already stored.

### Upgrading
Run `rails dam:gps:repair DRY_RUN=1` to see the changes, then `rails dam:gps:repair`. It reads each HEIC photo that has a position from storage, changes only the GPS keys, skips files it can't read and can be run again. Each repaired asset is announced with `asset_updated.dam`; run the task with the same gems loaded as your app, so that subscribers such as a change feed hear about it.

## 0.10.0

### Added
- `Dam::AssetGridSerializer` (asset lists, search, the recycle bin, and hosts' feeds built on it) includes `parent_asset_id`: the id of the asset this one is a version of (an integer), or `null` for an original. Clients can use it to stack versions.

### Changed
- **Destroying an asset now updates its versions through Active Record**, so each version's `updated_at` moves and `asset_updated.dam` is announced for it. Before, `dependent: :nullify` cleared their `parent_asset_id` without callbacks, and change feeds never heard about it.

## 0.9.0

### Added
- **Network drops into watched folders.** People upload into a watched folder over the network, through a server the host runs (for example WebDAV), and each file is imported as the person who dropped it. See "Network drops" in the README.
  - New watched folder attributes: `network_drops` (default `false`), `drop_access` (`"writers"` or `"groups"`), `drop_group_ids` and `dav_slug` (made from the name on create, unique per tenant, never changed). The watched folder JSON also has `dav_url`. `network_drops`, `drop_access` and `drop_group_ids` are accepted in `watched_folder` params.
  - `Dam::WatchedFolder#drop_allowed?(user)`, `#drop_dir`, `#drop_dir_for(user)`, `#dav_url` and `.assign_missing_dav_slugs!`.
  - `Dam.config.drop_root`, `network_drops_unavailable_reason` and `dav_url_for`. Turning `network_drops` on is refused (422 with the reason) without a `drop_root`, or while `network_drops_unavailable_reason` returns one.
  - Notification types `file_dropped` and `drop_refused` (`Dam::WatchFolderNotification.create_file_dropped` and `.create_drop_refused`). `file_imported` notifications of drops carry `metadata.dropped_by`.
- `Dam.config.watched_file_settle_seconds` (default 10).

### Changed
- **Scans leave files that may still be arriving for a later scan**: a file modified less than `watched_file_settle_seconds` ago isn't imported yet. Set it to `0` for the old behaviour.
- **Scans ignore system clutter**: dot-files (`.DS_Store`, `._*`), `Thumbs.db`, `desktop.ini` and `~$*` files are no longer counted or imported.

### Upgrading
Add a migration:

```ruby
class AddNetworkDropsToDamWatchedFolders < ActiveRecord::Migration[8.1]
  def up
    change_table :dam_watched_folders, bulk: true do |t|
      t.boolean :network_drops, default: false, null: false
      t.string :drop_access, default: "writers", null: false
      t.json :drop_group_ids, default: [], null: false
      t.string :dav_slug
    end
    add_index :dam_watched_folders, %i[tenant_id dav_slug], unique: true
    Dam::WatchedFolder.reset_column_information
    Dam::WatchedFolder.assign_missing_dav_slugs!
  end

  def down
    remove_index :dam_watched_folders, %i[tenant_id dav_slug]
    change_table :dam_watched_folders, bulk: true do |t|
      t.remove :network_drops, :drop_access, :drop_group_ids, :dav_slug
    end
  end
end
```

Deleting a watched folder leaves its drop directory (`<drop_root>/<id>`); remove it yourself if anything was still waiting there.

## 0.8.0

### Added
- `GET /assets/:id/watermarked` sends a copy of an image with the tenant's watermark (for example its logo) stamped on it, as an attachment. Nothing is stored. 404 when the tenant has no watermark, 422 for files that aren't images or a watermark that can't be read.
- `Dam.config.watermark_for`, `->(tenant) { Hash or nil }`: the watermark's image bytes, `opacity`, `scale` (width as a fraction of the image width) and `position` (one of nine). Default: `nil`, no watermark. Watermarked copies leave out the image's EXIF, XMP and IPTC metadata (GPS location, camera...), keeping only the colour profile, unless the hash sets `keep_metadata: true`.
- `Dam::ApplyWatermark`, which does the stamping, with `.box` and `.placement` for previews that must match it.

## 0.7.0

### Removed
- **Groups no longer have an `active` flag.** It only hid a group from `GET /groups`. A group that was off still shared its smart folders with every member, and nobody could find it to turn it back on. `GET /groups` lists every group in the tenant, `active` is gone from the group JSON, the `Dam::Group.active` scope is gone, and `active` is no longer accepted in `group` params (it is ignored).

### Fixed
- **Thumbnails and previews of transparent images keep their transparency.** Both were JPEG, which has no alpha channel, so every transparent area of a PNG, GIF, WebP, TIFF or HEIC turned black. Sources with an alpha channel now get WebP derivatives (`thumb_<name>.webp`, `preview_<name>.webp`, `image/webp`); sources without one keep JPEG. `thumbnail_url` and `preview_url` are unchanged: follow the content type. Video thumbnails stay JPEG.
- Face detection converts images that Rekognition can't read (WebP derivatives, HEIC or TIFF originals) to PNG before sending them.

### Changed
- **Deleting a group makes the smart folders shared with it personal** (`visibility_level: "personal"`, `group_id: nil`), in the same transaction, keeping their `shared_user_ids`. Before, they kept `visibility_level: "group"` with no group, so only their creators and shared users could see them, with nothing to say why. `DELETE /groups/:id` now answers 200 with `{ "unshared_smart_folders": <count> }` instead of 204. It is still admin only.
- **Group names are unique per tenant, ignoring case**, instead of per owner, so two admins can't both create a "Design" group. A clash answers 422 with `{ error: "Name has already been taken" }`. Names are stripped of surrounding spaces. New installs get a unique index on `(tenant_id, LOWER(name))`.

### Added
- `smart_folder_count` in the group JSON: how many smart folders deleting the group would make private.
- `Dam::Group#unshared_smart_folders_count`, set by `destroy`.
- `Dam::Group.rename_duplicate_names!` renames groups whose names clash within a tenant: the oldest keeps its name and the others become "Design (2)", "Design (3)", ...
- `Dam::TransparentDerivativesJob` remakes the JPEG derivatives of existing images whose originals have an alpha channel. `perform_later` with no arguments enqueues one job per candidate; `rails dam:derivatives:transparent` does the same. Opaque originals are left alone.
- `Dam::Asset#regenerate_transparent_derivatives!`.

### Upgrading
Add a migration:

```ruby
class RemoveActiveFromDamGroups < ActiveRecord::Migration[8.1]
  def up
    # Groups that were off are listed again once the column is gone, so they can be deleted.
    remove_column :dam_groups, :active
    Dam::Group.reset_column_information
    Dam::Group.rename_duplicate_names!
    add_index :dam_groups, "tenant_id, LOWER(name)", unique: true, name: "index_dam_groups_on_tenant_id_and_lower_name"
  end

  def down
    remove_index :dam_groups, name: "index_dam_groups_on_tenant_id_and_lower_name"
    add_column :dam_groups, :active, :boolean, default: true
    add_index :dam_groups, [ :owner_id, :active ]
  end
end
```

Clients that show or send `active`, or expect 204 from `DELETE /groups/:id`, need updating.

To remake the thumbnails and previews of transparent images uploaded before 0.7.0, run `rails dam:derivatives:transparent` or enqueue `Dam::TransparentDerivativesJob` (for example from a migration).

## 0.6.0

### Fixed
- Tag names are compared without regard to case. Adding "beach" to an asset (`POST /assets/:id/add_tag`, `POST /tags`, upload `asset[tag_names][]`, drop zone preset tags, watched folder auto-tags, AI auto-tagging) now reuses an existing "Beach" instead of creating a second tag. Before, `add_tag` and `POST /tags` lowercased the name and looked it up exactly, so they created duplicates of tags with capitals and could never add one to an asset.
- Smart folders match their tag names in any case, for their contents, `asset_count` and `matches_asset?`. So does the `GET /assets?tag=` filter, and `GET /tags/:name`.
- `POST /assets/:id/add_tag` answers 422 with the validation errors when the name isn't a valid tag name, instead of 200 with the asset unchanged.

### Changed
- A new tag keeps the spelling it was created with ("Summer Trip"), stripped of surrounding spaces. `add_tag`, `POST /tags` and uploads no longer lowercase it. Existing tags keep their names.
- Tag names are unique per tenant regardless of case: the validation is case-insensitive, and new installs get a unique index on `(tenant_id, LOWER(name))`.

### Added
- `Dam::Tag.find_named(name, tenant:)`, `Dam::Tag.find_or_create_named(name, tenant:)`, the `Dam::Tag.named(names)` scope and `Dam::Tag.lookup_key(name)`.
- `Dam::Tag.merge_case_duplicates!` merges tags that differ only by case into the one on the most assets (then the oldest). It moves their assets to it, touching each asset whose tags change, and renames them in smart folders.

### Upgrading
Add a migration that merges existing duplicates and replaces the tag index:

```ruby
class MakeDamTagNamesCaseInsensitive < ActiveRecord::Migration[8.1]
  def up
    Dam::Tag.reset_column_information
    Dam::Tag.merge_case_duplicates!
    remove_index :dam_tags, name: "index_dam_tags_on_tenant_id_and_name", if_exists: true
    add_index :dam_tags, "tenant_id, LOWER(name)", unique: true, name: "index_dam_tags_on_tenant_id_and_lower_name"
  end

  def down
    remove_index :dam_tags, name: "index_dam_tags_on_tenant_id_and_lower_name"
    add_index :dam_tags, [ :tenant_id, :name ], unique: true, name: "index_dam_tags_on_tenant_id_and_name"
  end
end
```

Without it, tags already duplicated by case keep working, but saving one fails validation until they are merged.

## 0.5.1

### Fixed
- A watched folder that couldn't be read (missing path, unplugged drive, offline share) or had never been scanned successfully was rescanned on every scheduler pass, every 30 seconds, with a new "Scan Failed" notification each time. Starting a scan now sets the next one a full interval later, whether the scan succeeds or fails.
- The scheduler could start a second scan of a folder while the first was still running when it took more than 30 seconds, because it scheduled the next scan from the previous scan's start time.
- `WatchedFolder#scan_now!` left the folder due immediately, so the scheduler started a duplicate scan right after it.
- A folder that keeps failing sends one "Scan Failed" notification when it starts failing, and another only after it has recovered and fails again.

### Added
- `WatchedFolder#scan_interval` and `#schedule_after_scan_start!`.

## 0.5.0

### Security
- `GET /assets/:id/stream` no longer accepts the user's login token in `?token=`. A login token in a URL leaks through proxy and CDN logs, browser history, `Referer` headers and shared links, and grants the whole API until it expires. **This breaks clients that build `/stream?token=` URLs**; see Upgrading.
- `/stream` responses send `Referrer-Policy: no-referrer` and `Cache-Control: private, no-store`, and no longer send `Access-Control-Allow-Origin: *`. The engine adds the `st` parameter to the app's `filter_parameters`.

### Added
- `GET /assets/:id/stream_url` (Authorization header) returns `{ url:, expires_at: }`: a short-lived URL for `<video>` and `<audio>` elements that streams only that asset. It is a presigned storage URL (`config.stream_url_ttl`, 15 minutes), or on the Disk service `/assets/:id/stream?st=<stream token>` (`config.stream_token_ttl`, 2 hours). 403/404 when the user can't download the asset.
- Stream tokens (`Dam::StreamToken`) are signed with `config.stream_token_secret` (default: derived from `secret_key_base`) and name the asset, tenant and user. `/stream` rejects them for any other asset or tenant, after they expire, and when `config.stream_token_user` no longer returns the user.
- Settings `stream_url_strategy`, `stream_url_ttl`, `stream_token_ttl`, `stream_token_secret`, `stream_token_user`, `stream_allowed_origins` and `accept_session_token_in_query`.

### Fixed
- `/stream` answered 500 instead of 403 when the policy denied the download.

### Upgrading
1. Point media elements at the URL from `GET /assets/:id/stream_url` instead of appending `?token=` to `download_url`. Fetch a new one when it expires.
2. Set `config.stream_token_user` to reject disabled or deleted users and users who left the tenant, e.g. `->(user_id, tenant) { tenant.users.active.find_by(id: user_id) }`. The default uses `find_tenant_user` and rejects users whose `disabled?` is true.
3. CORS is now opt-in. It is needed when a page on another origin reads the file with fetch/XHR (e.g. hls.js), or through a `<video>` or `<audio>` element that sets `crossOrigin` (e.g. to draw frames on a canvas). Before 0.5.0 these worked because `/stream` sent `Access-Control-Allow-Origin: *`; now they fail to load unless you:
   - list the origin in `config.stream_allowed_origins`, for signed stream URLs (`/stream?st=`);
   - add a CORS rule to the storage bucket, for presigned storage URLs: allow the origin for `GET` with the `Range` header, and expose `Content-Range`, `Content-Length` and `Accept-Ranges`.

   Elements without `crossOrigin` need neither.
4. To keep old clients working while you migrate, set `config.accept_session_token_in_query = true`. Each use logs a deprecation warning. Turn it off once clients are updated.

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
