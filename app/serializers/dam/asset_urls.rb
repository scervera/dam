module Dam
  # URLs and MIME type for an asset, shared by the asset serializers.
  module AssetUrls
    module_function

    def host
      ENV["ACTIVE_STORAGE_HOST"] || "http://localhost:8081"
    end

    def blob_url(attachment)
      Rails.application.routes.url_helpers.rails_blob_url(attachment, host: host)
    end

    def mime_type(asset)
      if asset.file.attached? && asset.file.attachment&.blob
        asset.file.attachment.blob.content_type
      elsif asset.respond_to?(:content_type) && asset.content_type.present?
        asset.content_type
      else
        asset[:content_type]
      end
    end

    def file_url(asset)
      return nil unless asset.file.attached?
      blob_url(asset.file)
    rescue => e
      Rails.logger.error "Error generating file_url for asset #{asset.id}: #{e.message}"
      nil
    end

    # The stream endpoint. It needs an Authorization header; browsers' <video> and <audio>
    # elements use stream_url_for (GET /assets/:id/stream_url) instead.
    def download_url(asset)
      "#{host}/api/v1/assets/#{asset.id}/stream"
    rescue => e
      Rails.logger.error "Error generating download_url for asset #{asset.id}: #{e.message}"
      nil
    end

    # A short-lived URL that lets user stream the asset's file without a login token:
    # { url:, expires_at: }. See Dam::Configuration#stream_url_strategy. version: an older
    # Dam::AssetVersion, to stream its file instead.
    def stream_url_for(asset, user, version: nil)
      strategy = Dam.config.stream_url_strategy.to_sym
      blob = (version || asset).file.blob
      filename = (version || asset).download_filename
      if strategy == :storage || (strategy == :auto && presignable?(blob))
        presigned = presigned_url(asset, blob, filename: filename, fallible: strategy == :auto)
        return presigned if presigned
      end

      expires_in = Dam.config.stream_token_ttl
      token = Dam::StreamToken.generate(asset: asset, user: user, expires_in: expires_in)
      query = { version: version&.number, st: token }.compact.to_query
      { url: "#{download_url(asset)}?#{query}", expires_at: expires_in.from_now }
    end

    # Disk can't presign: its URLs go through the app and need request URL options.
    def presignable?(blob)
      service = blob.service
      service = service.primary if service.respond_to?(:primary) # MirrorService
      !AssetUrls.disk?(service)
    end

    # Files on this server's disk. Active Storage loads only the service classes storage.yml
    # names, so with S3 storage DiskService isn't defined and naming it would raise.
    def disk?(service)
      defined?(ActiveStorage::Service::DiskService) ? service.is_a?(ActiveStorage::Service::DiskService) : false
    end

    def presigned_url(asset, blob, filename:, fallible:)
      expires_in = Dam.config.stream_url_ttl
      url = blob.url(expires_in: expires_in, disposition: stream_disposition(blob),
                     filename: ActiveStorage::Filename.new(filename.presence || blob.filename.to_s))
      { url: url, expires_at: expires_in.from_now }
    rescue StandardError => e
      raise unless fallible

      Rails.logger.warn "Presigning asset #{asset.id} failed (#{e.class}: #{e.message}); using a signed stream URL"
      nil
    end

    # Media plays in place; other files download.
    def stream_disposition(blob)
      blob.content_type.to_s.start_with?("video/", "audio/") ? :inline : :attachment
    end

    # Images without a generated thumbnail/preview use the original file, if a browser may show it.
    def thumbnail_url(asset)
      if asset.thumbnail.attached?
        blob_url(asset.thumbnail)
      elsif asset.editable_image?
        blob_url(asset.file)
      end
    end

    def preview_url(asset)
      if asset.respond_to?(:preview) && asset.preview.attached?
        blob_url(asset.preview)
      elsif asset.editable_image?
        blob_url(asset.file)
      end
    end

    def poster_frame_url(asset)
      blob_url(asset.poster_frame) if asset.respond_to?(:poster_frame) && asset.poster_frame.attached?
    end

    def video_dimensions(asset)
      asset.respond_to?(:video_dimensions) ? asset.video_dimensions : nil
    end
  end
end
