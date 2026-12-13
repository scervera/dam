module Dam
  # Remakes the JPEG thumbnails and previews of images whose originals have an alpha channel, so
  # transparent areas stop showing black (dam 0.7.0). Without an asset id, it enqueues itself once
  # for every candidate: an image in a format that can carry alpha, with a JPEG thumbnail or none.
  # Opaque originals are left as they are.
  class TransparentDerivativesJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    def self.candidate_ids
      Dam::Asset
        .joins(file_attachment: :blob)
        .where(active_storage_blobs: { content_type: Dam::Asset::ALPHA_CAPABLE_CONTENT_TYPES })
        .where.not(id: Dam::Asset.joins(thumbnail_attachment: :blob)
                                 .where.not(active_storage_blobs: { content_type: "image/jpeg" }).select(:id))
        .pluck(:id)
    end

    def perform(asset_id = nil)
      return self.class.candidate_ids.each { |id| self.class.perform_later(id) } if asset_id.nil?

      asset = Dam::Asset.find_by(id: asset_id)
      return unless asset

      # Tenant context, so new derivative blobs get tenant-prefixed keys.
      Dam.current_tenant = asset.tenant
      asset.regenerate_transparent_derivatives!
    ensure
      Dam.current_tenant = nil
    end
  end
end
