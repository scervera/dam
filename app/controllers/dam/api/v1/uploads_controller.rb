module Dam
  module Api
    module V1
      # Uploads to the library in pieces, so no request is larger than AssetUpload::MAX_PIECE
      # (Cloudflare's proxy refuses requests over 100 MB) and an interrupted upload goes on:
      #
      #   POST   uploads { upload: { filename, byte_size, ... } } -> 201, the upload (see AssetUpload#as_api_json)
      #   destination "server":
      #     PUT  uploads/:id/piece?offset=N   up to piece_size bytes as the body -> received_bytes
      #   destination "bucket" (parts of piece_size go straight to the S3 bucket):
      #     POST uploads/:id/part_url { part_number } -> { url, expires_at }; PUT the part there and
      #          keep the ETag the bucket answers with
      #   POST   uploads/:id/checksum { checksum } -> done, with duplicate and asset_id, when the library
      #                                          already has the file. Worth asking when the announcement's
      #                                          answer says checksum_wanted; sending the file works too
      #   POST   uploads/:id/finish           -> 202 ({ parts: [{ part_number, etag }] } for the bucket);
      #                                          the asset is created in the background
      #                                          With check_in_asset_id in the announcement, the file
      #                                          becomes that document's next version (version in the answer)
      #   POST   uploads/same_names { filenames } -> the documents that have them, to ask first whether
      #                                          a file is a new version (check_in_asset_id)
      #   GET    uploads/:id                  -> status: receiving, finishing, done (asset_id) or failed (error)
      #   DELETE uploads/:id                  cancels
      #
      # Announcing the same client_id again returns the same upload, with received_bytes to
      # resume from. Errors are { error, code, ... }. POST /assets still takes a whole file.
      class UploadsController < BaseController
        # Filenames in one question to same_names.
        MAX_NAMES = 1000

        before_action :load_upload, except: %i[create same_names]

        def show = render_upload(@upload)

        def create
          attrs = upload_params
          return check_in(attrs) if attrs[:check_in_asset_id].present?

          drop_zone = attrs[:drop_zone_id].presence && tenant_scope(Dam::DropZone).find(attrs[:drop_zone_id])
          collection = attrs[:collection_id].presence &&
                       tenant_scope(Dam::Collection.where(user: current_user)).find(attrs[:collection_id])
          bucket = Dam::Bucket.for_uploads
          return if refused?(attrs, drop_zone, to_bucket: bucket.present?)

          announce(attrs.except(:note, :base_version).merge(drop_zone_id: drop_zone&.id, collection_id: collection&.id), bucket)
        end

        # Which documents have these filenames: { documents: [{ filename, asset }] }, several for one
        # filename when the library has them. Photos, video and audio never count.
        def same_names
          authorize Dam::Asset.new(tenant: Dam.current_tenant, user: current_user), :check_in?
          names = Array(params.require(:filenames)).map { |name| Dam::AssetUpload.normalize_value_for(:filename, name) }
          return render_code(:too_many, "Ask about at most #{MAX_NAMES} filenames at once.", :unprocessable_content) if names.size > MAX_NAMES

          found = Dam::DocumentVersions.with_filenames(policy_scope(tenant_scope(Dam::Asset)), names)
          render json: { documents: found.flat_map do |filename, assets|
            assets.map { |asset| { filename: filename, asset: Dam::AssetSerializer.flat(asset) } }
          end }
        end

        def piece
          return render_upload(@upload) unless @upload.receiving?
          return render_code(:wrong_destination, "This file goes straight to the bucket. Ask for a part_url.", :conflict) if @upload.bucket?

          offset = Integer(params.require(:offset).to_s, 10, exception: false)
          case offset && @upload.pieces.append(request.body, offset: offset)
          when :ok
            @upload.touch
            render_upload(@upload)
          when :too_large
            render_code(:too_large, "That piece is too large. Send at most #{AssetUpload::MAX_PIECE} bytes.", :content_too_large)
          else
            render_code(:wrong_offset, "Send the next piece from received_bytes.", :conflict,
                        received_bytes: @upload.pieces.received_bytes)
          end
        end

        # The base64 MD5 of the whole file, before sending it.
        def checksum
          value = params.require(:checksum).to_s
          @upload.finish_with_match!(value) if @upload.receiving?
          render_upload(@upload)
        end

        def part_url
          return render_code(:wrong_destination, "This file goes to the server. Send pieces instead.", :conflict) unless @upload.bucket?
          return render_upload(@upload, :conflict) unless @upload.receiving?

          number = Integer(params.require(:part_number).to_s, 10, exception: false)
          unless number&.between?(1, @upload.part_count)
            return render_code(:invalid_part, "part_number must be from 1 to #{@upload.part_count}.", :unprocessable_content)
          end

          url = Dam::Bucket.new(ActiveStorage::Blob.service).part_url(@upload.storage_key, @upload.multipart_upload_id, number)
          @upload.touch
          render json: { part_number: number, url: url, expires_at: Dam::Bucket::LINK_LIFETIME.from_now.iso8601 }
        end

        def finish
          return finish_bucket if @upload.bucket?

          if @upload.receiving?
            unless @upload.pieces.complete?
              return render_code(:incomplete, "Some of the file hasn't arrived yet. Send the rest from received_bytes.",
                                 :conflict, received_bytes: @upload.pieces.received_bytes)
            end
            @upload.finish!
          end
          render_upload(@upload, @upload.done? || @upload.failed? ? :ok : :accepted)
        end

        def destroy
          if @upload.finishing?
            return render_code(:finishing, "This file is already being added. Delete the asset instead.", :conflict)
          end

          @upload.destroy!
          head :no_content
        end

        private

        # Announces a new version of a document. The document's own rules apply, not the library's.
        def check_in(attrs)
          document = policy_scope(tenant_scope(Dam::Asset)).find(attrs[:check_in_asset_id])
          authorize document, :check_in?
          # A file with the same name is taken for the same type, unless its contents say otherwise.
          attrs = attrs.slice(:client_id, :filename, :byte_size, :check_in_asset_id, :note, :base_version)
                       .merge(content_type: document.content_type)
          filename = Dam::AssetUpload.normalize_value_for(:filename, attrs[:filename])
          Dam::DocumentVersions.check!(document, current_user, filename: filename, base_version: attrs[:base_version].presence&.to_i)
          bucket = Dam::Bucket.for_uploads
          return if no_space?(attrs, to_bucket: bucket.present?)

          announce(attrs.merge(check_in: true), bucket)
        rescue Dam::DocumentVersions::Refused => e
          render_code(e.code, e.message, AssetVersionsController.status_for(e), **e.extra)
        end

        def announce(attrs, bucket)
          current_user.with_lock do
            existing = attrs[:client_id].presence && uploads.find_by(client_id: attrs[:client_id])
            # A finished or failed file sent again is a new upload.
            existing = existing.destroy! && nil if existing&.done? || existing&.failed?
            # Going on with a check-in: what was said about it this time counts.
            existing.update!(attrs.slice(:note, :base_version)) if existing&.check_in? && existing.receiving?
            next render_announced(existing) if existing

            upload = uploads.new(attrs)
            next render_code(:invalid, upload.errors.full_messages.to_sentence, :unprocessable_content) unless upload.save

            upload.start_in_bucket!(bucket) if bucket
            render_announced(upload, :created)
          end
        end

        # The sender says which parts it sent; the bucket checks them when the job joins them.
        def finish_bucket
          if @upload.receiving?
            parts = Array(params[:parts]).map { |part| part.permit(:part_number, :etag).to_h }
            numbers = parts.map { |part| part["part_number"].to_i }
            unless numbers.sort == (1..@upload.part_count).to_a && parts.all? { |part| part["etag"].present? }
              return render_code(:incomplete, "Send every part from 1 to #{@upload.part_count}, each with its ETag.", :conflict,
                                 parts: @upload.received_parts || [])
            end
            @upload.update!(parts: parts.sort_by { |part| part["part_number"].to_i })
            @upload.finish!
          end
          render_upload(@upload, @upload.done? || @upload.failed? ? :ok : :accepted)
        end

        def uploads = Dam::AssetUpload.where(tenant: Dam.current_tenant, user: current_user)

        def load_upload = @upload = uploads.find(params[:id])

        def upload_params
          params.require(:upload).permit(:client_id, :filename, :byte_size, :content_type, :name, :description,
                                         :image_width, :image_height, :collection_id, :drop_zone_id,
                                         :check_in_asset_id, :note, :base_version, tag_names: [])
        end

        # The same checks as a whole-file upload, before any bytes are sent. Renders the reason
        # when the upload is refused.
        def refused?(attrs, drop_zone, to_bucket:)
          probe = Dam::Asset.new(tenant: Dam.current_tenant, user: current_user)
          if drop_zone
            # As POST /drop_zones/:id/upload: its owner and subscribers, who may be viewers.
            unless drop_zone.can_be_accessed_by?(current_user)
              return render_code(:forbidden, "Only the drop zone's owner and subscribers can upload to it.", :forbidden)
            end
          else
            authorize probe, :create?
          end
          # The drop zone's own tags are always added; tags of the sender's choosing need the
          # right to tag, wherever the file goes.
          authorize probe, :tag? if Array(attrs[:tag_names]).any?(&:present?)

          no_space?(attrs, to_bucket: to_bucket)
        end

        # A file that goes straight to the bucket takes no room here.
        def no_space?(attrs, to_bucket:)
          return false if to_bucket || room_for?(attrs[:byte_size].to_i)

          render_code(:no_space, "The server doesn't have enough free space for this file.", :insufficient_storage)
        end

        # Room for this file and for what the other unfinished uploads to this server still
        # have to send, so that many uploads started at once can't fill the disk.
        def room_for?(byte_size)
          needed = byte_size + Dam.config.upload_reserve_bytes.call.to_i + Dam::AssetUpload.bytes_to_come
          # A file on this server's disk is in two places for a moment while it's put in storage.
          needed += byte_size if Dam::AssetUrls.disk?(ActiveStorage::Blob.service)
          free = Dam::AssetUpload.free_bytes
          free.nil? || free >= needed
        end

        # checksum_wanted: the library has a file of this size, so it may have this one. For a new
        # version, only the document's latest file matters.
        def render_announced(upload, status = :ok)
          wanted = upload.receiving? &&
                   if upload.check_in?
                     upload.check_in_asset&.file_byte_size == upload.byte_size
                   else
                     Dam::Deduplication.size_known?(tenant_id: upload.tenant_id, byte_size: upload.byte_size)
                   end
          render json: upload.as_api_json.merge(checksum_wanted: wanted), status: status
        end

        def render_upload(upload, status = :ok) = render(json: upload.as_api_json, status: status)

        def render_code(code, message, status, **extra)
          render json: { error: message, code: code, **extra }, status: status
          true
        end
      end
    end
  end
end
