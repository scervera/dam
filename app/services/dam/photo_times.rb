module Dam
  # When a photo was taken and digitized, in the photo's own time zone when it records one
  # (EXIF OffsetTimeOriginal and OffsetTimeDigitized).
  module PhotoTimes
    class << self
      # HEIC, read with MiniExiftool. Its plain date_time_original and create_date are in the
      # server's zone, so a time without an offset is left out here: its zone is unknown.
      def from_exiftool(tags)
        {
          date_taken: with_offset(tags.sub_sec_date_time_original, tags.offset_time_original),
          date_digitized: with_offset(tags.sub_sec_create_date, tags.offset_time_digitized)
        }.compact
      end

      # JPEG, read with EXIFR. A time without an offset gets the server's zone. EXIF DateTime is
      # when the file was last changed, so it only counts as the date taken when there is no other.
      def from_exifr(exif)
        taken = exifr_time(exif, :date_time_original)
        digitized = exifr_time(exif, :date_time_digitized)
        {
          date_taken: (taken || digitized || exifr_time(exif, :date_time))&.to_s,
          date_digitized: digitized&.to_s
        }.compact
      end

      private

      # ExifTool's SubSec* tags join the time and its offset ("2026:01:02 03:04:05+01:00").
      def with_offset(time, offset)
        time.to_s if time.is_a?(Time) && time.strftime("%:z") == offset
      end

      # EXIFR raises for an invalid offset (some cameras write blanks), and returns a time it
      # can't read as text.
      def exifr_time(exif, name)
        time = begin
          exif.public_send(name)
        rescue ArgumentError
          exif.to_hash[name]
        end
        time if time.is_a?(Time)
      end
    end
  end
end
