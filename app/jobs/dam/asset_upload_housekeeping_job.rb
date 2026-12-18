module Dam
  # Removes uploads nobody finished, with their pieces, and old records of finished ones. The
  # host runs it once a day, e.g. as a Solid Queue recurring task.
  class AssetUploadHousekeepingJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    ABANDONED_AFTER = 3.days
    # Long enough for a sender to read the result after a break.
    FINISHED_KEPT = 7.days

    def perform
      Dam::AssetUpload.where(status: %w[receiving failed], updated_at: ..ABANDONED_AFTER.ago).find_each do |upload|
        # A piece that arrives touches the upload, but check the file too.
        last = upload.pieces.last_piece_at
        next if last && last > ABANDONED_AFTER.ago

        upload.destroy!
      end
      Dam::AssetUpload.done.where(updated_at: ..FINISHED_KEPT.ago).find_each(&:destroy!)
    end
  end
end
