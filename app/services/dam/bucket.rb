module Dam
  # Multipart uploads straight into the S3 bucket Active Storage keeps files in: the sender
  # PUTs each part to a signed link, so the bytes never pass through this app (or a proxy in
  # front of it). Used by Dam::AssetUpload when Dam.config.upload_to_bucket allows it.
  class Bucket
    # How long a part's signed link works. The sender asks for a new one to try again.
    LINK_LIFETIME = 15.minutes

    # The bucket to upload into, or nil when files go through this app: storage isn't S3,
    # or the host says browsers can't reach the bucket.
    def self.for_uploads
      service = ActiveStorage::Blob.service
      return unless defined?(ActiveStorage::Service::S3Service) && service.is_a?(ActiveStorage::Service::S3Service)
      return unless Dam.config.upload_to_bucket.call

      new(service)
    end

    # An error from the bucket or the way to it, rather than a bug.
    def self.service_error?(error)
      defined?(Aws::Errors::ServiceError) &&
        (error.is_a?(Aws::Errors::ServiceError) || error.is_a?(Seahorse::Client::NetworkingError))
    end

    attr_reader :service

    def initialize(service)
      @service = service
    end

    def name = service.bucket.name

    # Starts a multipart upload; returns its id.
    def start(key, content_type:)
      client.create_multipart_upload(bucket: name, key: key, content_type: content_type.presence || "application/octet-stream").upload_id
    end

    # A link to PUT one part to, signed for the address browsers use.
    def part_url(key, upload_id, part_number)
      Aws::S3::Presigner.new(client: browser_client)
                        .presigned_url(:upload_part, bucket: name, key: key, upload_id: upload_id, part_number: part_number,
                                                     expires_in: LINK_LIFETIME.to_i)
    end

    # The parts that have arrived: [{ part_number:, etag:, size: }].
    def parts(key, upload_id)
      parts = []
      marker = nil
      loop do
        page = client.list_parts(bucket: name, key: key, upload_id: upload_id, part_number_marker: marker)
        parts.concat(page.parts.map { |part| { part_number: part.part_number, etag: part.etag, size: part.size } })
        break unless page.is_truncated

        marker = page.next_part_number_marker
      end
      parts
    end

    # Joins the parts into one object. Raises Aws::S3::Errors::ServiceError when a part is
    # missing or its ETag doesn't match.
    def complete(key, upload_id, parts)
      client.complete_multipart_upload(
        bucket: name, key: key, upload_id: upload_id,
        multipart_upload: { parts: parts.map { |part| { part_number: part["part_number"].to_i, etag: part["etag"].to_s } } }
      )
    end

    def abort(key, upload_id)
      client.abort_multipart_upload(bucket: name, key: key, upload_id: upload_id)
    rescue Aws::S3::Errors::NoSuchUpload, Aws::S3::Errors::NotFound
      nil
    end

    def size(key) = client.head_object(bucket: name, key: key).content_length

    # Streams the object in chunks.
    def download(key, &block)
      client.get_object(bucket: name, key: key, &block)
    end

    def delete(key)
      client.delete_object(bucket: name, key: key)
    end

    private

    def client = service.client.client

    # Signed links use Dam.config.upload_bucket_endpoint when set: for a bucket this app reaches
    # at one address (http://minio:9000) and browsers at another (https://files.example.org).
    def browser_client
      endpoint = Dam.config.upload_bucket_endpoint.presence
      return client unless endpoint

      config = client.config
      Aws::S3::Client.new(region: config.region, credentials: config.credentials, endpoint: endpoint,
                          force_path_style: config.force_path_style)
    end
  end
end
