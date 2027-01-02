# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2027_01_02_120000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index [ "blob_id" ], name: "index_active_storage_attachments_on_blob_id"
    t.index [ "record_type", "record_id", "name", "blob_id" ], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index [ "key" ], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index [ "blob_id", "variation_digest" ], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "dam_asset_tags", force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.datetime "created_at", null: false
    t.bigint "tag_id", null: false
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id", "tag_id" ], name: "index_dam_asset_tags_on_asset_id_and_tag_id"
    t.index [ "asset_id" ], name: "index_dam_asset_tags_on_asset_id"
    t.index [ "tag_id" ], name: "index_dam_asset_tags_on_tag_id"
    t.index [ "tenant_id", "asset_id" ], name: "index_dam_asset_tags_on_tenant_id_and_asset_id"
    t.index [ "tenant_id", "tag_id" ], name: "index_dam_asset_tags_on_tenant_id_and_tag_id"
    t.index [ "tenant_id" ], name: "index_dam_asset_tags_on_tenant_id"
  end

  create_table "dam_asset_uploads", force: :cascade do |t|
    t.bigint "tenant_id", null: false
    t.bigint "user_id", null: false
    t.string "client_id"
    t.string "filename", null: false
    t.bigint "byte_size", null: false
    t.string "content_type"
    t.string "name"
    t.text "description"
    t.string "tag_names", default: [], null: false, array: true
    t.integer "image_width"
    t.integer "image_height"
    t.bigint "collection_id"
    t.bigint "drop_zone_id"
    t.string "destination", default: "server", null: false
    t.string "status", default: "receiving", null: false
    t.string "error"
    t.bigint "asset_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "storage_key"
    t.string "multipart_upload_id"
    t.jsonb "parts"
    t.boolean "duplicate", default: false, null: false
    t.boolean "check_in", default: false, null: false
    t.bigint "check_in_asset_id"
    t.integer "base_version"
    t.text "note"
    t.integer "version"
    t.string "error_code"
    t.index [ "asset_id" ], name: "index_dam_asset_uploads_on_asset_id"
    t.index [ "status", "updated_at" ], name: "index_dam_asset_uploads_on_status_and_updated_at"
    t.index [ "tenant_id" ], name: "index_dam_asset_uploads_on_tenant_id"
    t.index [ "user_id", "client_id" ], name: "index_dam_asset_uploads_on_user_id_and_client_id", unique: true
  end

  create_table "dam_asset_versions", force: :cascade do |t|
    t.bigint "tenant_id", null: false
    t.bigint "asset_id", null: false
    t.bigint "user_id"
    t.integer "number", null: false
    t.text "note"
    t.integer "restored_from"
    t.string "filename"
    t.string "content_type"
    t.bigint "byte_size"
    t.string "checksum"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id", "number" ], name: "index_dam_asset_versions_on_asset_id_and_number", unique: true
    t.index [ "tenant_id", "byte_size", "checksum" ], name: "index_dam_asset_versions_on_tenant_id_and_file"
    t.index [ "user_id" ], name: "index_dam_asset_versions_on_user_id"
  end

  create_table "dam_assets", force: :cascade do |t|
    t.datetime "ai_auto_tagged_at"
    t.string "ai_tagging_error"
    t.boolean "auto_imported", default: false
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.string "derivative_kind", default: "original", null: false
    t.text "description"
    t.jsonb "edit_recipe", default: {}, null: false
    t.text "exif_data"
    t.integer "image_height"
    t.integer "image_width"
    t.bigint "import_scan_id"
    t.string "lineage_id"
    t.string "name"
    t.string "original_path"
    t.bigint "parent_asset_id"
    t.datetime "purge_after"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.integer "video_height"
    t.integer "video_width"
    t.integer "visibility_level", default: 0, null: false
    t.bigint "watched_folder_id"
    t.string "file_checksum"
    t.bigint "file_byte_size"
    t.integer "current_version", default: 1, null: false
    t.bigint "checked_out_by_id"
    t.datetime "checked_out_at"
    t.integer "checked_out_version"
    t.index [ "auto_imported" ], name: "index_dam_assets_on_auto_imported"
    t.index [ "checked_out_by_id" ], name: "index_dam_assets_on_checked_out_by_id"
    t.index [ "deleted_at" ], name: "index_dam_assets_on_deleted_at"
    t.index [ "import_scan_id" ], name: "index_dam_assets_on_import_scan_id"
    t.index [ "original_path" ], name: "index_dam_assets_on_original_path"
    t.index [ "parent_asset_id" ], name: "index_dam_assets_on_parent_asset_id"
    t.index [ "purge_after" ], name: "index_dam_assets_on_purge_after"
    t.index [ "tenant_id", "created_at" ], name: "index_dam_assets_on_tenant_id_and_created_at"
    t.index [ "tenant_id", "deleted_at", "created_at" ], name: "index_dam_assets_on_tenant_id_and_deleted_at_and_created_at"
    t.index [ "tenant_id", "file_byte_size", "file_checksum" ], name: "index_dam_assets_on_tenant_id_and_file"
    t.index [ "tenant_id", "lineage_id" ], name: "index_dam_assets_on_tenant_id_and_lineage_id"
    t.index [ "tenant_id", "updated_at", "id" ], name: "index_dam_assets_on_tenant_id_and_updated_at_and_id"
    t.index [ "tenant_id" ], name: "index_dam_assets_on_tenant_id"
    t.index [ "user_id" ], name: "index_dam_assets_on_user_id"
    t.index [ "visibility_level" ], name: "index_dam_assets_on_visibility_level"
    t.index [ "watched_folder_id" ], name: "index_dam_assets_on_watched_folder_id"
  end

  create_table "dam_collection_assets", force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.bigint "collection_id", null: false
    t.datetime "created_at", null: false
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id" ], name: "index_dam_collection_assets_on_asset_id"
    t.index [ "collection_id" ], name: "index_dam_collection_assets_on_collection_id"
    t.index [ "tenant_id" ], name: "index_dam_collection_assets_on_tenant_id"
  end

  create_table "dam_collections", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_public"
    t.string "name"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index [ "tenant_id" ], name: "index_dam_collections_on_tenant_id"
    t.index [ "user_id" ], name: "index_dam_collections_on_user_id"
  end

  create_table "dam_drop_zone_files", force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.datetime "created_at", null: false
    t.bigint "drop_zone_id", null: false
    t.text "metadata"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.datetime "uploaded_at", null: false
    t.bigint "uploaded_by_id", null: false
    t.index [ "asset_id" ], name: "index_dam_drop_zone_files_on_asset_id"
    t.index [ "drop_zone_id" ], name: "index_dam_drop_zone_files_on_drop_zone_id"
    t.index [ "tenant_id" ], name: "index_dam_drop_zone_files_on_tenant_id"
    t.index [ "uploaded_at" ], name: "index_dam_drop_zone_files_on_uploaded_at"
    t.index [ "uploaded_by_id" ], name: "index_dam_drop_zone_files_on_uploaded_by_id"
  end

  create_table "dam_drop_zone_subscriptions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "drop_zone_id", null: false
    t.text "notification_preferences"
    t.datetime "subscribed_at", null: false
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index [ "drop_zone_id", "user_id" ], name: "index_dam_drop_zone_subscriptions_on_drop_zone_id_and_user_id", unique: true
    t.index [ "drop_zone_id" ], name: "index_dam_drop_zone_subscriptions_on_drop_zone_id"
    t.index [ "tenant_id" ], name: "index_dam_drop_zone_subscriptions_on_tenant_id"
    t.index [ "user_id" ], name: "index_dam_drop_zone_subscriptions_on_user_id"
  end

  create_table "dam_drop_zones", force: :cascade do |t|
    t.text "accepted_file_types"
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_active", default: true, null: false
    t.string "name", null: false
    t.bigint "owner_id", null: false
    t.text "preset_tags"
    t.text "settings"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "is_active" ], name: "index_dam_drop_zones_on_is_active"
    t.index [ "owner_id" ], name: "index_dam_drop_zones_on_owner_id"
    t.index [ "tenant_id" ], name: "index_dam_drop_zones_on_tenant_id"
  end

  create_table "dam_duplicate_drops", force: :cascade do |t|
    t.bigint "tenant_id", null: false
    t.bigint "user_id", null: false
    t.bigint "asset_id", null: false
    t.string "name", null: false
    t.datetime "dropped_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id" ], name: "index_dam_duplicate_drops_on_asset_id"
    t.index [ "tenant_id" ], name: "index_dam_duplicate_drops_on_tenant_id"
    t.index [ "user_id", "asset_id", "name" ], name: "index_dam_duplicate_drops_on_user_id_and_asset_id_and_name", unique: true
  end

  create_table "dam_face_detections", force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.jsonb "bounding_box", default: {}, null: false
    t.float "confidence"
    t.datetime "created_at", null: false
    t.datetime "detected_at"
    t.binary "embedding"
    t.string "face_engine_id"
    t.bigint "person_id"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id" ], name: "index_dam_face_detections_on_asset_id"
    t.index [ "face_engine_id" ], name: "index_dam_face_detections_on_face_engine_id"
    t.index [ "person_id" ], name: "index_dam_face_detections_on_person_id"
    t.index [ "tenant_id" ], name: "index_dam_face_detections_on_tenant_id"
  end

  create_table "dam_face_people", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "face_count", default: 0, null: false
    t.string "name", null: false
    t.bigint "tenant_id", null: false
    t.bigint "thumbnail_asset_id"
    t.datetime "updated_at", null: false
    t.index [ "name" ], name: "index_dam_face_people_on_name"
    t.index [ "tenant_id", "name" ], name: "index_dam_face_people_on_tenant_id_and_name", unique: true
    t.index [ "tenant_id" ], name: "index_dam_face_people_on_tenant_id"
    t.index [ "thumbnail_asset_id" ], name: "index_dam_face_people_on_thumbnail_asset_id"
  end

  create_table "dam_folder_scans", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.text "error_details"
    t.integer "errors_count", default: 0
    t.integer "files_found", default: 0
    t.integer "files_processed", default: 0
    t.integer "files_skipped", default: 0
    t.datetime "started_at", null: false
    t.string "status", default: "running"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "watched_folder_id", null: false
    t.index [ "started_at" ], name: "index_dam_folder_scans_on_started_at"
    t.index [ "status" ], name: "index_dam_folder_scans_on_status"
    t.index [ "tenant_id" ], name: "index_dam_folder_scans_on_tenant_id"
    t.index [ "watched_folder_id" ], name: "index_dam_folder_scans_on_watched_folder_id"
  end

  create_table "dam_group_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "group_id", null: false
    t.string "role", default: "member"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index [ "group_id", "user_id" ], name: "index_dam_group_memberships_on_group_id_and_user_id", unique: true
    t.index [ "group_id" ], name: "index_dam_group_memberships_on_group_id"
    t.index [ "tenant_id" ], name: "index_dam_group_memberships_on_tenant_id"
    t.index [ "user_id" ], name: "index_dam_group_memberships_on_user_id"
  end

  create_table "dam_groups", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.bigint "owner_id", null: false
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index "tenant_id, lower((name)::text)", name: "index_dam_groups_on_tenant_id_and_lower_name", unique: true
    t.index [ "name" ], name: "index_dam_groups_on_name"
    t.index [ "owner_id" ], name: "index_dam_groups_on_owner_id"
    t.index [ "tenant_id" ], name: "index_dam_groups_on_tenant_id"
  end

  create_table "dam_smart_folders", force: :cascade do |t|
    t.boolean "active", default: true
    t.string "color", default: "#A88BEA"
    t.datetime "created_at", null: false
    t.text "description"
    t.integer "group_id"
    t.string "match_logic", default: "any", null: false
    t.string "name", null: false
    t.boolean "pinned_to_sidebar", default: false
    t.text "shared_user_ids"
    t.integer "sort_order", default: 0
    t.text "tag_criteria", null: false
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "visibility_level", default: "personal", null: false
    t.index [ "group_id" ], name: "index_dam_smart_folders_on_group_id"
    t.index [ "name", "tenant_id" ], name: "index_dam_smart_folders_on_name_and_tenant_id", unique: true
    t.index [ "tenant_id" ], name: "index_dam_smart_folders_on_tenant_id"
    t.index [ "user_id", "active" ], name: "index_dam_smart_folders_on_user_id_and_active"
    t.index [ "user_id", "pinned_to_sidebar" ], name: "index_dam_smart_folders_on_user_id_and_pinned_to_sidebar"
    t.index [ "user_id", "sort_order" ], name: "index_dam_smart_folders_on_user_id_and_sort_order"
    t.index [ "user_id" ], name: "index_dam_smart_folders_on_user_id"
    t.index [ "visibility_level" ], name: "index_dam_smart_folders_on_visibility_level"
  end

  create_table "dam_tags", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name"
    t.bigint "tenant_id", null: false
    t.datetime "updated_at", null: false
    t.index "tenant_id, lower((name)::text)", name: "index_dam_tags_on_tenant_id_and_lower_name", unique: true
    t.index [ "tenant_id" ], name: "index_dam_tags_on_tenant_id"
  end

  create_table "dam_watch_folder_notifications", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "file_path"
    t.text "message", null: false
    t.json "metadata"
    t.string "status", default: "unread"
    t.bigint "tenant_id", null: false
    t.string "title", null: false
    t.string "type", null: false
    t.datetime "updated_at", null: false
    t.bigint "watched_folder_id", null: false
    t.index [ "created_at" ], name: "index_dam_watch_folder_notifications_on_created_at"
    t.index [ "tenant_id" ], name: "index_dam_watch_folder_notifications_on_tenant_id"
    t.index [ "watched_folder_id", "status" ], name: "idx_on_watched_folder_id_status_a9e0129e96"
    t.index [ "watched_folder_id" ], name: "index_dam_watch_folder_notifications_on_watched_folder_id"
  end

  create_table "dam_watched_folder_duplicates", force: :cascade do |t|
    t.bigint "watched_folder_id", null: false
    t.bigint "asset_id", null: false
    t.string "path", null: false
    t.bigint "byte_size", null: false
    t.datetime "modified_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "asset_id" ], name: "index_dam_watched_folder_duplicates_on_asset_id"
    t.index [ "watched_folder_id", "path" ], name: "index_dam_watched_folder_duplicates_on_folder_and_path", unique: true
  end

  create_table "dam_watched_folders", force: :cascade do |t|
    t.boolean "active", default: true
    t.text "auto_tags"
    t.datetime "created_at", null: false
    t.string "dav_slug"
    t.string "drop_access", default: "writers", null: false
    t.json "drop_group_ids", default: [], null: false
    t.datetime "last_scanned_at"
    t.bigint "max_file_size_bytes", default: 10737418240
    t.string "name", null: false
    t.boolean "network_drops", default: false, null: false
    t.datetime "next_scan_at"
    t.string "path", null: false
    t.string "scan_frequency_unit", null: false
    t.integer "scan_frequency_value", null: false
    t.bigint "tenant_id", null: false
    t.integer "total_errors", default: 0
    t.integer "total_files_found", default: 0
    t.integer "total_files_processed", default: 0
    t.datetime "updated_at", null: false
    t.index [ "active" ], name: "index_dam_watched_folders_on_active"
    t.index [ "next_scan_at" ], name: "index_dam_watched_folders_on_next_scan_at"
    t.index [ "tenant_id", "dav_slug" ], name: "index_dam_watched_folders_on_tenant_id_and_dav_slug", unique: true
    t.index [ "tenant_id", "path" ], name: "index_dam_watched_folders_on_tenant_id_and_path", unique: true
    t.index [ "tenant_id" ], name: "index_dam_watched_folders_on_tenant_id"
  end

  create_table "tenants", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "users", force: :cascade do |t|
    t.bigint "tenant_id", null: false
    t.string "email", null: false
    t.string "role", default: "writer", null: false
    t.string "api_token", null: false
    t.datetime "disabled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index [ "api_token" ], name: "index_users_on_api_token", unique: true
    t.index [ "tenant_id" ], name: "index_users_on_tenant_id"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "dam_asset_tags", "dam_assets", column: "asset_id"
  add_foreign_key "dam_asset_tags", "dam_tags", column: "tag_id"
  add_foreign_key "dam_asset_tags", "tenants"
  add_foreign_key "dam_asset_uploads", "dam_assets", column: "asset_id", on_delete: :nullify
  add_foreign_key "dam_asset_uploads", "dam_assets", column: "check_in_asset_id", on_delete: :nullify
  add_foreign_key "dam_asset_uploads", "tenants", on_delete: :cascade
  add_foreign_key "dam_asset_uploads", "users", on_delete: :cascade
  add_foreign_key "dam_asset_versions", "dam_assets", column: "asset_id"
  add_foreign_key "dam_asset_versions", "tenants"
  add_foreign_key "dam_asset_versions", "users", on_delete: :nullify
  add_foreign_key "dam_assets", "dam_assets", column: "parent_asset_id", on_delete: :nullify
  add_foreign_key "dam_assets", "dam_folder_scans", column: "import_scan_id"
  add_foreign_key "dam_assets", "dam_watched_folders", column: "watched_folder_id"
  add_foreign_key "dam_assets", "tenants"
  add_foreign_key "dam_assets", "users"
  add_foreign_key "dam_assets", "users", column: "checked_out_by_id", on_delete: :nullify
  add_foreign_key "dam_collection_assets", "dam_assets", column: "asset_id"
  add_foreign_key "dam_collection_assets", "dam_collections", column: "collection_id"
  add_foreign_key "dam_collection_assets", "tenants"
  add_foreign_key "dam_collections", "tenants"
  add_foreign_key "dam_collections", "users"
  add_foreign_key "dam_drop_zone_files", "dam_assets", column: "asset_id"
  add_foreign_key "dam_drop_zone_files", "dam_drop_zones", column: "drop_zone_id"
  add_foreign_key "dam_drop_zone_files", "tenants"
  add_foreign_key "dam_drop_zone_files", "users", column: "uploaded_by_id"
  add_foreign_key "dam_drop_zone_subscriptions", "dam_drop_zones", column: "drop_zone_id"
  add_foreign_key "dam_drop_zone_subscriptions", "tenants"
  add_foreign_key "dam_drop_zone_subscriptions", "users"
  add_foreign_key "dam_drop_zones", "tenants"
  add_foreign_key "dam_drop_zones", "users", column: "owner_id"
  add_foreign_key "dam_duplicate_drops", "dam_assets", column: "asset_id", on_delete: :cascade
  add_foreign_key "dam_duplicate_drops", "tenants", on_delete: :cascade
  add_foreign_key "dam_duplicate_drops", "users", on_delete: :cascade
  add_foreign_key "dam_face_detections", "dam_assets", column: "asset_id"
  add_foreign_key "dam_face_detections", "dam_face_people", column: "person_id"
  add_foreign_key "dam_face_detections", "tenants"
  add_foreign_key "dam_face_people", "dam_assets", column: "thumbnail_asset_id"
  add_foreign_key "dam_face_people", "tenants"
  add_foreign_key "dam_folder_scans", "dam_watched_folders", column: "watched_folder_id"
  add_foreign_key "dam_folder_scans", "tenants"
  add_foreign_key "dam_group_memberships", "dam_groups", column: "group_id"
  add_foreign_key "dam_group_memberships", "tenants"
  add_foreign_key "dam_group_memberships", "users"
  add_foreign_key "dam_groups", "tenants"
  add_foreign_key "dam_groups", "users", column: "owner_id"
  add_foreign_key "dam_smart_folders", "dam_groups", column: "group_id", on_delete: :nullify
  add_foreign_key "dam_smart_folders", "tenants"
  add_foreign_key "dam_smart_folders", "users"
  add_foreign_key "dam_tags", "tenants"
  add_foreign_key "dam_watch_folder_notifications", "dam_watched_folders", column: "watched_folder_id"
  add_foreign_key "dam_watch_folder_notifications", "tenants"
  add_foreign_key "dam_watched_folder_duplicates", "dam_assets", column: "asset_id", on_delete: :cascade
  add_foreign_key "dam_watched_folder_duplicates", "dam_watched_folders", column: "watched_folder_id", on_delete: :cascade
  add_foreign_key "dam_watched_folders", "tenants"
  add_foreign_key "users", "tenants"
end
