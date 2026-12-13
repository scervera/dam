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
end
