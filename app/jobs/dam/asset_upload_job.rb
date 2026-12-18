module Dam
  # Turns a finished upload (Dam::AssetUpload) into an asset, as POST /assets would: the
  # file's contents decide its type, the asset's validations apply, and the same work follows
  # (details, thumbnails, AI tagging). Runs in the background because putting a large file in
  # storage can take longer than a proxy waits for an answer (Cloudflare: 100 seconds).
  class AssetUploadJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    discard_on ActiveRecord::RecordNotFound

    def perform(upload_id)
      upload = Dam::AssetUpload.find(upload_id)
      return unless upload.finishing?
      return upload.fail!("The upload was lost. Send the file again.") unless upload.pieces.complete?

      Dam.current_tenant = upload.tenant
      Dam.current_user = upload.user
      add_to_library(upload)
    rescue StandardError => e
      raise if upload.nil?

      Rails.logger.error "Asset upload #{upload.id} failed: #{e.class}: #{e.message}"
      upload.fail!("The file couldn't be added. Try again.") if upload.reload.finishing?
    ensure
      Dam.current_tenant = nil
      Dam.current_user = nil
    end

    private

    def add_to_library(upload)
      drop_zone = upload.drop_zone_id && Dam::DropZone.where(tenant: upload.tenant).find_by(id: upload.drop_zone_id)
      return upload.fail!("The drop zone was deleted.") if upload.drop_zone_id && !drop_zone

      asset = Dam::Asset.new(tenant: upload.tenant, user: upload.user, name: upload.name.presence || upload.filename,
                             description: upload.description, image_width: upload.image_width, image_height: upload.image_height)
      asset.tag_names = upload.tag_names if upload.tag_names.any?
      upload.pieces.path.open("rb") do |io|
        asset.file.attach(io: io, filename: upload.filename, content_type: upload.content_type.presence)
        return upload.fail!(asset.errors.full_messages.to_sentence) unless asset.valid?
        if drop_zone && !drop_zone.accepts_file_type?(asset.file_type)
          return upload.fail!("This drop zone doesn't take #{asset.file_type} files.")
        end

        ActiveRecord::Base.transaction do
          asset.save!
          drop_zone&.drop_zone_files&.create!(asset: asset, uploaded_by: upload.user, uploaded_at: Time.current, tenant: upload.tenant,
                                              metadata: { original_filename: upload.filename, content_type: asset.file.content_type,
                                                          file_size: upload.byte_size })
        end
      end

      add_to_collection(upload, asset)
      upload.update!(status: "done", asset: asset, error: nil)
      upload.pieces.delete
    end

    # The collection may have been deleted meanwhile: the asset is in the library all the same.
    def add_to_collection(upload, asset)
      return unless upload.collection_id

      Dam::Collection.where(tenant: upload.tenant, user: upload.user).find_by(id: upload.collection_id)&.add_asset(asset)
    end
  end
end
