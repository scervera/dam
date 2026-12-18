# As in CHANGELOG 0.12.0 "Upgrading".
class AddBucketToDamAssetUploads < ActiveRecord::Migration[8.1]
  def change
    change_table :dam_asset_uploads, bulk: true do |t|
      t.string :storage_key
      t.string :multipart_upload_id
      t.jsonb :parts
    end
  end
end
