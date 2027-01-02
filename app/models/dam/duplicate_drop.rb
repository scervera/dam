module Dam
  # A network drop that wasn't imported because the library already had the file. Kept so the
  # person who dropped it, who can't see the folder's notifications, learns where it went. One
  # row per file name and asset, until they clear it, for at most KEPT.
  class DuplicateDrop < ApplicationRecord
    KEPT = 30.days

    belongs_to :tenant, class_name: Dam.tenant_class_name
    belongs_to :user, class_name: Dam.user_class_name
    belongs_to :asset, class_name: "Dam::Asset"

    # Not those whose asset has since gone to the recycle bin: there is nothing to open.
    scope :current, lambda {
      where(dropped_at: KEPT.ago..).where(asset_id: Dam::Asset.unscoped.where(deleted_at: nil).select(:id))
    }

    def self.remember!(user:, asset:, name:)
      where(user: user, dropped_at: ...KEPT.ago).delete_all
      upsert({ tenant_id: asset.tenant_id, user_id: user.id, asset_id: asset.id, name: name, dropped_at: Time.current },
             unique_by: %i[user_id asset_id name])
    end

    def as_api_json = { id: id, name: name, asset_id: asset_id, asset_name: asset.name, dropped_at: dropped_at }
  end
end
