require "vips"

module Dam
  # Stamps a watermark image (e.g. the tenant's logo) onto a copy of an image file. The
  # original is never changed; the result is returned as bytes.
  #
  #   result = Dam::ApplyWatermark.call(source_path: path, source_content_type: "image/jpeg",
  #                                     watermark: { image: logo_bytes, opacity: 0.5, scale: 0.2, position: "bottom_right" })
  #   result.data          # => String (binary)
  #   result.content_type  # => "image/jpeg"
  #   result.extension     # => ".jpg"
  #
  # Geometry (see .placement): the watermark is scaled to scale × the image width, then shrunk
  # if needed to fit the image height less the margins, keeping its proportions. It sits
  # MARGIN × the image's shorter side from the edges it is placed against.
  #
  # Watermarked copies are usually sent outside the organization, so their EXIF, XMP and IPTC
  # metadata (GPS location, camera, author...) is removed and only the colour profile kept,
  # unless watermark[:keep_metadata] is true.
  class ApplyWatermark
    class Error < StandardError; end

    POSITIONS = %w[
      top_left top_center top_right
      middle_left center middle_right
      bottom_left bottom_center bottom_right
    ].freeze
    MARGIN = 0.03
    MIN_SCALE = 0.01

    # Files are written back in their own format when it is one of these; anything else
    # (HEIC, TIFF, ...) becomes a JPEG, and a GIF a PNG.
    OUTPUTS = {
      "image/jpeg" => [ ".jpg", { Q: 90 } ],
      "image/png" => [ ".png", {} ],
      "image/webp" => [ ".webp", { Q: 90 } ]
    }.freeze

    Result = Data.define(:data, :content_type, :extension)

    def self.call(...) = new(...).call

    # Where a logo_width × logo_height watermark goes on an image_width × image_height image:
    # { x:, y: } of its top-left corner, in pixels. The watermark must already be sized with
    # .box (that is what keeps it inside the image).
    def self.placement(image_width:, image_height:, logo_width:, logo_height:, position:)
      margin = margin_for(image_width, image_height)
      vertical, horizontal = position == "center" ? %w[middle center] : position.split("_")

      x = { "left" => margin, "center" => (image_width - logo_width) / 2, "right" => image_width - logo_width - margin }.fetch(horizontal)
      y = { "top" => margin, "middle" => (image_height - logo_height) / 2, "bottom" => image_height - logo_height - margin }.fetch(vertical)
      { x: x.clamp(0, [ image_width - logo_width, 0 ].max), y: y.clamp(0, [ image_height - logo_height, 0 ].max) }
    end

    # The largest box the watermark is fitted into: { width:, height: }.
    def self.box(image_width:, image_height:, scale:)
      { width: [ (image_width * scale).round, 1 ].max,
        height: [ image_height - (2 * margin_for(image_width, image_height)), 1 ].max }
    end

    def self.margin_for(image_width, image_height) = ([ image_width, image_height ].min * MARGIN).round

    def initialize(source_path:, source_content_type:, watermark:)
      @source_path = source_path
      @source_content_type = source_content_type.to_s
      @watermark = (watermark || {}).to_h.symbolize_keys
    end

    def call
      settings = validated_settings
      image = srgb(Vips::Image.new_from_file(@source_path).autorot)
      box = self.class.box(image_width: image.width, image_height: image.height, scale: settings[:scale])
      logo = watermark_image(settings, box)
      at = self.class.placement(image_width: image.width, image_height: image.height,
                                logo_width: logo.width, logo_height: logo.height, position: settings[:position])

      result = image.composite2(logo, :over, x: at[:x], y: at[:y])
      result = result.cast(:uchar) unless result.format == :uchar
      encode(result, keep_metadata: settings[:keep_metadata])
    rescue Vips::Error => e
      raise Error, "Image could not be watermarked: #{e.message.lines.first&.strip}"
    end

    private

    def validated_settings
      image = @watermark[:image]
      raise ArgumentError, "watermark[:image] must be the watermark file's bytes" unless image.is_a?(String) && !image.empty?

      position = @watermark.fetch(:position, "bottom_right").to_s
      raise ArgumentError, "watermark[:position] must be one of #{POSITIONS.join(", ")}" unless POSITIONS.include?(position)

      { image: image,
        position: position,
        opacity: Float(@watermark.fetch(:opacity, 0.5)).clamp(0.0, 1.0),
        scale: Float(@watermark.fetch(:scale, 0.2)).clamp(MIN_SCALE, 1.0),
        keep_metadata: @watermark[:keep_metadata] == true }
    end

    # The watermark fitted into box (vector logos are drawn at that size), as 8-bit sRGB with
    # its alpha multiplied by the opacity.
    def watermark_image(settings, box)
      logo = Vips::Image.thumbnail_buffer(settings[:image], box[:width], height: box[:height], size: :both)
      logo = srgb(logo)
      logo = logo.bandjoin(255) unless logo.has_alpha?
      alpha = (logo.extract_band(3) * settings[:opacity]).cast(:uchar)
      logo.extract_band(0, n: 3).bandjoin(alpha)
    rescue Vips::Error => e
      raise Error, "The watermark is an SVG file, which this server can't draw (Active Storage turns off libvips's SVG loader); use a PNG" if svg?(settings[:image])

      raise Error, "The watermark image could not be read: #{e.message.lines.first&.strip}"
    end

    def svg?(bytes) = bytes.byteslice(0, 512).to_s.b.match?(/<svg|<\?xml/)

    def srgb(image)
      image = image.colourspace(:srgb) unless image.interpretation == :srgb && image.format == :uchar
      image = image.cast(:uchar) unless image.format == :uchar
      image
    end

    def encode(image, keep_metadata:)
      content_type = output_content_type
      extension, options = OUTPUTS.fetch(content_type)
      image = image.flatten(background: [ 255, 255, 255 ]) if content_type == "image/jpeg" && image.has_alpha?
      data = image.write_to_buffer(extension, **options, keep: keep_metadata ? :all : :icc)
      Result.new(data: data, content_type: content_type, extension: extension)
    end

    def output_content_type
      return @source_content_type if OUTPUTS.key?(@source_content_type)

      @source_content_type == "image/gif" ? "image/png" : "image/jpeg"
    end
  end
end
