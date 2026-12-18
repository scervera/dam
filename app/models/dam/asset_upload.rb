require "open3"

module Dam
  # A file on its way into the library. It is announced, sent in pieces, then finished in the
  # background by Dam::AssetUploadJob, which creates the asset. The pieces go to one of two
  # destinations:
  #
  #   server  pieces of up to MAX_PIECE (below the 100 MB a request may carry through
  #           Cloudflare's proxy), appended to a file in Dam.config.upload_root
  #   bucket  parts of part_size, PUT by the sender straight into the S3 bucket as a multipart
  #           upload (see Dam::Bucket), when Dam.config.upload_to_bucket allows it
  #
  #   receiving -> finishing -> done
  #       |            |
  #       v            v
  #     failed  <------
  class AssetUpload < ApplicationRecord
    STATUSES = %w[receiving finishing done failed].freeze
    DESTINATIONS = %w[server bucket].freeze
    MAX_PIECE = 50.megabytes
    # Bucket parts: small enough to resend cheaply, and S3 takes at most 10,000 per upload.
    PART_SIZE = 16.megabytes
    MAX_PARTS = 10_000

    belongs_to :tenant, class_name: Dam.tenant_class_name
    belongs_to :user, class_name: Dam.user_class_name
    belongs_to :asset, class_name: "Dam::Asset", optional: true

    # Only the last part of a path, without control characters.
    normalizes :filename, with: ->(name) { File.basename(name.to_s.tr("\\", "/")).gsub(/[[:cntrl:]]/, "").strip }
    normalizes :tag_names, with: ->(names) { Array(names).map { |name| name.to_s.strip }.reject(&:blank?).uniq }

    validates :client_id, length: { maximum: 100 }
    validates :filename, presence: true, length: { maximum: 255 }
    validates :name, length: { maximum: 255 }
    validates :byte_size, numericality: { only_integer: true, greater_than: 0 }
    validates :image_width, :image_height, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
    validates :destination, inclusion: { in: DESTINATIONS }
    validate :file_is_small_enough, on: :create

    enum :status, STATUSES.index_by(&:itself), default: "receiving"

    after_destroy_commit { bucket? ? discard_from_bucket : pieces.delete }

    # Where pieces are kept (Dam.config.upload_root).
    def self.root = Pathname(Dam.config.upload_root.presence || Rails.root.join("storage/dam_uploads"))

    # Bytes free where pieces are kept, or nil when that can't be told.
    def self.free_bytes
      root.mkpath
      out, status = Open3.capture2("df", "-Pk", root.to_s, err: File::NULL)
      return unless status.success?

      Integer(out.lines.last.to_s.split[3], exception: false)&.*(1024)
    rescue SystemCallError
      nil
    end

    # Bytes that unfinished uploads to this server (in every tenant: they share the disk)
    # have yet to send. Abandoned ones count until the housekeeping job removes them.
    def self.bytes_to_come
      where(status: "receiving", destination: "server").sum { |upload| upload.byte_size - upload.pieces.received_bytes }
    end

    def pieces = Dam::PieceFile.new(self.class.root.join("#{id}.part"), byte_size: byte_size, max_piece: MAX_PIECE)

    def bucket? = destination == "bucket"

    # Starts a multipart upload in bucket (Dam::Bucket.for_uploads). Keeps the server
    # destination when the bucket can't start one.
    def start_in_bucket!(bucket)
      key = ActiveStorage::Blob.generate_unique_secure_token(length: ActiveStorage::Blob::MINIMUM_TOKEN_LENGTH)
      update!(destination: "bucket", storage_key: key, multipart_upload_id: bucket.start(key, content_type: content_type))
    rescue StandardError => e
      raise unless Dam::Bucket.service_error?(e)

      Rails.logger.warn "Upload #{id}: the bucket couldn't start a multipart upload (#{e.class}: #{e.message}); using the server"
    end

    # Bucket parts: every part is part_size bytes, except the last.
    def part_size = [ PART_SIZE, (byte_size.to_f / MAX_PARTS).ceil ].max
    def part_count = (byte_size.to_f / part_size).ceil

    # The parts in the bucket so far, or nil when they can't be listed.
    def received_parts
      Dam::Bucket.new(ActiveStorage::Blob.service).parts(storage_key, multipart_upload_id)
    rescue StandardError => e
      Rails.logger.warn "Upload #{id}: couldn't list its parts (#{e.class}: #{e.message})"
      nil
    end

    # What the sender needs to go on. A bucket upload that is still arriving lists its parts.
    def as_api_json
      json = { id: id, status: status, destination: destination, piece_size: bucket? ? part_size : MAX_PIECE,
               byte_size: byte_size, received_bytes: receiving? ? pieces.received_bytes : byte_size, asset_id: asset_id,
               error: error }
      return json unless bucket? && receiving?

      parts = received_parts || []
      json.merge(received_bytes: parts.sum { |part| part[:size].to_i }, parts: parts)
    end

    # Moves to finishing once; only the call that does starts the job.
    def finish!
      changed = self.class.where(id: id, status: "receiving").update_all(status: "finishing", updated_at: Time.current)
      reload
      Dam::AssetUploadJob.perform_later(id) if changed == 1
      changed == 1
    end

    def fail!(message)
      update!(status: "failed", error: message)
      bucket? ? discard_from_bucket : pieces.delete
    end

    private

    # What a bucket upload left behind: its unfinished parts, or the joined file if no asset
    # took it.
    def discard_from_bucket
      return if done? || storage_key.blank?

      bucket = Dam::Bucket.new(ActiveStorage::Blob.service)
      bucket.abort(storage_key, multipart_upload_id) if multipart_upload_id.present?
      bucket.delete(storage_key) unless ActiveStorage::Blob.exists?(key: storage_key)
    rescue StandardError => e
      Rails.logger.warn "Upload #{id}: couldn't remove it from the bucket (#{e.class}: #{e.message})"
    end

    def file_is_small_enough
      limit = Dam::Asset.max_file_size_limit
      return if byte_size.to_i <= limit

      errors.add(:byte_size, "is over this server's limit of #{ActiveSupport::NumberHelper.number_to_human_size(limit)}")
    end
  end
end
