module Dam
  # Reads a photo's position with ExifTool, as signed decimal degrees (south and west are
  # negative) and metres (below sea level is negative): the same values EXIFR gives for JPEGs.
  #
  # ExifTool's default output is text ("80 deg 12' 40.01\" W", "12.3 m Below Sea Level"), so this
  # is a read of its own in numerical mode. Other EXIF fields keep the text values.
  class GpsReader
    KEYS = %i[gps_latitude gps_longitude gps_altitude].freeze

    class << self
      # Empty unless both coordinates are usable; gps_altitude only when it is.
      def read(path) = from_tags(MiniExiftool.new(path, numerical: true))

      def from_tags(tags)
        latitude = number(tags.gps_latitude)
        longitude = number(tags.gps_longitude)
        return {} unless latitude&.between?(-90, 90) && longitude&.between?(-180, 180)

        { gps_latitude: latitude, gps_longitude: longitude, gps_altitude: number(tags.gps_altitude) }.compact
      end

      private

      # nil for anything that isn't wholly a number, e.g. ExifTool's "undef" and "inf".
      def number(value)
        number = Float(value, exception: false)
        number if number&.finite?
      end
    end
  end
end
