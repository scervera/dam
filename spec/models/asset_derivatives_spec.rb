require "rails_helper"
require "vips"

RSpec.describe "Image derivatives" do
  include ActiveJob::TestHelper

  let(:tenant) { create_tenant }
  let(:user) { create_user(tenant) }

  # A 40x20 image: transparent left half over an opaque red right half, or all opaque red.
  def png(transparent:)
    red = Vips::Image.black(40, 20).new_from_image([ 255, 0, 0 ]).copy(interpretation: :srgb)
    return red.write_to_buffer(".png") unless transparent

    alpha = Vips::Image.black(20, 20).join(Vips::Image.black(20, 20).new_from_image(255), :horizontal)
    red.bandjoin(alpha).write_to_buffer(".png")
  end

  # A photo that declares 0.024 dpi, with EXIF (including a GPS position) and a colour profile.
  def photo(extension: ".jpg", transparent: false)
    image = Vips::Image.new_from_buffer(png(transparent: transparent), "").icc_transform("p3", input_profile: "srgb")
    image = image.copy(xres: 0.024 / 25.4, yres: 0.024 / 25.4).mutate do |mutable|
      mutable.set_type!(GObject::GSTR_TYPE, "exif-ifd0-Make", "Camera")
      mutable.set_type!(GObject::GSTR_TYPE, "exif-ifd3-GPSLatitude", "40/1 30/1 0/1")
    end
    image.write_to_buffer(extension)
  end

  # The resolution a reader sees, across and down (72 dpi when the file declares none).
  def dpi(bytes)
    image = Vips::Image.new_from_buffer(bytes, "")
    [ image.xres, image.yres ].map { |pixels_per_mm| (pixels_per_mm * 25.4).round(3) }
  end

  def image_asset(bytes, name: "logo.png")
    Dam.current_tenant = tenant
    asset = Dam::Asset.new(name: name, tenant: tenant, user: user)
    asset.file.attach(io: StringIO.new(bytes), filename: name, content_type: "image/png")
    asset.save!
    asset
  end

  def pixel(attachment, x, y) = Vips::Image.new_from_buffer(attachment.download, "").getpoint(x, y)

  it "makes WebP derivatives that keep the transparency of a source with alpha" do
    asset = image_asset(png(transparent: true))

    expect(asset.send(:generate_image_thumbnail)).to be(true)

    [ asset.thumbnail, asset.preview ].each do |derivative|
      expect(derivative.blob.content_type).to eq("image/webp")
      expect(derivative.blob.filename.extension).to eq("webp")
      image = Vips::Image.new_from_buffer(derivative.download, "")
      expect(image.has_alpha?).to be(true)
      expect(image.getpoint(1, 1).last).to eq(0)
      expect(image.getpoint(image.width - 2, 1).last).to eq(255)
    end
    expect(asset.thumbnail.blob.filename.to_s).to eq("thumb_logo.webp")
  end

  it "keeps JPEG derivatives for a source without alpha" do
    asset = image_asset(png(transparent: false))

    asset.send(:generate_image_thumbnail)

    expect(asset.thumbnail.blob.content_type).to eq("image/jpeg")
    expect(asset.preview.blob.filename.to_s).to eq("preview_logo.jpg")
    expect(pixel(asset.preview, 1, 1).first).to be > 200
  end

  it "declares 72 dpi and keeps only the colour profile, whatever the original declares" do
    original = photo
    source = Vips::Image.new_from_buffer(original, "")
    expect(dpi(original)).to eq([ 0.024, 0.024 ])
    expect(source.get_fields).to include("exif-data", "icc-profile-data")
    asset = image_asset(original, name: "photo.jpg")

    expect(asset.send(:generate_image_thumbnail)).to be(true)

    [ asset.thumbnail, asset.preview ].each do |derivative|
      bytes = derivative.download
      image = Vips::Image.new_from_buffer(bytes, "")
      expect(dpi(bytes)).to eq([ 72, 72 ])
      expect(image.get("icc-profile-data")).to eq(source.get("icc-profile-data"))
      expect(image.get_fields.grep(/exif|xmp|iptc/)).to be_empty
    end
  end

  it "keeps only the colour profile in WebP derivatives" do
    asset = image_asset(photo(extension: ".webp", transparent: true), name: "photo.webp")

    expect(asset.send(:generate_image_thumbnail)).to be(true)

    [ asset.thumbnail, asset.preview ].each do |derivative|
      expect(derivative.blob.content_type).to eq("image/webp")
      fields = Vips::Image.new_from_buffer(derivative.download, "").get_fields
      expect(fields).to include("icc-profile-data")
      expect(fields.grep(/exif|xmp|iptc/)).to be_empty
    end
  end

  it "sends face detection a PNG when the thumbnail is WebP (Rekognition reads only JPEG and PNG)" do
    asset = image_asset(png(transparent: true))
    asset.send(:generate_image_thumbnail)

    data, label = Dam::Ai::FaceDetectionService.new(asset: asset).send(:fetch_image_bytes_for_rekognition)

    expect(label).to eq("thumbnail")
    expect(data.byteslice(0, 8)).to eq("\x89PNG\r\n\x1A\n".b)
  end

  describe Dam::TransparentDerivativesJob do
    it "remakes the JPEG derivatives of transparent images only" do
      transparent = image_asset(png(transparent: true), name: "logo.png")
      opaque = image_asset(png(transparent: false), name: "photo.png")
      [ transparent, opaque ].each do |asset|
        %i[thumbnail preview].each do |name|
          asset.public_send(name).attach(io: StringIO.new("jpeg"), filename: "#{name}.jpg", content_type: "image/jpeg")
        end
      end
      already_done = image_asset(png(transparent: true), name: "done.png")
      already_done.send(:generate_image_thumbnail)

      expect(described_class.candidate_ids).to contain_exactly(transparent.id, opaque.id)

      perform_enqueued_jobs { described_class.perform_now }

      expect(transparent.reload.thumbnail.blob.content_type).to eq("image/webp")
      expect(transparent.preview.blob.content_type).to eq("image/webp")
      expect(opaque.reload.thumbnail.blob.filename.to_s).to eq("thumbnail.jpg")
      expect(Dam.current_tenant).to be_nil
    end
  end

  describe Dam::RemakeImageDerivativesJob do
    it "remakes the derivatives of every image that has them" do
      asset = image_asset(photo, name: "photo.jpg")
      %i[thumbnail preview].each do |name|
        asset.public_send(name).attach(io: StringIO.new(photo), filename: "#{name}.jpg", content_type: "image/jpeg")
      end
      without_derivatives = image_asset(photo, name: "new.jpg")
      video = image_asset(photo, name: "clip.mp4")
      video.file.blob.update!(content_type: "video/mp4")
      video.thumbnail.attach(io: StringIO.new("jpeg"), filename: "poster.jpg", content_type: "image/jpeg")

      expect(described_class.candidate_ids).to contain_exactly(asset.id)

      perform_enqueued_jobs(only: described_class) { described_class.perform_now }

      asset.reload
      [ asset.thumbnail, asset.preview ].each { |derivative| expect(dpi(derivative.download)).to eq([ 72, 72 ]) }
      expect(without_derivatives.reload.thumbnail).not_to be_attached
      expect(video.reload.thumbnail.blob.filename.to_s).to eq("poster.jpg")
      expect(Dam.current_tenant).to be_nil
    end
  end
end
