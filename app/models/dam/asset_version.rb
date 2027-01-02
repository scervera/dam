module Dam
  # One version of a document (see Dam::DocumentVersions). The latest version's file, thumbnail
  # and preview are the asset's own; they move here when the next version arrives. A document
  # that was never changed has no rows and is at version 1.
  class AssetVersion < ApplicationRecord
    belongs_to :tenant, class_name: Dam.tenant_class_name
    belongs_to :asset, class_name: "Dam::Asset", inverse_of: :versions
    # Who added it; gone when their account is.
    belongs_to :user, class_name: Dam.user_class_name, optional: true

    # Deleting a version leaves its file in storage while another version uses it: Active
    # Storage never removes a file that is still attached somewhere.
    has_one_attached :file
    has_one_attached :thumbnail
    has_one_attached :preview

    validates :number, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :asset_id }
    validates :note, length: { maximum: 2000 }

    def current? = number == asset.current_version

    # Where its files are.
    def holder = current? ? asset : self

    # "Brochure (v2).indd" for an older version, so it isn't mistaken for the latest.
    def download_filename
      name = asset.download_filename
      return name if current?

      extension = File.extname(name)
      "#{File.basename(name, extension)} (v#{number})#{extension}"
    end

    def as_api_json
      {
        number: number, current: current?, created_at: created_at,
        user: user && Dam.config.serialize_user.call(user),
        note: note, restored_from: restored_from, filename: filename, content_type: content_type,
        byte_size: byte_size, checksum: checksum,
        thumbnail_url: (Dam::AssetUrls.blob_url(holder.thumbnail) if holder.thumbnail.attached?),
        preview_url: (Dam::AssetUrls.blob_url(holder.preview) if holder.preview.attached?)
      }
    end
  end
end
