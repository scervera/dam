module Dam
  # Makes the thumbnail and preview of a PDF from its first page, out of the way of other work:
  # after every other job (lower priorities run first), one PDF at a time where the queue can
  # limit that (Solid Queue), and with the drawing at the lowest CPU priority.
  #
  # Without an asset id, it enqueues itself once for every PDF that has no thumbnail, newest
  # first. PDFs that can't be drawn (protected by a password, damaged) stay without one.
  class PdfPreviewJob < ApplicationJob
    # New uploads go before the PDFs that were already in the library.
    NEW_UPLOAD_PRIORITY = 60
    BACKLOG_PRIORITY = 70

    queue_as { Dam.config.queue_name(:default) }
    queue_with_priority BACKLOG_PRIORITY

    # The duration is how long a job can keep its turn, including its wait for a free worker:
    # much shorter, and a busy queue would let several PDFs become ready together. A worker that
    # dies gives the turn back sooner; only a turn lost some other way (jobs deleted from the
    # queue by hand) holds up the others for this long.
    limits_concurrency key: "pdf_previews", to: 1, duration: 6.hours if respond_to?(:limits_concurrency)

    def self.candidate_ids
      Dam::Asset
        .joins(file_attachment: :blob)
        .where(active_storage_blobs: { content_type: Dam::DesignFile::PDF })
        .where.not(id: ActiveStorage::Attachment.where(record_type: "Dam::Asset", name: "thumbnail").select(:record_id))
        .order(id: :desc)
        .pluck(:id)
    end

    def perform(asset_id = nil)
      return self.class.candidate_ids.each { |id| self.class.perform_later(id) } if asset_id.nil?

      asset = Dam::Asset.find_by(id: asset_id)
      return unless asset&.pdf?
      return if asset.thumbnail.attached? && asset.preview.attached?

      # Tenant context, so the new blobs get tenant-prefixed keys.
      Dam.current_tenant = asset.tenant
      asset.generate_thumbnail(background: true)
    ensure
      Dam.current_tenant = nil
    end
  end
end
