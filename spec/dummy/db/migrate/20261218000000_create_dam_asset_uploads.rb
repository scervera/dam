# As in CHANGELOG 0.11.0 "Upgrading".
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
