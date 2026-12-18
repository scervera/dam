require "open3"

module Dam
  # A file on its way into the library. It is announced, sent in pieces of up to MAX_PIECE
  # (below the 100 MB a request may carry through Cloudflare's proxy), then finished in the
  # background by Dam::AssetUploadJob, which creates the asset.
  #
  #   receiving -> finishing -> done
  #       |            |
  #       v            v
  #     failed  <------
  class AssetUpload < ApplicationRecord
    STATUSES = %w[receiving finishing done failed].freeze
    DESTINATIONS = %w[server].freeze
    MAX_PIECE = 50.megabytes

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

    after_destroy_commit { pieces.delete }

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

    def pieces = Dam::PieceFile.new(self.class.root.join("#{id}.part"), byte_size: byte_size, max_piece: MAX_PIECE)

    # What the sender needs to go on.
    def as_api_json
      { id: id, status: status, destination: destination, piece_size: MAX_PIECE, byte_size: byte_size,
        received_bytes: receiving? ? pieces.received_bytes : byte_size, asset_id: asset_id, error: error }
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
      pieces.delete
    end

    private

    def file_is_small_enough
      limit = Dam::Asset.max_file_size_limit
      return if byte_size.to_i <= limit

      errors.add(:byte_size, "is over this server's limit of #{ActiveSupport::NumberHelper.number_to_human_size(limit)}")
    end
  end
end
