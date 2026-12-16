module Dam
  # Re-reads what earlier versions stored wrongly in exif_data, from the original files:
  # - HEIC: positions (whole degrees without the south/west sign, up to 0.10.0) and the time
  #   zone of dates (the server's instead of the photo's, up to 0.10.1).
  # - JPEG: date_taken (the date the file was last changed, up to 0.10.2).
  # Nothing else in exif_data changes. Safe to run again: assets that are already right are not
  # written.
  class ExifRepair
    HEIC = "(active_storage_blobs.filename ILIKE ANY (ARRAY['%.heic', '%.heif']) OR " \
           "active_storage_blobs.content_type IN ('image/heic', 'image/heif'))".freeze
    JPEG = "(active_storage_blobs.filename ILIKE ANY (ARRAY['%.jpg', '%.jpeg']) OR " \
           "active_storage_blobs.content_type IN ('image/jpeg', 'image/jpg'))".freeze

    Result = Struct.new(:repaired, :unchanged, :failed) do
      def checked = sum
    end

    # HEIC and JPEG photos with stored EXIF data, in every tenant and in the recycle bin too.
    def self.candidates
      Dam::Asset.joins(file_attachment: :blob).where("#{HEIC} OR #{JPEG}").where.not(exif_data: [ nil, "" ])
    end

    def initialize(dry_run: false, output: $stdout)
      @dry_run = dry_run
      @output = output
    end

    def call
      result = Result.new(0, 0, 0)
      self.class.candidates.find_each { |asset| result[repair(asset)] += 1 }
      result
    end

    private

    def repair(asset)
      stored = asset.exif_data or raise "stored EXIF data is not valid JSON"
      # Opening the file checks its checksum, so a damaged original raises instead of
      # looking like a photo without a position.
      repaired = asset.file.open { |file| heic?(asset) ? reread_heic(stored, file.path) : reread_jpeg(stored, file.path) }
      return :unchanged if repaired == stored

      # With callbacks, so asset_updated.dam is announced (change feeds rely on it) and cached
      # lists expire. Without validations: an old asset may not meet today's upload rules.
      asset.update_attribute(:exif_data, repaired.to_json) unless @dry_run
      @output.puts "Asset #{asset.id}: #{changes(stored, repaired)}"
      :repaired
    rescue StandardError => e
      @output.puts "Asset #{asset.id}: skipped, #{e.class}: #{e.message}"
      :failed
    end

    # The same test as when the asset was uploaded (Asset#extract_exif_data_if_needed).
    def heic?(asset)
      asset.filename.downcase.end_with?(".heic", ".heif") || asset.content_type.in?([ "image/heic", "image/heif" ])
    end

    # A position the original doesn't have (or not a usable one) is removed. A date without an
    # offset in the original stays as stored: re-reading it would only give today's server zone.
    def reread_heic(stored, path)
      stored.except(*GpsReader::KEYS.map(&:to_s))
            .merge(GpsReader.read(path).stringify_keys)
            .merge(PhotoTimes.from_exiftool(MiniExiftool.new(path)).stringify_keys)
    end

    def reread_jpeg(stored, path)
      exif = EXIFR::JPEG.new(path)
      taken = PhotoTimes.from_exifr(exif)[:date_taken] if exif.exif?
      return stored if taken.nil?

      # The stored clock time is right and the original has no offset: keep the stored zone,
      # for the same reason as above.
      same_clock = stored["date_taken"].to_s.first(19) == taken.first(19)
      return stored if same_clock && Time.parse(taken).strftime("%:z") != exif.offset_time_original

      stored.merge("date_taken" => taken)
    end

    def changes(stored, repaired)
      (stored.keys | repaired.keys).reject { |key| stored[key] == repaired[key] }
                                   .map { |key| "#{key} #{stored[key] || 'none'} -> #{repaired[key] || 'none'}" }.join(", ")
    end
  end
end
