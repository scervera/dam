require "rails_helper"
require "tempfile"

RSpec.describe Dam::ApplyWatermark do
  let(:files) { [] }

  after { files.each(&:close!) }

  # A solid-colour image file: [path, content type].
  def image_file(width, height, rgb: [ 255, 255, 255 ], format: ".jpg", content_type: "image/jpeg")
    file = Tempfile.new([ "base", format ]).tap { files << _1 }
    solid(width, height, rgb).write_to_file(file.path)
    [ file.path, content_type ]
  end

  def solid(width, height, rgb, alpha: nil)
    image = (Vips::Image.black(width, height) + rgb).cast(:uchar).copy(interpretation: :srgb)
    alpha ? image.bandjoin(alpha) : image
  end

  def red_logo(width = 100, height = 50) = solid(width, height, [ 255, 0, 0 ]).write_to_buffer(".png")

  def stamp(path, content_type, **watermark)
    described_class.call(source_path: path, source_content_type: content_type,
                         watermark: { image: red_logo, opacity: 1.0, scale: 0.25, position: "bottom_right" }.merge(watermark))
  end

  def decode(result) = Vips::Image.new_from_buffer(result.data, "")

  def pixel(image, x, y) = image.getpoint(x, y).first(3).map(&:round)

  it "stamps the logo, sized to scale × the width, a margin from the corner" do
    result = stamp(*image_file(400, 200))
    image = decode(result)

    # margin = 3% of 200 = 6; the logo is 100 × 50 at x 294..393, y 144..193.
    expect([ image.width, image.height ]).to eq([ 400, 200 ])
    [ [ 296, 146 ], [ 343, 168 ], [ 391, 191 ] ].each do |x, y|
      r, g, b = pixel(image, x, y)
      expect([ r > 230, g < 25, b < 25 ]).to eq([ true, true, true ]), "expected red at #{x},#{y}, got #{[ r, g, b ]}"
    end
    expect(pixel(image, 343, 196)).to all(be > 230) # inside the bottom margin
    expect(pixel(image, 290, 168)).to all(be > 230) # left of the logo
    expect(pixel(image, 396, 168)).to all(be > 230) # inside the right margin
    expect(result.content_type).to eq("image/jpeg")
    expect(result.extension).to eq(".jpg")
  end

  it "blends the logo by its opacity" do
    image = decode(stamp(*image_file(400, 200), opacity: 0.5))
    r, g, b = pixel(image, 343, 168)

    expect(r).to be > 230
    expect(g).to be_within(15).of(128)
    expect(b).to be_within(15).of(128)
  end

  it "places the logo at each position" do
    { "top_left" => [ 6, 6 ], "center" => [ 150, 75 ], "top_right" => [ 294, 6 ], "bottom_center" => [ 150, 144 ], "middle_left" => [ 6, 75 ] }.each do |position, (x, y)|
      image = decode(stamp(*image_file(400, 200), position: position))
      expect(pixel(image, x + 50, y + 25)[1]).to be < 25, "#{position}: logo expected at #{x},#{y}"
    end
  end

  it "shrinks a tall logo to fit the image height less the margins" do
    image = decode(stamp(*image_file(400, 100), image: solid(50, 400, [ 255, 0, 0 ]).write_to_buffer(".png"), scale: 0.5))

    # The box is 200 × (100 − 2 × 3) = 94, so the logo is 12 × 94 (rounded) at the bottom right.
    expect(pixel(image, 390, 50)[1]).to be < 25
    expect(pixel(image, 390, 1)[1]).to be > 230
    expect(pixel(image, 370, 50)[1]).to be > 230
  end

  it "keeps the logo's transparency" do
    logo = solid(100, 50, [ 255, 0, 0 ], alpha: 0).write_to_buffer(".png")
    image = decode(stamp(*image_file(400, 200), image: logo))

    expect(pixel(image, 343, 168)).to all(be > 230)
  end

  it "explains that SVG logos can't be drawn while Active Storage blocks libvips's SVG loader" do
    svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="red"/></svg>)

    expect { stamp(*image_file(400, 200), image: svg) }.to raise_error(described_class::Error, /SVG.*use a PNG/)
  end

  it "keeps PNG and WebP files in their format, with their transparency" do
    file = Tempfile.new([ "base", ".png" ]).tap { files << _1 }
    solid(400, 200, [ 0, 0, 255 ], alpha: 128).write_to_file(file.path)

    result = stamp(file.path, "image/png")
    expect(result.content_type).to eq("image/png")
    expect(decode(result).bands).to eq(4)

    expect(stamp(*image_file(400, 200, format: ".webp", content_type: "image/webp")).content_type).to eq("image/webp")
  end

  it "writes other formats as JPEG (GIF as PNG)" do
    expect(stamp(*image_file(400, 200, format: ".tif", content_type: "image/tiff")).extension).to eq(".jpg")
    expect(stamp(*image_file(400, 200, format: ".gif", content_type: "image/gif")).extension).to eq(".png")
  end

  describe "metadata" do
    def jpeg_with_exif
      file = Tempfile.new([ "base", ".jpg" ]).tap { files << _1 }
      solid(400, 200, [ 255, 255, 255 ]).mutate { _1.set_type!(GObject::GSTR_TYPE, "exif-ifd0-Make", "Canon") }.write_to_file(file.path)
      [ file.path, "image/jpeg" ]
    end

    def exif_fields(result) = decode(result).get_fields.grep(/\Aexif/)

    it "is removed, so copies sent outside don't carry the GPS location or camera" do
      expect(exif_fields(stamp(*jpeg_with_exif))).to be_empty
    end

    it "is kept with keep_metadata: true" do
      expect(exif_fields(stamp(*jpeg_with_exif, keep_metadata: true))).not_to be_empty
    end
  end

  it "raises Error for a watermark that isn't an image" do
    expect { stamp(*image_file(40, 20), image: "not an image") }.to raise_error(described_class::Error, /watermark image/)
  end

  it "raises Error for a source that isn't an image" do
    file = Tempfile.new([ "base", ".jpg" ]).tap { files << _1 }
    File.write(file.path, "nope")

    expect { stamp(file.path, "image/jpeg") }.to raise_error(described_class::Error, /could not be watermarked/)
  end

  it "rejects settings the host got wrong" do
    path, type = image_file(40, 20)
    expect { stamp(path, type, position: "upper_left") }.to raise_error(ArgumentError, /position/)
    expect { stamp(path, type, image: nil) }.to raise_error(ArgumentError, /image/)
  end

  describe ".placement" do
    it "keeps a full-width logo inside the image" do
      expect(described_class.placement(image_width: 400, image_height: 200, logo_width: 400, logo_height: 40, position: "bottom_right"))
        .to eq(x: 0, y: 154)
    end
  end
end
