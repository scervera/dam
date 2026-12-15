module Dam
  # Re-reads the GPS position of HEIC photos from their original files. Up to 0.10.0 they were
  # stored as whole degrees without the south/west sign. Only the GPS keys of exif_data change.
  # Safe to run again: assets that are already right are not written.
  class GpsRepair
    # removed: the original has no usable position, so the wrong one was taken out.
    Result = Struct.new(:repaired, :removed, :unchanged, :failed) do
      def checked = sum
    end

    # HEIC photos with a stored position, in every tenant and in the recycle bin too.
    def self.candidates
      Dam::Asset
        .joins(file_attachment: :blob)
        .where("active_storage_blobs.filename ILIKE ANY (ARRAY['%.heic', '%.heif']) OR " \
               "active_storage_blobs.content_type IN ('image/heic', 'image/heif')")
        .where("dam_assets.exif_data LIKE '%\"gps\\_%'")
    end

    def initialize(dry_run: false, output: $stdout)
      @dry_run = dry_run
      @output = output
    end

    def call
      result = Result.new(0, 0, 0, 0)
      self.class.candidates.find_each { |asset| result[repair(asset)] += 1 }
      result
    end

    private

    def repair(asset)
      exif = asset.exif_data or raise "stored EXIF data is not valid JSON"
      keys = GpsReader::KEYS.map(&:to_s)
      # Opening the file checks its checksum, so a damaged original raises instead of
      # looking like a photo without a position.
      gps = asset.file.open { |file| GpsReader.read(file.path) }.stringify_keys
      return :unchanged if exif.slice(*keys) == gps

      # With callbacks, so asset_updated.dam is announced (change feeds rely on it) and cached
      # lists expire. Without validations: an old asset may not meet today's upload rules.
      asset.update_attribute(:exif_data, exif.except(*keys).merge(gps).to_json) unless @dry_run
      @output.puts "Asset #{asset.id}: #{exif.values_at(*keys).inspect} -> #{gps.values_at(*keys).inspect}"
      gps.empty? ? :removed : :repaired
    rescue StandardError => e
      @output.puts "Asset #{asset.id}: skipped, #{e.class}: #{e.message}"
      :failed
    end
  end
end
