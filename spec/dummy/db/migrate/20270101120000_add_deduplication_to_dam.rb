# As in CHANGELOG 0.15.0 "Upgrading".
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
