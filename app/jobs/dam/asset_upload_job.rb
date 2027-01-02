module Dam
  # Turns a finished upload (Dam::AssetUpload) into an asset, as POST /assets would: the
  # file's contents decide its type, the asset's validations apply, and the same work follows
  # (details, thumbnails, AI tagging). Runs in the background because putting a large file in
  # storage can take longer than a proxy waits for an answer (Cloudflare: 100 seconds).
  #
  # A file sent to the bucket is joined there from its parts and read once, for its checksum
  # and its type; the asset then uses the object in place.
  #
  # A file the library already has isn't stored again: the upload ends with that asset.
  #
  # With check_in, the file becomes the next version of a document instead of an asset.
  class AssetUploadJob < ApplicationJob
    queue_as { Dam.config.queue_name(:default) }

    discard_on ActiveRecord::RecordNotFound

    def perform(upload_id)
      upload = Dam::AssetUpload.find(upload_id)
      return unless upload.finishing?
      return upload.fail!("The upload was lost. Send the file again.") unless upload.bucket? || upload.pieces.complete?

      Dam.current_tenant = upload.tenant
      Dam.current_user = upload.user
      upload.check_in? ? check_in(upload) : add_to_library(upload)
    rescue StandardError => e
      raise if upload.nil?

      Rails.logger.error "Asset upload #{upload.id} failed: #{e.class}: #{e.message}"
      upload.fail!("The file couldn't be added. Try again.") if upload.reload.finishing?
    ensure
      Dam.current_tenant = nil
      Dam.current_user = nil
    end

    private

    # The rules were checked when the file was announced; they may have changed since. They're
    # checked before the file is stored, and again under the document's lock.
    def check_in(upload)
      document = upload.check_in_asset or return upload.fail!("The document was deleted.", code: :deleted)
      details = { filename: upload.filename, base_version: upload.base_version }
      Dam::DocumentVersions.check!(document, upload.user, **details)

      blob = upload.bucket? ? blob_from_bucket(upload) : blob_from_pieces(upload)
      return unless blob

      begin
        result = Dam::DocumentVersions.check_in(document, blob, user: upload.user, note: upload.note, **details)
      ensure
        blob.purge unless result && !result.unchanged?
      end
      upload.checked_in!(result)
      upload.pieces.delete unless upload.bucket?
    rescue Dam::DocumentVersions::Refused => e
      upload.fail!(e.message, code: e.code)
    end

    # Stores the file that arrived in pieces; nil after failing the upload.
    def blob_from_pieces(upload)
      upload.pieces.path.open("rb") do |io|
        type = Marcel::MimeType.for(io, name: upload.filename, declared_type: upload.content_type.presence)
        next upload.fail!(Dam::FileContents::MESSAGE, code: :invalid_file) && nil if Dam::FileContents.mismatch?(io, type)

        ActiveStorage::Blob.create_and_upload!(io: io, filename: upload.filename, content_type: type, identify: false)
      end
    end

    def add_to_library(upload)
      return upload.fail!("The drop zone was deleted.") if upload.drop_zone_id && !upload.drop_zone

      asset = Dam::Asset.new(tenant: upload.tenant, user: upload.user, name: upload.name.presence || upload.filename,
                             description: upload.description, image_width: upload.image_width, image_height: upload.image_height)
      asset.tag_names = upload.tag_names if upload.tag_names.any?
      if upload.bucket?
        blob = blob_from_bucket(upload) or return
        begin
          asset.file.attach(blob)
          added = save_asset(upload, asset)
        ensure
          # A blob no asset took: remove it with its file.
          blob.purge unless added && !added.duplicate?
        end
      else
        upload.pieces.path.open("rb") do |io|
          asset.file.attach(io: io, filename: upload.filename, content_type: upload.content_type.presence)
          added = save_asset(upload, asset)
        end
      end
      return unless added

      upload.done!(added.asset, duplicate: added.duplicate?, version: added.version)
      upload.pieces.delete unless upload.bucket?
    end

    # Adds the asset (with its drop zone file), or finds the one that has the same file (see
    # Dam::Deduplication); nil after failing the upload.
    def save_asset(upload, asset)
      refusal = asset.valid? ? upload.drop_zone_refusal(asset) : asset.errors.full_messages.to_sentence
      return upload.fail!(refusal) && nil if refusal

      Dam::Deduplication.add(asset) { |added| upload.add_to_drop_zone(added) }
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
  end
end
