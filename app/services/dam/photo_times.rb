module Dam
  # When a photo was taken and digitized, in the photo's own time zone (EXIF OffsetTimeOriginal
  # and OffsetTimeDigitized), as EXIFR gives for JPEGs. Takes a MiniExiftool, whose plain
  # date_time_original and create_date are in the server's zone instead.
  module PhotoTimes
    # Leaves out a time without an offset: its zone is unknown.
    def self.from_tags(tags)
      {
        date_taken: with_offset(tags.sub_sec_date_time_original, tags.offset_time_original),
        date_digitized: with_offset(tags.sub_sec_create_date, tags.offset_time_digitized)
      }.compact
    end

    # ExifTool's SubSec* tags join the time and its offset ("2026:01:02 03:04:05+01:00").
    def self.with_offset(time, offset)
      time.to_s if time.is_a?(Time) && time.strftime("%:z") == offset
    end
    private_class_method :with_offset
  end
end
