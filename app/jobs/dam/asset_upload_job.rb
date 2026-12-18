module Dam
  # Turns a finished upload (Dam::AssetUpload) into an asset, as POST /assets would: the
  # file's contents decide its type, the asset's validations apply, and the same work follows
  # (details, thumbnails, AI tagging). Runs in the background because putting a large file in
  # storage can take longer than a proxy waits for an answer (Cloudflare: 100 seconds).
  #
  # A file sent to the bucket is joined there from its parts and read once, for its checksum
  # and its type; the asset then uses the object in place.
  class AssetUploadJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    discard_on ActiveRecord::RecordNotFound

    def perform(upload_id)
      upload = Dam::AssetUpload.find(upload_id)
      return unless upload.finishing?
      return upload.fail!("The upload was lost. Send the file again.") unless upload.bucket? || upload.pieces.complete?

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
      if upload.bucket?
        blob = blob_from_bucket(upload) or return
        begin
          asset.file.attach(blob)
          saved = save_asset(upload, asset, drop_zone)
        ensure
          # A blob no asset took: remove it with its file.
          blob.purge unless saved
        end
        return unless saved
      else
        upload.pieces.path.open("rb") do |io|
          asset.file.attach(io: io, filename: upload.filename, content_type: upload.content_type.presence)
          save_asset(upload, asset, drop_zone) or return
        end
      end

      add_to_collection(upload, asset)
      upload.update!(status: "done", asset: asset, error: nil)
      upload.pieces.delete unless upload.bucket?
    end

    # Saves the asset (with its drop zone file); false after failing the upload.
    def save_asset(upload, asset, drop_zone)
      unless asset.valid?
        upload.fail!(asset.errors.full_messages.to_sentence)
        return false
      end
      if drop_zone && !drop_zone.accepts_file_type?(asset.file_type)
        upload.fail!("This drop zone doesn't take #{asset.file_type} files.")
        return false
      end

      ActiveRecord::Base.transaction do
        asset.save!
        drop_zone&.drop_zone_files&.create!(asset: asset, uploaded_by: upload.user, uploaded_at: Time.current, tenant: upload.tenant,
                                            metadata: { original_filename: upload.filename, content_type: asset.file.content_type,
                                                        file_size: upload.byte_size })
      end
      true
    end

    # Bytes read from the start of a bucket file to tell its type.
    HEAD_BYTES = 64.kilobytes

    # Joins the parts, checks the file and records it as a blob; nil after failing the upload.
    def blob_from_bucket(upload)
      bucket = Dam::Bucket.new(ActiveStorage::Blob.service)
      key = upload.storage_key
      begin
        bucket.complete(key, upload.multipart_upload_id, upload.parts)
      rescue StandardError => e
        raise unless Dam::Bucket.service_error?(e)
        # An earlier try of this job may have joined them already.
        return upload.fail!("Some of the file didn't arrive. Send it again.") && nil unless joined?(bucket, key)
      end

      size = bucket.size(key)
      return upload.fail!("The file that arrived isn't the size that was announced. Send it again.") && nil unless size == upload.byte_size

      md5 = OpenSSL::Digest.new("MD5")
      head = +"".b
      bucket.download(key) do |chunk|
        md5 << chunk
        head << chunk.byteslice(0, HEAD_BYTES - head.bytesize) if head.bytesize < HEAD_BYTES
      end
      type = Marcel::MimeType.for(StringIO.new(head), name: upload.filename, declared_type: upload.content_type.presence)
      return upload.fail!(Dam::FileContents::MESSAGE) && nil if Dam::FileContents.mismatch?(StringIO.new(head), type)

      ActiveStorage::Blob.create!(key: key, filename: upload.filename, byte_size: size, checksum: md5.base64digest,
                                  content_type: type, metadata: { identified: true })
    end

    def joined?(bucket, key)
      bucket.size(key).present?
    rescue StandardError => e
      raise unless Dam::Bucket.service_error?(e)

      false
    end

    # The collection may have been deleted meanwhile: the asset is in the library all the same.
    def add_to_collection(upload, asset)
      return unless upload.collection_id

      Dam::Collection.where(tenant: upload.tenant, user: upload.user).find_by(id: upload.collection_id)&.add_asset(asset)
    end
  end
end
