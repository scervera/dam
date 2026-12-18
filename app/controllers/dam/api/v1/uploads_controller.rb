module Dam
  module Api
    module V1
      # Uploads to the library in pieces, so no request is larger than AssetUpload::MAX_PIECE
      # (Cloudflare's proxy refuses requests over 100 MB) and an interrupted upload goes on:
      #
      #   POST   uploads { upload: { filename, byte_size, ... } } -> 201, the upload (see AssetUpload#as_api_json)
      #   PUT    uploads/:id/piece?offset=N   up to piece_size bytes as the body -> received_bytes
      #   POST   uploads/:id/finish           -> 202; the asset is created in the background
      #   GET    uploads/:id                  -> status: receiving, finishing, done (asset_id) or failed (error)
      #   DELETE uploads/:id                  cancels
      #
      # Announcing the same client_id again returns the same upload, with received_bytes to
      # resume from. Errors are { error, code, ... }. POST /assets still takes a whole file.
      class UploadsController < BaseController
        before_action :load_upload, except: :create

        def show = render_upload(@upload)

        def create
          attrs = upload_params
          drop_zone = attrs[:drop_zone_id].presence && tenant_scope(Dam::DropZone).find(attrs[:drop_zone_id])
          collection = attrs[:collection_id].presence &&
                       tenant_scope(Dam::Collection.where(user: current_user)).find(attrs[:collection_id])
          return if refused?(attrs, drop_zone)

          current_user.with_lock do
            existing = attrs[:client_id].presence && uploads.find_by(client_id: attrs[:client_id])
            # A finished or failed file sent again is a new upload.
            existing = existing.destroy! && nil if existing&.done? || existing&.failed?
            next render_upload(existing) if existing

            upload = uploads.new(attrs.merge(drop_zone_id: drop_zone&.id, collection_id: collection&.id))
            next render_code(:invalid, upload.errors.full_messages.to_sentence, :unprocessable_content) unless upload.save

            render_upload(upload, :created)
          end
        end

        def piece
          return render_upload(@upload) unless @upload.receiving?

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

        def finish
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

        def uploads = Dam::AssetUpload.where(tenant: Dam.current_tenant, user: current_user)

        def load_upload = @upload = uploads.find(params[:id])

        def upload_params
          params.require(:upload).permit(:client_id, :filename, :byte_size, :content_type, :name, :description,
                                         :image_width, :image_height, :collection_id, :drop_zone_id, tag_names: [])
        end

        # The same checks as a whole-file upload, before any bytes are sent. Renders the reason
        # when the upload is refused.
        def refused?(attrs, drop_zone)
          if drop_zone
            # As POST /drop_zones/:id/upload: its owner and subscribers.
            unless drop_zone.can_be_accessed_by?(current_user)
              return render_code(:forbidden, "Only the drop zone's owner and subscribers can upload to it.", :forbidden)
            end
          else
            probe = Dam::Asset.new(tenant: Dam.current_tenant, user: current_user)
            authorize probe, :create?
            authorize probe, :tag? if Array(attrs[:tag_names]).any?(&:present?)
          end

          return render_code(:no_space, "The server doesn't have enough free space for this file.", :insufficient_storage) unless room_for?(attrs[:byte_size].to_i)

          false
        end

        def room_for?(byte_size)
          needed = byte_size + Dam.config.upload_reserve_bytes.call.to_i
          # A file on this server's disk is in two places for a moment while it's put in storage.
          needed += byte_size if ActiveStorage::Blob.service.is_a?(ActiveStorage::Service::DiskService)
          free = Dam::AssetUpload.free_bytes
          free.nil? || free >= needed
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
