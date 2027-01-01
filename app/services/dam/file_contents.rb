module Dam
  # Whether a file's contents agree with its type. Active Storage trusts the name and the
  # declared type when it can't recognise the contents, so random bytes named photo.jpg would
  # become an image. A photo, video or audio type is accepted only when the contents are of
  # the same kind, if Marcel can recognise that type by its contents at all. Formats it
  # can't (Fuji RAF, Panasonic RW2, raw AAC) still go by their name.
  module FileContents
    MESSAGE = "The file's contents don't match its type. It may be damaged.".freeze

    # Containers that Marcel names by the container, not by what they hold.
    MEDIA_CONTAINERS = %w[application/ogg application/x-matroska].freeze

    module_function

    # True when content_type is a photo, video or audio type that the contents of io don't
    # bear out. Reads the start of io and rewinds it.
    def mismatch?(io, content_type)
      return true if impostor?(io, content_type)

      kind = family(content_type)
      return false unless kind && recognisable?(content_type)

      io.rewind
      by_contents = Marcel::MimeType.for(io)
      io.rewind
      family(by_contents) != kind
    end

    # A file that only shares its extension with a kind of document (see Dam::DesignFile).
    def impostor?(io, content_type)
      io.rewind
      Dam::DesignFile.impostor?(io.read(8), content_type)
    ensure
      io.rewind
    end

    # "image", or "media" for audio and video, which share containers (MP4, Ogg); nil for others.
    def family(mime)
      mime = mime.to_s.downcase
      return "media" if mime.in?(MEDIA_CONTAINERS)

      mime[%r{\A(image|video|audio)/}, 1]&.then { |kind| kind == "image" ? "image" : "media" }
    end

    def recognisable?(mime) = magic_types.include?(mime.to_s.downcase)

    def magic_types = @magic_types ||= Marcel::MAGIC.map { |type, _| type.downcase }.to_set

    # An IO to read a file that is being attached (an uploaded file or { io: }), or nil when it
    # is already stored (a blob).
    def io_for(attachable)
      case attachable
      when Hash then attachable[:io]
      else attachable.try(:tempfile) || (attachable.to_io if attachable.respond_to?(:to_io))
      end
    end
  end
end
