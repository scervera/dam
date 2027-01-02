module Dam
  # Reads a new version's details and makes its thumbnail and preview. Tags and faces stay as
  # they are, so unlike for a new asset, no AI tagging or face detection follows.
  class NewVersionJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    def perform(asset_id, number)
      asset = Dam::Asset.find_by(id: asset_id)
      return unless asset && asset.current_version == number

      # Tenant context, so the new blobs get tenant-prefixed keys.
      Dam.current_tenant = asset.tenant
      asset.read_image_details
      return if asset.thumbnail.attached? && asset.preview.attached? # A restored version brings its own.

      asset.pdf? ? asset.enqueue_pdf_preview : asset.generate_thumbnail
    ensure
      Dam.current_tenant = nil
    end
  end
end
