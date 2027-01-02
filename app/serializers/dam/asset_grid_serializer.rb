module Dam
  # Compact asset representation for list and grid views (index, search, recycle bin).
  class AssetGridSerializer
    include JSONAPI::Serializer
    include Dam::FlatSerialization
    include Dam::AssetExtensions

    set_type :asset

    attributes :id, :name, :file_size, :created_at, :updated_at, :deleted_at,
               :purge_after, :user_id, :exif_data, :image_width, :image_height

    # The asset this one is a version of (nil for an original), so clients can stack versions.
    attribute :parent_asset_id

    # Of the original file. The checksum is the base64 MD5 Active Storage keeps (nil if unknown).
    attribute(:checksum) { |asset| asset.file.blob&.checksum }
    attribute(:byte_size) { |asset| asset.file.blob&.byte_size }
    attribute(:file_url) { |asset| AssetUrls.file_url(asset) }
    attribute(:download_url) { |asset| AssetUrls.download_url(asset) }
    attribute(:thumbnail_url) { |asset| AssetUrls.thumbnail_url(asset) }
    attribute(:preview_url) { |asset| AssetUrls.preview_url(asset) }
    attribute(:poster_frame_url) { |asset| AssetUrls.poster_frame_url(asset) }
    attribute(:file_type) { |asset| AssetUrls.mime_type(asset) }
    attribute(:content_type) { |asset| AssetUrls.mime_type(asset) }
    # What a download should be called, and for a document the filename a new version must have.
    attribute(:download_filename) { |asset| asset.download_filename if asset.file.attached? }
    # Of documents and design files (see Dam::DocumentVersions); others stay at version 1.
    attribute(:versionable, &:versionable?)
    attribute(:version, &:current_version)
    attribute(:checked_out_by) { |asset| asset.checkout_json[:checked_out_by] }
    attribute(:checked_out_at) { |asset| asset.checkout_json[:checked_out_at] }
    attribute(:checked_out_version) { |asset| asset.checkout_json[:checked_out_version] }
    # Dimensions for the details panel (image / video resolution).
    attribute(:image_dimensions) { |asset| asset.respond_to?(:image_dimensions) ? asset.image_dimensions : nil }
    attribute(:video_dimensions) { |asset| AssetUrls.video_dimensions(asset) }
    attribute(:tags) { |asset| Dam::TagSerializer.flat(asset.tags.to_a) }
  end
end
