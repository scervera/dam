module Dam
  # Remakes the thumbnails and previews of existing images, which before 0.12.3 declared the
  # original's resolution and carried its metadata. Without an asset id, it enqueues itself once
  # for every image that has a thumbnail or preview.
  class RemakeImageDerivativesJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    # After the jobs of new uploads (lower numbers run first).
    queue_with_priority 50

    def self.candidate_ids
      Dam::Asset
        .joins(file_attachment: :blob)
        .where("active_storage_blobs.content_type LIKE 'image/%'")
        .where(id: ActiveStorage::Attachment.where(record_type: "Dam::Asset", name: %w[thumbnail preview]).select(:record_id))
        .pluck(:id)
    end

    def perform(asset_id = nil)
      return self.class.candidate_ids.each { |id| self.class.perform_later(id) } if asset_id.nil?

      asset = Dam::Asset.find_by(id: asset_id)
      return unless asset

      # Tenant context, so new derivative blobs get tenant-prefixed keys.
      Dam.current_tenant = asset.tenant
      asset.regenerate_image_derivatives!
    ensure
      Dam.current_tenant = nil
    end
  end
end
