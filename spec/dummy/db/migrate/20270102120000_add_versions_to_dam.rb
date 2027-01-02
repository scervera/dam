# As in CHANGELOG 0.16.0 "Upgrading".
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
