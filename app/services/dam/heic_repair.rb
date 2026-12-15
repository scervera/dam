module Dam
  # Re-reads the GPS position and the dates of HEIC photos from their original files. Up to
  # 0.10.0 positions were stored as whole degrees without the south/west sign, and up to 0.10.1
  # dates had the server's time zone instead of the photo's. Nothing else in exif_data changes.
  # Safe to run again: assets that are already right are not written.
  class HeicRepair
    Result = Struct.new(:repaired, :unchanged, :failed) do
      def checked = sum
    end

    # HEIC photos with a stored position or date, in every tenant and in the recycle bin too.
    def self.candidates
      Dam::Asset
        .joins(file_attachment: :blob)
        .where("active_storage_blobs.filename ILIKE ANY (ARRAY['%.heic', '%.heif']) OR " \
               "active_storage_blobs.content_type IN ('image/heic', 'image/heif')")
        .where("dam_assets.exif_data LIKE ANY (ARRAY['%\"gps\\_%', '%\"date\\_%'])")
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
      repaired = asset.file.open { |file| reread(stored, file.path) }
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

    # A position the original doesn't have (or not a usable one) is removed. A date without an
    # offset in the original stays as stored: re-reading it would only give today's server zone.
    def reread(stored, path)
      stored.except(*GpsReader::KEYS.map(&:to_s))
            .merge(GpsReader.read(path).stringify_keys)
            .merge(PhotoTimes.from_tags(MiniExiftool.new(path)).stringify_keys)
    end

    def changes(stored, repaired)
      (stored.keys | repaired.keys).reject { |key| stored[key] == repaired[key] }
                                   .map { |key| "#{key} #{stored[key] || 'none'} -> #{repaired[key] || 'none'}" }.join(", ")
    end
  end
end
